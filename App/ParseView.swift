import SwiftUI
import UIKit
import Openhongguo

struct ParseView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var input = ""
    @ObservedObject private var queue = DlQueue.shared   // v1.10.228 下载队列
    // v1.10.192 防重记忆跨冷启动: 上次自动处理过的链接存进偏好, 重启app也不装失忆
    @State private var lastAutoClip = UserDefaults.standard.string(forKey: "lastAutoClipV1") ?? ""
    @State private var autoPickAfterParse = false   // 灵动岛“开始下载”：解析完直接下最优档
    @State private var islandDownAnnounced = false  // 岛极简：本轮是否已报过"下载中"
    @State private var status = "粘贴抖音（或B站/快手）链接 → 选清晰度或自动批量"
    @State private var busy = false
    @State private var result: ParseResult?
    @State private var mix: MixData?
    // v1.10.227 用户点单: 合集命中时选 整部/单集(岛流程仍自动整部)
    @State private var pendingMix: MixData?
    @State private var pendingLink = ""
    @State private var showSeriesAsk = false
    @State private var progress = 0.0
    @State private var speedText = ""
    @State private var showProgress = false
    @State private var showSettings = false
    @State private var saveTarget = UserDefaults.standard.integer(forKey: "saveTarget")   // 0库 1私密 2短剧
    @State private var savedLink = ""
    // v1.10.169 拾页三修 state: 短剧在看扫描 / 散件视频缓存 / 全容器实扫占用 / 续播发车
    @State private var seriesScans: [RecentDrama] = []
    @State private var singleVids: [VideoItem] = []
    @State private var storageBytes: Int64 = -1
    @State private var playNow: ResumePlay?
    @FocusState private var linkFocused: Bool

    private var engine: Engine { EngineStore.current }

    // v1.10.169 在看档案条目: 后台扫文件夹+ProgressStore 得续播位(真·接着看), 不再要求有 sid
    private struct RecentDrama: Identifiable {
        let id: String          // 文件夹路径
        let sid: String
        let name: String
        let cover: URL?
        let url: URL
        let eps: Int
        let watch: Int
        let resumeIdx: Int
        let date: Date
        let lastWatch: Date   // v1.10.170 该剧最近一次观看时刻(没播过=distantPast)
    }
    // v1.10.170 扫描触发计数: 播完回拾页即 bump 重扫, 接着看实时上位
    @State private var scanBump = 0
    private struct ResumePlay: Identifiable {
        let videos: [VideoItem]
        let start: Int
        var id: String { videos.isEmpty ? "empty" : videos[min(max(start, 0), videos.count - 1)].id }
    }
    private enum RecentEntry: Identifiable {
        case video(VideoItem)
        case drama(RecentDrama)
        var id: String {
            switch self {
            case .video(let v): return v.id
            case .drama(let d): return d.id
            }
        }
    }
    // 后台线程扫: 每剧文件夹 → 集表+已看数+续播位(在看半截优先, 看完让位下一集)
    nonisolated private static func buildSeriesScans(_ seriesList: [Series]) -> [RecentDrama] {
        // v1.10.170 全库扫(旧版只扫前40, 看过的老剧可能掉崖) + 最后观看时刻表
        let wmap = ProgressStore.watchDates()
        let sorted = seriesList
            .map { ($0, (try? $0.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast) }
            .sorted { $0.1 > $1.1 }
        var out: [RecentDrama] = []
        for (d, mtime) in sorted {
            let evs = Library.videos(in: d.url, numeric: true)
            if evs.isEmpty { continue }
            var watched = 0, partial = -1, lastDone = -1
            var lw = Date.distantPast
            for (i, v) in evs.enumerated() where i < 400 {
                if ProgressStore.has(v.id) {
                    watched += 1
                    if ProgressStore.get(v.id) > 2 { partial = i } else { lastDone = i }
                    if let w = wmap[Ledger.normID(v.id)] { lw = max(lw, Date(timeIntervalSince1970: w)) }   // v186 去门牌
                }
            }
            let resume = partial >= 0 ? partial
                : (lastDone >= 0 ? min(lastDone + 1, evs.count - 1) : 0)
            out.append(RecentDrama(id: d.url.path, sid: SeriesMetaStore.load(d.url)?.sid ?? "",
                                   name: d.name, cover: d.cover, url: d.url,
                                   eps: evs.count, watch: watched, resumeIdx: resume,
                                   date: mtime, lastWatch: lw))
        }
        return out
    }
    nonisolated private static func scanStorage() -> Int64 {
        var total: Int64 = 0
        if let en = FileManager.default.enumerator(at: SavePaths.docs,
                                                   includingPropertiesForKeys: [.fileSizeKey],
                                                   options: [.skipsHiddenFiles]) {
            for case let u as URL in en {
                total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            }
        }
        return total
    }
    private var scanKey: Int { (app.dramaSeries.count &* 1_000_003) ^ app.videos.count }
    // 接着看=真看过的, 按最后观看时刻新→旧(169 只按文件夹mtime, 老剧新看不露头)
    private var keepWatching: [RecentDrama] {
        Array(seriesScans.filter { $0.watch > 0 }
            .sorted { $0.lastWatch > $1.lastWatch }.prefix(9))
    }
    // v1.10.170 最近入库改 3+3 配额制: 散件视频再多也抢不光短剧的坑
    private var recentPicks: [RecentEntry] {
        var merged: [(Date, RecentEntry)] = []
        for v in singleVids.sorted(by: { $0.modDate > $1.modDate }).prefix(3) {
            merged.append((v.modDate, .video(v)))
        }
        for d in seriesScans.sorted(by: { $0.date > $1.date }).prefix(3) {
            merged.append((d.date, .drama(d)))
        }
        merged.sort { $0.0 > $1.0 }
        return Array(merged.prefix(6).map { $0.1 })
    }
    private func runScan() {
        let s = app.dramaSeries
        let v = app.videos
        Task {
            let scans = await Task.detached(priority: .userInitiated) { ParseView.buildSeriesScans(s) }.value
            let bytes = await Task.detached(priority: .utility) { ParseView.scanStorage() }.value
            let dirs = Set(s.map { $0.url })
            seriesScans = scans
            singleVids = v.filter { !$0.isAudio && !dirs.contains($0.url.deletingLastPathComponent()) }
            storageBytes = bytes
        }
    }
    private func resumePlay(_ d: RecentDrama, fromStart: Bool = false) {
        Task {
            let evs = await Task.detached(priority: .userInitiated) {
                Library.videos(in: d.url, numeric: true)
            }.value
            guard !evs.isEmpty else { return }
            playNow = ResumePlay(videos: evs, start: fromStart ? 0 : min(d.resumeIdx, evs.count - 1))
        }
    }
    // v1.10.211 dir-1: 统计三卡退休, 家底收进 footline 一行(数字等宽, 口径 ink55)
    private var footLine: some View {
        HStack(spacing: 6) {
            Text("容器占用").font(.system(size: 10)).foregroundStyle(HgTok.ink55)
            Text(storageBytes < 0 ? "…" : ParseView.fmtTotalGB(Int(storageBytes)))
                .font(HgFont.mono(10, weight: .semibold)).foregroundStyle(HgTok.ink)
            Text("· 视频 \(app.videos.filter { !$0.isAudio }.count) · 短剧 \(app.dramaSeries.count)")
                .font(.system(size: 10)).foregroundStyle(HgTok.ink55)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }
    nonisolated private static func fmtTotalGB(_ b: Int) -> String {
        let gb = Double(b) / 1_073_741_824.0
        if gb >= 0.05 { return String(format: "%.1f GB", gb) }
        let mb = Double(b) / 1_048_576.0
        return mb >= 1 ? String(format: "%.0f MB", mb) : String(format: "%.0f KB", mb)
    }

    // v1.10.211 dir-1 换皮: 渐变大卡退休 → 戏单语汇 = 描边盒链接行 + ink 底状态条(报头在 body)
    private var linkRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "link").font(.system(size: 12)).foregroundStyle(HgTok.ink55)
            TextField("粘贴抖音 / 红果链接", text: $input)
                .font(.system(size: 13))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($linkFocused)
            if !input.isEmpty {
                Button { input = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(HgTok.ink55)
                }.buttonStyle(.borderless)
            }
            Button { Task { await pasteAndParse() } } label: {
                Image(systemName: "doc.on.clipboard").foregroundStyle(HgTok.ink55)
            }.buttonStyle(.borderless)
            Button {
                linkFocused = false
                Task { await parseWithFreshClip() }
            } label: {
                HStack(spacing: 5) {
                    if busy { ProgressView().tint(HgTok.paper) }
                    Text(busy ? "处理中" : "解析")
                        .font(HgFont.song(13)).bold().foregroundStyle(HgTok.paper)
                }
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(HgTok.cin)
            }.buttonStyle(.plain).disabled(busy)
            Button {   // v1.10.228 排队: 链接进队列, 泳道自动跑(设置页调 1-3 道)
                DlQueue.shared.enqueue(link: input, app: app)
                input = ""
            } label: {
                Text("排队")
                    .font(HgFont.song(13)).bold().foregroundStyle(HgTok.ink)
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(HgTok.paper2)
                    .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1))
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .decoBox()
    }

    private var statusLine: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !status.isEmpty {
                Text(status).font(.system(size: 11))
                    .foregroundStyle(HgTok.paper)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(HgTok.ink)
                    .lineLimit(2)
            }
            if showProgress {
                HgHair(frac: min(max(progress, 0), 1), height: 8)   // v1.10.227 用户点单: 下载进度条加粗
                Text("\(Int(progress * 100))% · \(speedText)")
                    .font(HgFont.mono(10)).foregroundStyle(HgTok.ink55)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    // v1.10.228 下载队列面板: 状态签+发丝进度+逐条取消+清完成(空队时整块隐)
    private var queueStrip: some View {
        Group {
            if queue.items.isEmpty {
                EmptyView()
            } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    HgRailHead(title: "下载队列", right: "\(queue.running)/\(queue.lanes) 道 · \(queue.items.count) 条")
                    Spacer(minLength: 6)
                    Button("清完成") { queue.clearFinished() }
                        .font(.system(size: 11)).foregroundStyle(HgTok.ink55)
                }
                ForEach(queue.items) { it in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(stateChip(it.state)).font(.system(size: 10)).foregroundStyle(HgTok.ink55)
                                if !it.speed.isEmpty {
                                    Text(it.speed).font(HgFont.mono(10)).foregroundStyle(HgTok.ink55)
                                }
                            }
                            Text(it.title).font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(HgTok.ink).lineLimit(1)
                            if case .downloading = it.state, it.frac > 0 {
                                HgHair(frac: min(max(it.frac, 0), 1), height: 6)
                            }
                        }
                        Spacer(minLength: 0)
                        Button { queue.cancel(it.id) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(HgTok.cin)
                        }.buttonStyle(.plain)
                    }
                    .padding(10).decoBox()
                }
            }
            }
        }
    }

    private func stateChip(_ s: DlQueue.State) -> String {
        switch s {
        case .queued: return "排队中"
        case .parsing: return "解析中"
        case .downloading: return "下载中"
        case .done(let rel): return "已存 " + rel
        case .failed(let m): return "失败 " + m
        case .canceled: return "已取消"
        }
    }

    // 中部: 接着看戏单行(v1.10.211 dir-1: 横滑改竖行; 描边盒 + 发丝进度 + 集数签)
    private var recentStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HgRailHead(title: "接着看 · \(keepWatching.count)出", right: "点卡接播")
            ForEach(keepWatching) { d in
                Button { resumePlay(d) } label: {   // v169 一戳=从中断集接着播(全屏连播)
                    let frac = d.eps > 0 ? Double(d.watch) / Double(d.eps) : 0
                    HStack(spacing: 10) {
                        Color.clear
                            .frame(width: 46, height: 62)
                            .overlay {
                                if let c = d.cover { Thumb(url: c) } else { Color(white: 0.15) }
                            }
                            .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1.5))
                            .clipped()   // v1.10.212: 横版封面溢框遮名正主——旧横滑版有 .clipped, 改竖行时漏了
                        VStack(alignment: .leading, spacing: 4) {
                            Text(d.name).font(HgFont.song(13)).bold()
                                .foregroundStyle(HgTok.ink).lineLimit(1)
                            Text("EP\(d.watch)/\(d.eps) · \(Int(frac * 100))% · \(ParseView.dayStr(d.lastWatch))")
                                .font(HgFont.mono(10)).foregroundStyle(HgTok.ink55)
                                .lineLimit(1).minimumScaleFactor(0.75)
                            HgHair(frac: frac)
                        }
                        Spacer(minLength: 6)
                        if d.watch >= d.eps {
                            Text("全\(d.eps)集存✓")
                                .font(.system(size: 10, weight: .bold)).foregroundStyle(HgTok.gold)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(HgTok.ink)
                        } else {
                            Text("EP\(d.watch)")
                                .font(.system(size: 10, weight: .semibold)).foregroundStyle(HgTok.ink)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1))
                        }
                    }
                    .padding(8)
                    .decoBox()
                }.buttonStyle(PressButtonStyle())   // v182 按压走系统链
                .contextMenu {
                    Button { resumePlay(d, fromStart: true) } label: { Label("从头观看", systemImage: "play.from.start") }
                    if !d.sid.isEmpty {
                        Button {
                            app.selection = .theater
                            TheaterNav.shared.go(HgWant(sid: d.sid, title: d.name), "recent")
                        } label: { Label("去剧场详情", systemImage: "theatermasks") }
                    }
                }
            }
        }
    }
    // v1.10.169 横卡列改走 recentPicks 混排(散件短视频+短剧整剧); v1.10.211 dir-1 描边盒化
    private var recentInRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HgRailHead(title: "最近入库", right: "新在前")
            VStack(spacing: 10) {
                ForEach(recentPicks) { item in
                    HStack(spacing: 12) {
                        switch item {
                        case .video(let v):
                            Color.clear
                                .frame(width: 58, height: 78)
                                .overlay { Thumb(url: v.url) }
                                .clipShape(Rectangle())
                                .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1.5))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(Naming.beautify(v.title)).font(HgFont.song(13)).bold()
                                    .lineLimit(1).foregroundStyle(HgTok.ink)   // v171 美容名
                                Text(Naming.fmtSize(v.size) + " · 入库 " + ParseView.dayStr(v.modDate))
                                    .font(HgFont.mono(10)).foregroundStyle(HgTok.ink55)
                            }
                        case .drama(let d):
                            Color.clear
                                .frame(width: 58, height: 78)
                                .overlay {
                                    if let c = d.cover { Thumb(url: c) } else { Color(white: 0.15) }
                                }
                                .clipShape(Rectangle())
                                .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1.5))
                            VStack(alignment: .leading, spacing: 5) {
                                Text(d.name).font(HgFont.song(13)).bold()
                                    .lineLimit(1).foregroundStyle(HgTok.ink)
                                Text("共 \(d.eps) 集 · 已看 \(d.watch) 集 · 更新 " + ParseView.dayStr(d.date))
                                    .font(HgFont.mono(10)).foregroundStyle(HgTok.ink55).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        Button {
                            switch item {
                            case .video(let v): app.playInPlace(v)
                            case .drama(let d): resumePlay(d)
                            }
                        } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .bold)).foregroundStyle(HgTok.paper)
                                .frame(width: 34, height: 34)
                                .background(HgTok.cin)
                        }.buttonStyle(.plain)
                    }
                    .padding(10)
                    .decoBox()
                }
            }
        }
    }
    nonisolated private static func dayStr(_ d: Date) -> String {
        let cal = Calendar.current
        let dc = cal.dateComponents([.year, .month, .day], from: d)
        let today = cal.dateComponents([.year, .month, .day], from: Date())
        if dc.year == today.year, dc.month == today.month, dc.day == today.day {
            let f = DateFormatter(); f.dateFormat = "HH:mm"; return "今天 " + f.string(from: d)
        }
        let f = DateFormatter(); f.dateFormat = "M月d日"; return f.string(from: d)
    }

    // 底部: 引擎·用量收成紧凑卡
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {   // v1.10.211 dir-1: 戏单版式=报头+链接行+状态条+接着看+最近入库+footline
                    HgMasthead(title: "拾、接单", sub: "递链接 · 接今夜的戏", onGear: { showSettings = true })
                    linkRow
                    statusLine
                    if !keepWatching.isEmpty { recentStrip }   // v169 真接着看: 只列看过的
                    if !recentPicks.isEmpty { recentInRow }    // v169 最近入库: 短视频+短剧混排
                    queueStrip                                 // v1.10.228 下载队列面板
                    footLine
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 110)
            }
            .background(HgWatermark())                 // 空区印: 留白即构图(12% -4°)
            .background(HgTok.paper)                   // 宣纸底
            .toolbar(.hidden, for: .tabBar)            // v1.10.211: 原生栏隐藏, 自定义 ink 栏接管
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .keyboard) {
                    HStack { Spacer(); Button("收起键盘") { linkFocused = false } }
                }
            }
            .toolbar(.hidden, for: .navigationBar)   // v1.10.212: 齿轮搬报头, 导航栏退休(设计稿无导航栏, 报头即页头)
            .navigationTitle("")   // v159 大字退休: 拾图标自述页名, hero 顶到头
            .sheet(item: $result) { res in
                QualitySheet(result: res,
                             target: Binding(get: { saveTarget },
                                             set: { saveTarget = $0; UserDefaults.standard.set($0, forKey: "saveTarget") }),
                             downloaded: { opt in isDownloaded(res, opt) },
                             onPick: { opt, idx in Task { await pick(res, opt, idx: idx) } },
                             onPickImages: { Task { await saveImages(res) } })
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .fullScreenCover(item: $playNow) { r in
                EpisodePlayer(items: r.videos, start: r.start).environmentObject(app)
            }
            .fullScreenCover(item: $mix) { m in
                BatchSheet(mix: m).environmentObject(app)
            }
            .confirmationDialog("合集命中", isPresented: $showSeriesAsk, titleVisibility: .visible) {
                if let m = pendingMix {
                    Button("下载合集（全 \(m.eps.count) 集）") { mix = m }
                }
                Button("只下本集") {
                    let l = pendingLink
                    pendingMix = nil
                    pendingLink = ""
                    Task { await doParse(link: l, forceSingle: true) }
                }
                Button("先不下", role: .cancel) { pendingMix = nil; pendingLink = "" }
            } message: {
                Text("这条链接命中合集/短剧整部。整部批量下，还是只下当前这一集？")
            }
            .onChange(of: app.islandPending) { v in
                guard let l = v, !busy else { app.islandPending = nil; return }
                app.islandPending = nil
                autoPickAfterParse = true
                input = l
                status = "灵动岛下单：自动解析并下载最优档…"
                Task { await doParse(link: l) }
            }
            .onAppear { autoFillAndParse(); consumeHgWant(); runScan() }
            // v1.10.170 后台扫描自填: 数量变/回本页/播完回来自扫, 接着看不再是过期账
            .task(id: scanKey &+ scanBump) { runScan() }
            .onChange(of: playNow?.id) { _ in if playNow == nil { scanBump += 1 } }
        .onChange(of: app.hgWant?.sid) { _ in consumeHgWant() }
            .onChange(of: scenePhase) { _ in
                if scenePhase == .active { autoFillAndParse() }
            }
            // scenePhase 在"从别的 App 切回"时经常漏报；UIKit 的激活通知每次都必发
            .onReceive(NotificationCenter.default.publisher(
                for: UIApplication.didBecomeActiveNotification)) { _ in
                // 稍等半秒：部分场景剪贴板内容落地比激活通知还晚一点点
                Task {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    autoFillAndParse()
                }
            }
        }
    }

    private func clipURL() -> String? {
        guard let clip = UIPasteboard.general.string,
              let url = DouyinAPI.extractURL(clip),
              Support.hostOK(url, engine) else { return nil }
        return url
    }

    // 剪贴板里只要有 http 链接就取出来（不论站点支不支持）
    private func clipAnyURL() -> String? {
        guard let clip = UIPasteboard.general.string else { return nil }
        return DouyinAPI.extractURL(clip)
    }

    private func autoFillAndParse() {
        guard let url = clipURL() else { return }
        if url == lastAutoClip { return }   // 这条已经自动解析过，不再浪费配额
        lastAutoClip = url
        UserDefaults.standard.set(url, forKey: "lastAutoClipV1")   // v189治: 冷启动失忆致同一视频隔一分钟下两遍
        if app.selection != .pick { app.selection = .pick }   // 在别的页切回也直接跳到解析开干
        if busy {
            // v1.10.230 用户真机抱怨: 第二条链接复制后进 app 没反应(busy 闸静默 return)→ 自动填入+自动进队
            input = url
            status = "上一部还在跑：已自动填入并进队"
            DlQueue.shared.enqueue(link: url, app: app)
            return
        }
        autoPickAfterParse = true           // 一键流：解析完自动下最高画质，随后自动回抖音
        input = url
        status = "已自动填入，正在解析（完成后自动下载）…"
        Task { await doParse(link: url) }
    }

    private func pasteAndParse() async {
        if busy {
            // v1.10.230 忙时剪贴板钮: 填进+进队, 不再静默死
            if let url = clipURL() {
                input = url
                status = "上一部还在跑：已填入并进队"
                DlQueue.shared.enqueue(link: url, app: app)
            } else {
                status = "剪贴板里没有链接"
            }
            return
        }
        if let url = clipURL() {
            input = url
            await doParse(link: url)
            return
        }
        if let any = clipAnyURL() {          // 有链接：能自动救的一律救
            input = any
            if engine != .svparse && Support.hostOK(any, .svparse) {
                EngineStore.current = .svparse
                status = "非抖音链接：已自动切换「多平台」引擎并解析…"
                await doParse(link: any)
                return
            }
            status = "已粘贴，但该站点暂无引擎支持（可试切「多平台」引擎）"
            return
        }
        status = "剪贴板里没有链接"
    }

    private func parseWithFreshClip() async {
        guard !busy else { return }
        if let url = clipURL() {
            input = url
            await doParse(link: url)
        } else if let any = clipAnyURL(), any != input {
            input = any
            if engine != .svparse && Support.hostOK(any, .svparse) {
                EngineStore.current = .svparse
                status = "非抖音链接：已自动切换「多平台」引擎并解析…"
                await doParse(link: any)
                return
            }
            status = "已粘贴，但该站点暂无引擎支持（可试切「多平台」引擎）"
        } else if !input.isEmpty {
            status = "剪贴板没有新链接，用框内现有链接解析"
            await doParse(link: input)
        } else {
            status = "剪贴板没有链接，输入框也是空"
        }
    }

    // 图文作品：逐张下载到 App 内（库根 图集_标题/01.jpg…），附说明.txt
    private func saveImages(_ res: ParseResult) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let title = Naming.sanitize(res.title.isEmpty ? "图集" : String(res.title.prefix(60)))
        let folder = "图集/图集_" + title   // v189 抖音图集并入图集柜
        let total = res.images.count
        var ok = 0, fails = 0
        for (i, s) in res.images.enumerated() {
            status = String(format: "存图 %d/%d…", i + 1, total)
            guard let u = URL(string: s) else { fails += 1; continue }
            do {
                let f = try await DouyinAPI.download(u, referer: "https://www.douyin.com/",
                                                     progress: { _, _ in })
                let rawExt = u.pathExtension.lowercased()
                let ext = ImgKinds.exts.contains(rawExt) ? rawExt : "jpg"
                let rel = folder + "/" + String(format: "%02d.%@", i + 1, ext)
                let sz = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? Int) ?? 0
                if sz >= 5_000 && SavePaths.write(f, rel: rel) { ok += 1 } else { fails += 1 }
                try? FileManager.default.removeItem(at: f)
            } catch { fails += 1 }
        }
        if ok > 0 {
            let meta = (res.title.isEmpty ? "" : res.title + "\n")
                + (res.author.isEmpty ? "" : "作者: " + res.author + "\n") + savedLink
            if let dat = meta.data(using: .utf8) {
                let dest = Library.root().appendingPathComponent(folder).appendingPathComponent("说明.txt")
                try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                         withIntermediateDirectories: true)
                try? dat.write(to: dest)
            }
        }
        status = ok > 0
            ? "图集已存 App：\(ok) 张" + (fails > 0 ? "（\(fails) 张失败）" : "") + "，库页图集区翻看"
            : "图集保存失败（\(fails) 张）"
        app.refresh()
    }

    // v1.10.135b: pick() 作用域看不见 doParse 的 link 参数, 裸 link 会撞 Darwin.link(2) C 函数=编译炸
    // 属性缓存当次解析链接, 供完工跳回判断 (须居 @MainActor 之前, 抢插演员席会拆台)
    @State private var parsedLink = ""
        // v1.10.149 SDK resolve 僵尸印(12:42遗嘱: 每集 try1/2/3 空炮白烧~10s, openhongguo resolve 在 thl 时代全死)
    // attempt() 内部本就三连炮+退避后才抛, 一次抛「empty」即判死全批跳过; 进程级=重启自动复活, 不误伤
    static var sdkResolveDead = false


    @MainActor
    private func doParse(link: String, forceSingle: Bool = false) async {
        parsedLink = link
        if engine.isIfphp && KeyStore.value(for: engine).isEmpty {
            status = "当前引擎需要 Key，请在 ⚙ 设置填写"
            showSettings = true
            return
        }
        if engine.isIfphp, let r = CallStats.blockReason() {
            status = "已达限制：\(r)"
            return
        }
        busy = true; savedLink = link; lastAutoClip = link
        defer { busy = false }
        defer { autoPickAfterParse = false }
        // 一键流极速闪回：进 doParse 的第一毫秒就跳回抖音，
        // 跳转解析/合集判断/解析/下载全部在后台完成（API 引擎；网页引擎与红果走老节奏）
        var earlyReturn = false
        if autoPickAfterParse && app.autoReturn && engine != .web && !Hongguo.isHongguo(link) {
            app.keepAlive.start()
            earlyReturn = true
            Task { @MainActor in Self.launchDouyin() }
        }
        do {
            // 站点规则·boat 系小站（实测过，直连 playback API，不开浏览器不耗配额）
            if let vid = BoatSite.videoID(from: link) {
                status = "站点规则命中(boat)，查询播放流…"
                let st = try await BoatSite.streams(pageURL: link)
                let t = await PageTitle.fetch(link)
                result = ParseResult(videoID: "boat_\(vid)",
                    title: t.isEmpty ? "boat 视频 \(vid)" : t, author: "",
                    options: st.map { QualityOption(label: $0.label,
                        url: URL(string: $0.m3u8) ?? URL(string: "https://placeholder.local")!,
                        width: 0, height: 0, sizeBytes: 0, isOriginal: true, isHLS: true) })
                status = "流地址已就绪（时效很短，请尽快选档）"
                return
            }
            // 直接粘贴 .m3u8 直链 → 走通用 HLS 管线
            if link.lowercased().contains(".m3u8") {
                let rawName = URL(string: link)?.deletingPathExtension().lastPathComponent ?? "m3u8"
                let t = Naming.sanitize(rawName)
                result = ParseResult(videoID: "hls_\(String(link.prefix(90)))",
                    title: t.isEmpty ? "m3u8 视频" : t, author: "",
                    options: [QualityOption(label: "m3u8 直链（通用）",
                        url: URL(string: link) ?? URL(string: "https://placeholder.local")!,
                        width: 0, height: 0, sizeBytes: 0, isOriginal: true, isHLS: true)])
                status = "选一个清晰度下载（走 HLS 管线）"
                return
            }
            status = "识别链接类型…"
            let resolved = await MixAPI.resolve(link) ?? link
            if let mixID = MixAPI.mixID(from: resolved), !forceSingle {
                status = "是合集！拉剧集列表（免费）…"
                guard let m = try? await MixAPI.fetch(mixID: mixID) else {
                    status = "合集拉取失败"; return
                }
                if earlyReturn {
                    mix = m
                    status = "合集已就绪，开始批量"
                    BoxIsland.banner("勾栏 · 合集已备好",
                                     "\(m.name.prefix(24)) 共\(m.eps.count)集，点通知回来选集下载")
                } else {
                    // v1.10.227 用户点单: 合集命中弹选择(整部批量/只下本集), 岛流程仍自动整部
                    pendingMix = m
                    pendingLink = link
                    showSeriesAsk = true
                    status = "合集命中，等你选整部还是单集"
                }
                return
            }
            // 抖音单集短剧分享 → 自动升级为剧集合集（红果剧经抖音官方分发，绕开红果匿名闸门）
            if !forceSingle, !Hongguo.isHongguo(link),
               let sid = await MixAPI.seriesID(for: resolved),
               let m = try? await MixAPI.fetch(mixID: sid), m.eps.count > 1 {
                    if earlyReturn {
                        mix = m
                        status = "发现短剧！已升级全集（\(m.eps.count)集）"
                        BoxIsland.banner("勾栏 · 短剧合集已备好",
                                         "\(m.name.prefix(24)) 共\(m.eps.count)集，点通知回来选集下载")
                    } else {
                        // v1.10.227 用户点单: 单集分享命中短剧也弹选择, 只下本集走 forceSingle 单集路
                        pendingMix = m
                        pendingLink = link
                        showSeriesAsk = true
                        status = "短剧命中，等你选整部还是单集"
                    }
                    return
                }
            status = "解析中（\(engine == .web ? "浏览器引擎较慢…" : "API 直连…")）"
            result = Hongguo.isHongguo(link)
                ? try await Hongguo.parseWithHeal(link)
                : try await ParseRouter.parse(link: link)
            if autoPickAfterParse, let r = result, let o = r.options.first,
               !r.videoID.hasPrefix("hg_") {
                // v1.10.192 账本闸门: 这视频已下过且文件还在原位 → 不再自动重下(剪贴板还是老链接)
                if isDownloaded(r, o) {
                    autoPickAfterParse = false
                    let rel = DownloadStore.map()["\(r.videoID)|\(o.label)"] ?? "原位"
                    status = "已经下载过：\(rel)（想重下请手动点解析）"
                    BoxIsland.finish(ok: true, note: "已下过，未重复下载")
                    return
                }
                status = "一键下载：\(o.label)"
                if !earlyReturn {
                    app.keepAlive.start()      // 静音续命：被抖音顶到后台也不冻结搬运
                }
                BoxIsland.update {
                    $0.phase = "parsing"; $0.link = link
                    $0.title = String(r.title.prefix(40)); $0.author = String(r.author.prefix(16))
                    $0.note = "已开始下载"
                }
                if app.autoReturn && !earlyReturn {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 400_000_000)
                        Self.launchDouyin()
                    }
                }
                // 一键流（非红果）固定落"视频库"，不吃面板里的位置记忆，
                // 免得手滑选过一次"短剧"后所有单视频都被塞进短剧夹
                saveTarget = 0
                await pick(r, o, idx: 0)
                app.keepAlive.stop()
                return
            }
            if autoPickAfterParse, let r = result, r.videoID.hasPrefix("hg_") {
                // 红果一键流：不自动下、不跳抖音，就地弹面板等选（岛显"等待"）
                BoxIsland.update { $0.phase = "parsing"; $0.note = "已解析，回勾栏选画质" }
            }
            status = "选一个清晰度下载"
        } catch {
            status = "失败：\(error.localizedDescription)"
        }
    }

    // 进度中继：页内进度条 + 灵动岛（岛极简：只在首个字节到达时报一次"下载中"，此后闭嘴到完成）
    private func reportFrac(_ frac: Double, _ sps: Double) {
        Task { @MainActor in
            self.progress = frac
            self.speedText = Naming.fmtSpeed(sps)
            if !self.islandDownAnnounced {
                self.islandDownAnnounced = true
                BoxIsland.update { $0.phase = "down"; $0.note = "下载中" }
            }
        }
    }

    // 一键流完成动作：跳回抖音，盒子退居后台继续传输
    static func launchDouyin() {
        guard let u = URL(string: "douyin://") else { return }
        UIApplication.shared.open(u) { ok in
            if !ok, let u2 = URL(string: "snssdk1128://") {
                UIApplication.shared.open(u2)
            }
        }
    }

    @MainActor
    private func pick(_ res: ParseResult, _ opt: QualityOption, idx: Int) async {
        let dkey = "\(res.videoID)|\(opt.label)"
        result = nil
        islandDownAnnounced = false
        BoxIsland.lastFinal = nil
        busy = true
        defer {
            busy = false
            // 岛统一收尾（end 高优通道，覆盖手动/自动/红果/直链全部路径）
            let fin = status
            BoxIsland.finish(ok: fin.hasPrefix("已保存"), note: fin)
            // v1.10.205: 删 usleep(800ms)——finish 的 Task 继承 @MainActor, 睡眠期间根本跑不了(纯白冻主线程); end 自已有 2s 后台窗
        }
        if opt.url.scheme == "hg" {
            showProgress = true; progress = 0; speedText = ""
            app.keepAlive.start()
            defer { app.keepAlive.stop(); showProgress = false }
            await hongguoRun(res, opt)
            return
        }
        if opt.isHLS {
            showProgress = true; progress = 0; speedText = ""
            do {
                var m3u8 = opt.url.absoluteString
                if savedLink.contains("/videos/") || m3u8.contains("placeholder.local") {
                    status = "刷新流地址（token 时效短）…"
                    let st = try await BoatSite.streams(pageURL: savedLink)
                    if idx < st.count { m3u8 = st[idx].m3u8 }
                }
                let name0 = Naming.fileName(res.author, res.title, opt, vid: res.videoID)
                let baseName = name0.hasSuffix(".mp4") ? String(name0.dropLast(4)) : name0
                let (baseDir, sub) = relDirFor(res.author)
                let nameNoExt = baseName
                status = "下载 m3u8（自动选择引擎，必要时重封装）…"
                let saved = try await HLSSmart.download(
                    baseName: baseName, m3u8Str: m3u8,
                    tok: HLSToken(referer: savedLink.isEmpty ? m3u8 : savedLink, cookie: "", headers: [:]),
                    preferApple: false) { frac, sps in self.reportFrac(frac, sps) }
                let savedSize = (try? FileManager.default.attributesOfItem(atPath: SavePaths.docs.appendingPathComponent(saved).path))?[.size] as? Int ?? 0
                guard savedSize >= 30_000 else {
                    try? FileManager.default.removeItem(at: SavePaths.docs.appendingPathComponent(saved))
                    showProgress = false
                    status = "产物过小(\(savedSize / 1024)KB)：流地址可能已过期，回网页重新播放后再试"
                    return
                }
                let rel = baseDir.isEmpty ? saved : "\(baseDir)/\(sub)/\(saved)"
                if baseDir.isEmpty {
                    // saved 已是相对根路径
                } else {
                    // HLSSmart/HLS 写的是相对路径，位置前缀需在写盘时带上 → 这里直接移动到位
                    let fm = FileManager.default
                    let src = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(saved)
                    let dst = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(rel)
                    try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? fm.removeItem(at: dst)
                    if (try? fm.moveItem(at: src, to: dst)) == nil { throw GError.failed("移动到目标位置失败") }
                }
                _ = nameNoExt
                showProgress = false
                DownloadStore.set(dkey, rel)
                app.refresh()
                if baseDir == "私密" { app.refreshPrivateSeries() }
                if baseDir == "红果短剧" { app.refreshDramaSeries() }
                status = "已保存：\(rel)"
            } catch {
                showProgress = false
                status = "m3u8 下载失败：\(error.localizedDescription)"
            }
            return
        }
        do {
            status = "下载 \(opt.label)…"
            showProgress = true; progress = 0; speedText = ""
            let file = try await DouyinAPI.download(opt.url) { frac, sps in self.reportFrac(frac, sps) }
            showProgress = false
            let sz = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
            guard sz >= 30_000 else {
                try? FileManager.default.removeItem(at: file)
                status = "文件过小(\(sz / 1024)KB)：直链可能已失效，重试或换清晰度"
                return
            }
            let name = Naming.fileName(res.author, res.title, opt, vid: res.videoID)
            let (base, sub) = relDirFor(res.author)
            let rel = base.isEmpty ? name : "\(base)/\(sub)/\(name)"
            if SavePaths.write(file, rel: rel) {
                DownloadStore.set(dkey, rel)
                app.refresh()
                if base == "私密" { app.refreshPrivateSeries() }
                if base == "红果短剧" { app.refreshDramaSeries() }
                status = "已保存：\(rel)"
                // v1.10.135 完工跳回全路径: 用户连下多条要挨个查验, 存好即弹回抖音继续抄下一条
                // (仅抖音系链接跳, 红果/小站链接不瞎弹; 开关 autoReturnV1 统管)
                if app.autoReturn, parsedLink.contains("douyin") {
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        Self.launchDouyin()
                    }
                }
            } else {
                status = "保存失败：无法写入目录"
            }
        } catch {
            showProgress = false
            status = "下载失败：\(error.localizedDescription)"
        }
    }

    // v1.10.118 快捷线感速: 预订单/lift 直取没有逐字节回调, 下完拿落盘体积÷用时补一报,
    // 场页发车批量与分享链批量从此同权显示速度
    private func epSpeed(_ rel: String, _ t0: Date) {
        let p = SavePaths.docs.appendingPathComponent(rel).path
        guard let sz = try? FileManager.default.attributesOfItem(atPath: p)[.size] as? Int64,
              sz > 0 else { return }
        let sps = Double(sz) / max(0.15, Date().timeIntervalSince(t0))
        speedText = Naming.fmtSpeed(sps)
    }

    // 剧场页发车单(v1.10.15): 场→详情→整剧下载 送回本页合成 hg:// 单直接批量
    private func consumeHgWant() {
        guard let w = app.hgWant else { return }
        app.hgWant = nil
        let res = ParseResult(videoID: "hg:" + w.sid, title: w.title, author: "", options: [])
        var opt = QualityOption(label: "红果 1080P", url: Hongguo.hgURL(w.sid, "1080"),
                                width: 1080, height: 1920, sizeBytes: 0, isOriginal: false)
        // 详情页选集直发(v1.10.36): 带 range 就只下选中集
        if !w.eps.isEmpty {
            let rs = w.eps.sorted().map(String.init).joined(separator: ",")
            if let enc = rs.addingPercentEncoding(withAllowedCharacters: .alphanumerics),
               let u = URL(string: opt.url.absoluteString + "?range=" + enc) {
                opt = QualityOption(label: "红果 1080P · 自选\(w.eps.count)集", url: u,
                                    width: 1080, height: 1920, sizeBytes: 0, isOriginal: false)
            }
        }
        status = "剧场发车：\(w.title)"
        // v1.10.118 场页批量补挂进度条(分享链批量早就有 这边一直光显字)
        showProgress = true; progress = 0; speedText = ""
        Task { await hongguoRun(res, opt) }
    }

    // 红果整剧批量：逐集 resolve → 下载 → CENC 解密 → 落库 短剧/<剧名>/第NN集.mp4
    // 续命符版: 全程静音循环防挂起(用户实锤退 App 下载就冻)
    private func hongguoRun(_ res: ParseResult, _ opt: QualityOption) async {
        app.keepAlive.start()    // 老 BGKeepAlive: 红果批量是进程内串行, 不吃后台会话待遇必须续命
        await hongguoRunBody(res, opt)
        // v1.10.102 灰度自救: 红果这两天开关门像电风扇(12:36开/13:39关/16:45开/17:35关),
        // 批量一集没吞到且正踩熔断 → 原地等 120s 放闸, 清熔断自动再战一轮, 免用户手动重投
        if !Task.isCancelled, HGCurrent.softBlocked,
           status.hasPrefix("红果失败于") || status.hasPrefix("红果下载失败") {
            let mins = max(1, (HGCurrent.softBlockLeft + 59) / 60)
            status = "红果灰度关门了，等 \(mins) 分钟自动再战…"
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            if !Task.isCancelled {
                HGCurrent.clearSoftBlock()
                await hongguoRunBody(res, opt)
            }
        }
        app.keepAlive.stop()
    }

    private func hongguoRunBody(_ res: ParseResult, _ opt: QualityOption) async {
        guard let c = Hongguo.client else { status = "红果引擎初始化失败"; return }
        let sid = opt.url.host() ?? ""
        let def = opt.url.lastPathComponent
        guard !sid.isEmpty else { status = "红果剧集ID缺失"; return }
        do {
            status = "红果列全集…"
            let all = try await Hongguo.episodes(sid)
            let play = all.filter { $0.playable }
            var list = play.isEmpty ? all : play
            guard !list.isEmpty else { status = "红果没有可播分集"; return }
            let q = opt.url.query ?? ""
            if q.contains("one") {
                list = Array(list.prefix(1))
            } else {
                let rg = URLComponents(url: opt.url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "range" })?.value ?? ""
                if !rg.isEmpty {
                    let want = epRangeSet(rg)
                    if !want.isEmpty { list = list.filter { want.contains($0.number) } }
                }
            }
            if list.isEmpty {
                status = "自选的集数这部剧里没有或不可播（该剧有效编号 1–\(all.count)）"
                return
            }
            let n = list.count
            let seriesName = Naming.sanitize(res.title)
            var okN = 0, failN = 0, liftFailRun = 0   // v150: lift连拍空计数(水闸已除名, 连败5=门全塌收工)
            // v1.10.98 批发取址: 逐集连枪吃网关软拒(真机13:24第24集案), batch 口一单30集
            // v1.10.101: V5 方言预订单(打11-20新门, PC实测出货)优先, 新方言 batch 第二腿
            // v1.10.123 下载与弹幕/档案并行(用户金点子): 下载吃 CDN 带宽、取址吃接口、弹幕吃列表口,
            // 三线互不抢道 → 收割提前发车, 下载多少分钟弹幕就白飘多少分钟, 收尾不再干等
            HGTrail.note("hgrun early sid=\(sid) n=\(n)")
            let earlyDir = SavePaths.docs.appendingPathComponent("红果短剧/\(seriesName)", isDirectory: true)   // v193 档案与视频同柜
            let earlyPairs = all.filter { $0.playable && $0.number > 0 }.map { (num: $0.number, id: $0.id) }
            // v1.10.154: 冲刺礼让位下载(14:35判每集慢的共犯之一=开局6s并发冲刺抢道),
            // 下载先滚9秒再起弹幕/档案, 那时首集已入库, 抢道也抢不过几毫秒
            Task {
                try? await Task.sleep(nanoseconds: 9_000_000_000)
                await SeriesMetaStore.harvest(c, sid: sid, title: seriesName, dir: earlyDir)
                await DanmakuStore.harvest(c, sid: sid, eps: earlyPairs, dir: earlyDir)
            }
            for (i, ep) in list.enumerated() {
                if Task.isCancelled { break }
                let num = ep.number > 0 ? ep.number : i + 1
                let rel = "红果短剧/\(seriesName)/" + String(format: "第%02d集.mp4", num)   // v189 红果直下归红果短剧柜
                if SavePaths.exists(rel: rel) {
                    okN += 1
                    progress = Double(i + 1) / Double(n)
                    continue
                }
                status = String(format: "红果 %d/%d 集 · %@", i + 1, n, def)
                var savedOK = false
                var tried = 0
                var lastWhy = ""
                while !savedOK && tried < 3 {
                    tried += 1
                    if tried > 1 {
                        try? await c.resetDevice()
                        status = String(format: "红果第 %d 集密钥被掐，换设备重试 %d/3…", i + 1, tried)
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                    }
                    let prbOpt: PlaybackResult?
                    var resolveErr = ""
                    if ParseView.sdkResolveDead {
                        prbOpt = nil
                        resolveErr = "SDK resolve 已判死(本批跳过每集三连仪式)"
                    } else {
                        do { prbOpt = try await Hongguo.attempt(c) { try await c.resolvePlayback(ep.id) } }
                        catch let e {
                            prbOpt = nil; resolveErr = e.localizedDescription
                            // v154: resolvePlayback 只服务播放口 —— attempt 内部已含三连+退避,
                            // 抛出来即判死全批(旧版只认含empty文案, 最终throw漏判 → 14:35遗嘱每集仍白烧10s)
                            ParseView.sdkResolveDead = true
                            HGTrail.note("hgrun SDK resolve 判死, 本批后续集直飞注册设备")
                        }
                    }
                    guard resolveErr.isEmpty, let prb = prbOpt,
                          let st = Hongguo.chooseStream(prb.playback, def: def),
                          let su = Hongguo.streamURL(st) else {
                        // SDK 路被闸死 → lift 注册设备通道 (thl换心主炮+五头备炮; 软熔断90s自带装死)
                        var liftOK = false
                        var liftWhy = ""
                        do {
                            if !HongguoLift.didSelfCheck {
                                HongguoLift.didSelfCheck = true
                                NSLog("HGlift selfcheck " + HongguoLift.selfCheckLine())
                            }
                            let lf = try await HongguoLift.resolve(vid: ep.id)
                            status = "lift 注册设备取流 \(lf.definition)，下载中…"
                            let t1 = Date()
                            (liftOK, liftWhy) = await saveLift(lf, rel: rel)
                            if liftOK { epSpeed(rel, t1) }   // v1.10.118 同补事后感速
                        } catch let e { liftWhy = "lift " + e.localizedDescription }
                        if liftOK {
                            lastWhy = ""
                            liftFailRun = 0
                            savedOK = true
                            continue
                        }
                        // v1.10.150 御旨: 720 水闸退餐 —— App 各炮全空=本集记失败缺集,
                        // 连败5集=本批门塌收工(缺集下次投集自动重试), 不再无限装死开枪
                        lastWhy = (resolveErr.isEmpty ? "no stream" : resolveErr) + " | " + liftWhy
                        if liftWhy.contains("HTTP200 len=0") || liftWhy.contains("软钉子") || liftWhy.contains("空响应") || liftWhy.contains("弃权") {
                            liftFailRun += 1
                            if liftFailRun >= 4 {   // v154: 判死生效后每连败只~1s, 4集足够定性门塌
                                HGTrail.note("hgrun 连败5集收工(门全塌, 缺集下次投集自动重试)")
                                break
                            }
                        }
                        continue
                    }
                    let baseFrac = Double(i) / Double(n)
                    let tmp: URL
                    do {
                        tmp = try await DouyinAPI.download(su) { f, sps in
                            self.reportFrac(baseFrac + f / Double(n), sps)
                        }
                    } catch let e { lastWhy = "download: " + e.localizedDescription; continue }
                    var encSize = 0
                    if prb.playback.protected {
                        if let ck = prb.contentKey?.key, !ck.isEmpty,
                           let data = try? Data(contentsOf: tmp),
                           let clear = CencMP4.decrypt(data, keyHex: ck) {
                            let dest = SavePaths.docs.appendingPathComponent(rel)
                            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                                     withIntermediateDirectories: true)
                            try? FileManager.default.removeItem(at: dest)
                            savedOK = (try? clear.write(to: dest)) != nil
                        } else { lastWhy = "decrypt-nil/keys" }
                        if !savedOK, tried == 3,
                           let data = try? Data(contentsOf: tmp) {
                            encSize = data.count
                            Hongguo.saveBlackBox(ep: ep.id, sid: sid, def: def, stage: lastWhy,
                                                 prot: prb.playback.protected,
                                                 key: prb.contentKey?.key ?? "",
                                                 kver: prb.contentKey?.version ?? "",
                                                 ckErr: prb.contentKeyError?.localizedDescription ?? "-",
                                                 bytes: data)
                        }
                    } else {
                        savedOK = SavePaths.write(tmp, rel: rel)
                        if !savedOK { lastWhy = "save: 明文写入失败（存储满?）" }
                    }
                    try? FileManager.default.removeItem(at: tmp)
                }
                if savedOK { okN += 1 }
                else {
                    showProgress = false
                    failN += 1
                    app.refresh()
                    app.refreshDramaSeries()
                    status = "红果失败于第 \(i + 1) 集 [\(lastWhy)]，黑匣子已存 HongguoDebug；已下 \(okN)/\(n)"
                    break
                }
                progress = Double(i + 1) / Double(n)
                DownloadStore.set("hg|\(sid)|\(num)|\(def)", rel)
                if i + 1 < n { try? await Task.sleep(nanoseconds: 700_000_000) }   // 温和限速防风控
            }
            showProgress = false
            if okN > 0 {
                try? FileManager.default.removeItem(
                    at: SavePaths.docs.appendingPathComponent("HongguoDebug", isDirectory: true))   // 成功即清黑匣子
                app.refresh()
                app.refreshDramaSeries()
                status = failN > 0
                    ? "已保存：短剧/\(seriesName)（\(okN)/\(n) 集，缺 \(failN) 集）"
                    : "已保存：短剧/\(seriesName)（共 \(n) 集）"
                // v1.10.123 档案+弹幕已在批量开跑前提前收割(与下载并行), 此处不再补拉
            } else if !status.hasPrefix("红果失败于") {
                status = "红果下载失败：没有一集成功（可能接口风控，稍后再试）"
            }
        } catch {
            showProgress = false
            status = "红果失败：\(error.localizedDescription)"
        }
    }

    //  lift/预订单 通用落盘: 下载 → (有 key 则 CENC 解密) → 写库, 返回 (成功?, 失败原因)
    private func saveLift(_ lf: HongguoLift.Lift, rel: String) async -> (Bool, String) {
        do {
            let tmpL = try await HongguoLift.download(
                lf.url,
                onProgress: { got, exp, sps in
                    // v152/v153 实时网速(用户点名): 0.35s 一刷, 带总大小分母看得懂进度
                    let tot = exp > 0 ? String(format: " / %.0f MB", Double(exp) / 1_048_576) : ""
                    status = String(format: "⬇ %.1f MB/s · 已收 %.0f MB%@", sps / 1_048_576, Double(got) / 1_048_576, tot)
                },
                onRace: { h, sps in
                    status = String(format: "🏎️ 抢池得胜 %@ %.1f MB/s，全速下载中…",
                                    h.replacingOccurrences(of: "-reading-video.qznovelvod.com", with: ""),
                                    sps / 1_048_576)
                })
            defer { try? FileManager.default.removeItem(at: tmpL) }
            if lf.keyHex.isEmpty {
                if SavePaths.write(tmpL, rel: rel) { return (true, "") }
                return (false, "明文存盘失败")
            }
            guard let data = try? Data(contentsOf: tmpL),
                  let clear = CencMP4.decrypt(data, keyHex: lf.keyHex) else {
                return (false, "解密失败 key=\(lf.keyHex.prefix(8))…")
            }
            let dest = SavePaths.docs.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: dest)
            if (try? clear.write(to: dest)) != nil { return (true, "") }
            return (false, "解密后存盘失败")
        } catch let e {
            return (false, "下载 " + e.localizedDescription)
        }
    }

    private func relDirFor(_ author: String) -> (String, String) {
        let sub = Naming.sanitize(author.isEmpty ? "未命名" : author)
        switch saveTarget {
        case 1: return ("私密", sub)
        case 2: return ("红果短剧", sub)
        default: return ("抖音视频", "")   // v1.10.189 单集归架, 库根不再散件
        }
    }

    private func isDownloaded(_ res: ParseResult, _ opt: QualityOption) -> Bool {
        guard let rel = DownloadStore.map()["\(res.videoID)|\(opt.label)"] else { return false }
        return SavePaths.exists(rel: rel)
    }

}

// 集数范围解析："1-5,8,11-13" → Set；坏片段整体返回空
func epRangeSet(_ s: String) -> Set<Int> {
    var out = Set<Int>()
    for part in s.split(separator: ",") {
        let t = part.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { continue }
        if let dash = t.firstIndex(of: "-") {
            let a = Int(t[t.startIndex..<dash]), b = Int(t[t.index(after: dash)...])
            guard let a = a, let b = b, b >= a, b - a < 200 else { return [] }
            for k in a...b { out.insert(k) }
        } else {
            guard let n = Int(t), n > 0 else { return [] }
            out.insert(n)
        }
    }
    return out
}

// MARK: - 清晰度选择（带存入位置）
struct QualitySheet: View {
    let result: ParseResult
    @Binding var target: Int
    let downloaded: (QualityOption) -> Bool
    let onPick: (QualityOption, Int) -> Void
    let onPickImages: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmOpt: QualityOption?
    @State private var confirmIdx = 0
    @State private var hgScope = 0            // 红果：0全集 1仅第1集 2自定义
    @State private var hgRange = ""           // 如 1-5,8,11-13

    private var isHg: Bool { result.videoID.hasPrefix("hg_") }

    // "1-5,8,11-13" → 排序去重集合（借用文件级 epRangeSet）
    private var hgPicked: [Int] { isHg && hgScope == 2 ? Array(epRangeSet(hgRange)).sorted() : [] }

    private var hgHintText: String {
        if !hgPicked.isEmpty { return "将下载 \(hgPicked.count) 集 · 最大 \(hgPicked.last!)" }
        return hgRange.trimmingCharacters(in: .whitespaces).isEmpty
            ? "输入集数或区间，逗号分隔；空=按全集"
            : "格式不对，将按全集下载"
    }

    private func scoped(_ opt: QualityOption) -> QualityOption {
        guard isHg, hgScope != 0 else { return opt }
        if hgScope == 1 {
            let u = URL(string: opt.url.absoluteString + "?one") ?? opt.url
            return QualityOption(label: opt.label + " · 仅第1集", url: u,
                                 width: opt.width, height: opt.height,
                                 sizeBytes: opt.sizeBytes / 40, isOriginal: opt.isOriginal)
        }
        let picked = hgPicked
        guard !picked.isEmpty else { return opt }   // 自定义格式错：按全集兜底
        let rs = picked.map(String.init).joined(separator: ",")
        let u = URL(string: opt.url.absoluteString + "?range=" + rs.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!) ?? opt.url
        return QualityOption(label: opt.label + " · 自选\(picked.count)集", url: u,
                             width: opt.width, height: opt.height,
                             sizeBytes: opt.sizeBytes / 1000 * max(1, picked.count), isOriginal: opt.isOriginal)
    }

    private var author: String { Naming.sanitize(result.author.isEmpty ? "未命名" : result.author) }

    var body: some View {
        NavigationStack {
            List {
                if !result.images.isEmpty {
                    Section {
                        Button {
                            onPickImages()
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "photo.on.rectangle.angled").font(.title3)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("图集 · \(result.images.count) 张").font(.body)
                                    Text("存入 App 库页图集区（不写系统相册）")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.down.circle").font(.title3)
                            }
                        }.foregroundStyle(.primary)
                    } header: {
                        Text("\(result.author.isEmpty ? "" : result.author + " · ")\(result.title)")
                            .font(.caption).lineLimit(2)
                    }
                    if result.options.isEmpty {
                        Section { Text("图文作品没有视频流").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !result.options.isEmpty {
                    Section("存入位置") {
                        Picker("存入位置", selection: $target) {
                            Text("抖音视频").tag(0)   // v189 单集架
                            Text("私密/\(author)").tag(1)
                            Text("红果短剧/\(author)").tag(2)   // v193 改口
                        }
                        .pickerStyle(.segmented)
                    }
                    if isHg {
                        Section("下载范围") {
                            Picker("范围", selection: $hgScope) {
                                Text("全集").tag(0)
                                Text("仅第1集").tag(1)
                                Text("自定义").tag(2)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            if hgScope == 2 {
                                TextField("如 1-5,8,11-13", text: $hgRange)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled(true)
                                    .keyboardType(.numbersAndPunctuation)
                                Text(hgHintText)
                                    .font(.caption)
                                    .foregroundStyle(hgPicked.isEmpty ? Color.secondary : Color.blue)
                            }
                        }
                    }
                    Section {
                        ForEach(Array(result.options.enumerated()), id: \.offset) { idx, opt in
                            Button {
                                if downloaded(opt) { confirmIdx = idx; confirmOpt = opt } else { onPick(scoped(opt), idx) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(opt.label + (opt.isOriginal ? "  ⭐" : "")).font(.body)
                                        Text("\(opt.width)×\(opt.height) · \(Naming.fmtSize(opt.sizeBytes))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if downloaded(opt) { Text("已下载").font(.caption).foregroundStyle(.green) }
                                }
                            }.foregroundStyle(.primary)
                        }
                    } header: {
                        Text("\(result.author.isEmpty ? "" : result.author + " · ")\(result.title)")
                            .font(.caption).lineLimit(2)
                    }
                }
            }
            .alert("已经下载过",
                   isPresented: Binding(get: { confirmOpt != nil }, set: { if !$0 { confirmOpt = nil } }),
                   presenting: confirmOpt) { opt in
                Button("取消", role: .cancel) {}
                Button("重新下载") { onPick(opt, confirmIdx) }
            } message: { _ in
                Text("这个清晰度之前已下载过（按当前存入位置判断），要重新下载吗？")
            }
            .navigationTitle("选择清晰度")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
