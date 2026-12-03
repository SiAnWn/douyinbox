import SwiftUI
import UIKit
import AVFoundation

// ================= 糖心 vlog 应用层（v1.10.196 首发）=================
// 入口：印(设置)页 工具 段一条 NavigationLink + 一键开关（@AppStorage "txOn"）。
// 存储：扁平落 私密/糖心/<名>.mp4 —— 成人内容自动藏进面容锁后的私密架，零新增库 UI。
// 断点：HLSKit resumeStem 稳定区 Documents/.txhls/<md5(相对名)>.ts + 边车计数；
//       每次 run 现取 detail 拿新 hash 的 m3u8（清单绝不落盘缓存），续传靠重新拉清单跳过已完成分片。
// 熔断：2002（票死）→ 整源自动关（txOn=false），红果/抖音半点不受累（§10-9）。

// MARK: - 开关（默认开；协议级失败会自动拨灭）
enum TxPrefs {
    static var on: Bool {
        get { UserDefaults.standard.object(forKey: "txOn") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "txOn") }
    }
}

// MARK: - 小工具
// "36:10" / "00:41:36" → 秒
func txDurSec(_ s: String?) -> Int {
    guard let s, !s.isEmpty else { return 0 }
    let p = s.components(separatedBy: ":").compactMap { Int($0) }
    if p.count == 3 { return p[0] * 3600 + p[1] * 60 + p[2] }
    if p.count == 2 { return p[0] * 60 + p[1] }
    if p.count == 1 { return p[0] }
    return 0
}
// 1080p 实测 ~1.4MB/4s 分片 → 体积粗估
func txEstStr(_ sec: Int) -> String {
    guard sec > 0 else { return "时长未知" }
    let mb = Double(sec) / 4.0 * 1.4
    return mb >= 950 ? String(format: "约 %.2f GB", mb / 1024.0) : String(format: "约 %.0f MB", mb)
}
func txFriendly(_ e: Error) -> String {
    if let l = e as? LocalizedError, let d = l.errorDescription { return d }
    return e.localizedDescription
}
// 熔断：只有票死(2002)才整源关闭；4002 之类业务错不动开关
func txBreaker(_ e: Error) -> Bool {
    guard let a = e as? TxApiError, a.isAuth else { return false }
    TxPrefs.on = false
    HGTrail.note("tx breaker off code=" + a.code)
    return true
}
// 命名自_roll（Naming.fileName 绑着 QualityOption，糖心不沾抖音画质档这套）
// 扁平库防覆盖：标题空必挂 id 尾缀（同作者同名不同片各留其名）
func txFileName(_ author: String, _ title: String, _ id: String) -> String {
    let a = Naming.sanitize(author), c = Naming.sanitize(title)
    var base = [a, c].filter { !$0.isEmpty }.joined(separator: " · ")
    if c.isEmpty { base += "_" + String(id.suffix(8)) }
    if base.isEmpty { base = "糖心_" + String(id.suffix(8)) }
    if base.count > 60 { base = String(base.prefix(60)) }
    return base
}

// MARK: - 跳转路牌（v38 骨架：单一 Route 枚举；本页只推详情一种）
enum TxRoute: Hashable {
    case item(String)
}

// MARK: - 首页 VM（板块轨 + 搜索轨双轨分池，v29 血案教训）
@MainActor
final class TxVM: ObservableObject {
    @Published var blocks: [TxBlock] = []
    @Published var loading = false
    @Published var note = ""
    @Published var status = ""              // 转圈期间的进度话术（v198：慢线 15~25s 别让人盲等）

    // 搜索独立轨（不与板块池互踩）
    @Published var smode = false
    @Published var sres: [TxItem] = []
    @Published var sbusy = false
    @Published var snote = ""
    @Published var squery = ""
    @Published var scur = 1
    @Published var slast = 1
    private var sseen = Set<String>()
    private var sgen = 0                      // 二次搜索代号：迟到页整包作废（v42 机制）

    func loadIfNeeded() {
        guard blocks.isEmpty, !loading, TxPrefs.on else { return }
        Task { await self.loadAsync() }
    }
    func reload() async { await loadAsync() }  // 下拉刷新走这条

    private func loadAsync() async {
        guard !loading, TxPrefs.on else { return }
        loading = true
        defer { loading = false; status = "" }
        do {
            status = "板块握手第 1 发（慢线要 15~25 秒，别退页面）…"
            var all = try await AvboxTxVlog.shared.navBlock(page: 1)
            status = "板块第 2 包…"
            if let p2 = try? await AvboxTxVlog.shared.navBlock(page: 2) { all += p2 }
            var seen = Set<String>()
            var out: [TxBlock] = []
            for b in all {
                guard !seen.contains(b.id) else { continue }   // 两页撞车去重
                seen.insert(b.id)
                let vids = (b.items ?? []).filter { $0.type == "video" }
                guard !vids.isEmpty else { continue }          // 广告/小方块纯图板块自然出局
                var nb = b
                nb.items = vids
                out.append(nb)
            }
            blocks = out
            note = out.isEmpty ? "板块是空的（上游可能整批改版），下拉再试" : ""
        } catch {
            if txBreaker(error) { note = "票失效，已自动关源" }
            else { note = "板块没拉到：" + txFriendly(error) }
        }
    }

    func doSearch(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { exitSearch(); return }
        guard TxPrefs.on else { snote = "糖心源已关闭"; smode = true; return }
        sgen += 1
        let my = sgen
        smode = true; squery = t
        sres = []; scur = 1; slast = 1; sseen = []
        snote = ""; sbusy = true
        Task { @MainActor in
            do { try await self.pullSearch(t, page: 1, my: my) }
            catch {
                if my == self.sgen { self.sbusy = false
                    if txBreaker(error) { self.snote = "票失效，已自动关源" }
                    else { self.snote = "搜索失败：" + txFriendly(error) }
                }
            }
        }
    }
    private func pullSearch(_ q: String, page: Int, my: Int) async throws {
        let resp = try await AvboxTxVlog.shared.search(q, page: page)
        guard my == sgen else { return }                      // 迟到页整包作废
        var add: [TxItem] = []
        for it in resp.data ?? [] where it.type != "image" {
            if sseen.insert(it.id).inserted { add.append(it) }
        }
        sres += add
        scur = page
        slast = Int(resp.last_page ?? "") ?? 1
        snote = "共 \(resp.total ?? "?") 条 · 第 \(page)/\(slast) 页"
        sbusy = false
    }
    func moreSearch() {
        guard !sbusy, scur < slast, !squery.isEmpty else { return }
        sbusy = true
        let my = sgen, q = squery, pg = scur + 1
        Task { @MainActor in
            do { try await self.pullSearch(q, page: pg, my: my) }
            catch {
                if my == self.sgen { self.sbusy = false; self.snote = "翻页失败：" + txFriendly(error) }
            }
        }
    }
    func exitSearch() {
        sgen += 1
        smode = false; sres = []; snote = ""; squery = ""; sbusy = false
    }
}

// MARK: - 缩图（.bnc 解密 + 内存缓存；宿主恒渲染占位，v47 铁律：.task 别挂会变空的视图）
struct TxThumb: View {
    let url: String?
    var w: CGFloat = 110
    var h: CGFloat = 155
    var fill: Bool = false
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            if let ui = img {
                Image(uiImage: ui).resizable().scaledToFill()
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(width: fill ? nil : w, height: h)
        .frame(maxWidth: fill ? .infinity : nil)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            guard let u = url, !u.isEmpty else { return }
            if let c = TxThumbCache.shared.get(u) { img = c; return }
            let out = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let x = URL(string: u),
                      let (data, _) = try? await TxNet.session.data(from: x),
                      let jpg = TxCover.decode(data) else { return nil }
                return UIImage(data: jpg)
            }.value
            if let o = out {
                TxThumbCache.shared.put(u, o)
                if img == nil { img = o }
            }
        }
    }
}

// MARK: - 卡片（110×155 竖卡 + 时长/付费徽）
struct TxCard: View {
    let item: TxItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomTrailing) {
                TxThumb(url: item.img, w: 110, h: 155)
                if let dur = item.duration, !dur.isEmpty {
                    Text(dur)
                        .font(.system(size: 10, weight: .semibold)).foregroundColor(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.black.opacity(0.68)).clipShape(Capsule())
                        .padding(4)
                }
            }
            .overlay(alignment: .topLeading) { payBadge.padding(4) }
            Text(item.name ?? "")
                .font(.caption).lineLimit(2)
                .frame(width: 110, alignment: .leading)
            if let c = item.click, !c.isEmpty {
                Text(c + " 次观看").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    .frame(width: 110, alignment: .leading)
            }
        }
        .frame(width: 110, alignment: .leading)
    }

    @ViewBuilder private var payBadge: some View {
        if item.pay_type == "vip" {
            Text("VIP")
                .font(.system(size: 9, weight: .bold)).foregroundColor(.black)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color(red: 1.0, green: 0.84, blue: 0.32)).clipShape(Capsule())
        } else if item.pay_type == "money", let m = item.money, !m.isEmpty {
            Text("¥" + m)
                .font(.system(size: 9, weight: .bold)).foregroundColor(.white)
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(HgAcc.c).clipShape(Capsule())
        }
    }
}

// MARK: - 主页（印→工具 推入；本页发起跳转，故自带 navigationDestination，v37 铁律）
// 真机案（v197 遗嘱二连）：封面异步到位打断 NavigationLink 推屏动画 = 点卡"没反应"其实 path 里压了页
// （v1.10.34 闪屏案同病）→ 本页自带 NavigationStack(path:)+卡片 Button 程序化 append，三合一铁律。
struct TxVlogView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm = TxVM()
    @State private var query = ""
    @State private var path: [TxRoute] = []     // 自带小栈：Settings 栈里再开一层，跳转自治（v198）
    @AppStorage("txOn") private var txOn = true

    var body: some View {
        NavigationStack(path: $path) {
        Group {
            if !txOn {
                VStack(spacing: 14) {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 40)).foregroundStyle(.secondary)
                    Text("糖心源已关闭").font(.title3.bold())
                    Text("票失效自动关源，或你手动关的。\n红果、抖音各条线不受影响。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("开启糖心源") { TxPrefs.on = true }
                        .buttonStyle(.borderedProminent).tint(HgAcc.c)
                }
                .frame(maxWidth: .infinity, minHeight: 320)
            } else if vm.smode {
                searchPage
            } else {
                railsPage
            }
        }
        .navigationTitle("糖心 vlog")
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, prompt: "搜糖心影片")
        .onSubmit(of: .search) { vm.doSearch(query) }
        .navigationDestination(for: TxRoute.self) { r in
            switch r {
            case .item(let id): TxDetailView(itemID: id)
            }
        }
        .onAppear { if txOn { vm.loadIfNeeded() } }
        .onChange(of: txOn) { on in if on { vm.loadIfNeeded() } }
        }
    }

    private var railsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if vm.loading && vm.blocks.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        if !vm.status.isEmpty {
                            Text(vm.status).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 50)
                }
                if !vm.note.isEmpty {
                    Text(vm.note).font(.caption).foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(vm.blocks) { b in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(b.name ?? "板块").font(.headline)
                            Spacer()
                            Text("\((b.items ?? []).count)").font(.caption2).foregroundStyle(.secondary)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(b.items ?? []) { it in
                                    Button { path.append(.item(it.id)) } label: { TxCard(item: it) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                Text("板块取前 10 条 · 长片直接下载进私密（面容锁后）")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.bottom, 30)
        }
        .refreshable { if txOn { await vm.reload() } }
    }

    private var searchPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("“\(vm.squery)” 的糖心搜索").font(.headline)
                Spacer()
                Button("退出搜索") { vm.exitSearch() }.font(.caption)
            }
            .padding(.horizontal, 12)
            if !vm.snote.isEmpty {
                Text(vm.snote).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 10)], spacing: 12) {
                    ForEach(vm.sres) { it in
                        Button { path.append(.item(it.id)) } label: { TxCard(item: it) }
                            .buttonStyle(.plain)
                    }
                    if vm.sbusy { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8) }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            if !vm.sbusy && vm.scur < vm.slast && !vm.sres.isEmpty {
                Button("加载更多（第 \(vm.scur + 1) 页）") { vm.moreSearch() }
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 16)
            }
        }
    }
}

// MARK: - 详情 VM
@MainActor
final class TxDetailVM: ObservableObject {
    let id: String
    init(id: String) { self.id = id }

    @Published var detail: TxDetail?
    @Published var loading = false
    @Published var status = ""
    @Published var frac = 0.0
    @Published var speed = ""
    @Published var downloading = false
    @Published var quotaWarn = false

    func fetch() {
        guard !loading, detail == nil else { return }
        loading = true
        status = "取票 + 取详情（慢线可能要 30 秒，耐心等）…"
        Task { @MainActor in
            defer { self.loading = false }
            do {
                var d = try await AvboxTxVlog.shared.detail(self.id)
                if d.free_play?.limit == "y" {              // 免费配额尽 → 刷票重试一手（§12 策略）
                    AvboxBox.shared.invalidate()
                    let d2 = try await AvboxTxVlog.shared.detail(self.id)
                    d = d2
                    if d2.free_play?.limit == "y" {         // 新票也 y = 今日配额真尽了：只报不杀
                        self.quotaWarn = true
                        self.status = "今日预览配额已尽：只能试看，明天再来（不算失败）"
                    } else {
                        self.status = ""
                    }
                } else {
                    self.status = ""
                }
                self.detail = d
            } catch {
                if txBreaker(error) { self.status = "票失效，已自动关源（印页开关处可重开）" }
                else { self.status = "详情没拿到：" + txFriendly(error) }
            }
        }
    }

    private func pickLink(_ d: TxDetail) -> TxPlayLink? {
        let ls = d.play_links ?? []
        return ls.first { $0.code == "line2" && !($0.m3u8_url ?? "").isEmpty }
            ?? ls.first { $0.code == "line1" && !($0.m3u8_url ?? "").isEmpty }
            ?? ls.first { !($0.m3u8_url ?? "").isEmpty }
    }

    func run(_ app: AppState) {
        guard !downloading else { return }
        guard TxPrefs.on else { status = "糖心源已关闭，去印页开关处打开"; return }
        downloading = true; frac = 0; speed = ""; status = "核对播放表…"
        Task { @MainActor in
            defer { self.downloading = false }
            do {
                // m3u8 里的 hash 现取现用：每次 run 都重新 detail，旧清单绝不复用
                guard let d = try? await AvboxTxVlog.shared.detail(self.id) else {
                    throw GError.failed("播放地址没核对到（票或线路问题），稍后重试")
                }
                self.detail = d
                guard d.free_play?.limit != "y" else {
                    self.quotaWarn = true
                    throw GError.failed("今日预览配额已尽，不下半成品，明天再来")
                }
                guard let link = self.pickLink(d) else { throw GError.noStream }
                let b = try await AvboxTxVlog.shared.base()
                guard let m3u8 = AvboxTxVlog.shared.m3u8URL(link, base: b) else { throw GError.noStream }
                if m3u8.contains("/preview/") {             // §5 判据：预览路数不算成品
                    throw GError.failed("拿到的是预览地址（配额没回满），过会儿再下")
                }
                let author = (d.user?.nickname?.isEmpty == false ? d.user?.nickname
                               : (d.actors?.first?.nickname ?? "")) ?? ""
                let base = txFileName(author, d.name ?? "", d.id)
                let relBase = "私密/糖心/" + base
                let stem = SavePaths.docs.appendingPathComponent(
                    ".txhls/" + AvboxCrypto.md5Hex(relBase) + ".ts")
                app.keepAlive.start()
                defer { app.keepAlive.stop() }
                self.status = "搬运中（断过电再点同片会自动续传）"
                let rel = try await HLSSmart.download(
                    baseName: relBase, m3u8Str: m3u8, tok: HLSToken(), preferApple: false,
                    resumeStem: stem, restuff: false
                ) { f, bps in
                    Task { @MainActor in
                        self.frac = max(self.frac, f)
                        self.speed = Naming.fmtSpeed(bps)
                    }
                }
                // 成品验尺：过小 = 预览/烂档，清掉别污染库（§10-6 预览档不当成品）
                let stored = SavePaths.docs.appendingPathComponent(rel)
                let sz = (try? FileManager.default.attributesOfItem(atPath: stored.path)[.size] as? Int) ?? 0
                guard sz >= 30_000 else {
                    try? FileManager.default.removeItem(at: stored)
                    throw GError.failed("成品过小（多半是预览段），没入库，稍后重下")
                }
                // 转正 mp4：v203 起先自己封（AVFoundation 不吃裸 .ts，两档 preset 一律 st=4 的老账），
                // 自搓失败才回退 Apple 转换器（passthrough 首败换 HighestQuality，v143 码表）；两路都败保 .ts
                var saved = rel
                let mp4Rel = ((rel as NSString).deletingPathExtension ?? rel) + ".mp4"
                var turned = await TxMp4.convert(src: stored, destRel: mp4Rel)
                if !turned { turned = await TxExport.toMp4(from: stored, destRel: mp4Rel) }
                if turned {
                    try? FileManager.default.removeItem(at: stored)
                    saved = mp4Rel
                }
                DownloadStore.set("tx|" + d.id, saved)
                txWriteMeta(d)
                app.refresh(); app.refreshPrivateSeries()
                let tail = saved.hasSuffix(".mp4") ? "" : "（mp4 封装未成，先存原始 .ts 档，再点一次可续）"
                self.status = "已保存到 私密·糖心 ✓" + tail
                HGTrail.note("tx dl ok " + saved)
                BoxIsland.finish(ok: true, note: "糖心 · " + String((d.name ?? "").prefix(28)))
            } catch {
                let fr = txFriendly(error)
                if txBreaker(error) { self.status = "票失效，已自动关源（印页开关处可重开）" }
                else { self.status = "没成：" + fr + "（续传存档在，再点即接着搬）" }
                HGTrail.note("tx dl err " + String(fr.prefix(80)))
                BoxIsland.finish(ok: false, note: "糖心：" + String(fr.prefix(60)))
            }
        }
    }
}

// MARK: - .ts/.mov → mp4 导出（preset 字面量走仓内 AppleM4A 同款老 API，CI SDK 实证能编）
enum TxExport {
    static func toMp4(from src: URL, destRel: String) async -> Bool {
        let dest = SavePaths.docs.appendingPathComponent(destRel)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        for preset in [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality] {
            guard let session = AVAssetExportSession(asset: AVURLAsset(url: src), presetName: preset) else {
                HGTrail.note("tx exp no preset " + preset)
                continue
            }
            session.outputURL = dest
            session.outputFileType = .mp4
            session.shouldOptimizeForNetworkUse = true
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { c.resume() }
            }
            // 码表：Unknown0 Waiting1 Exporting2 Completed3 Failed4 Cancelled5——4/5 都算败（v142 冤案教训）
            if session.status == .completed {
                HGTrail.note("tx exp ok " + preset)
                return true
            }
            HGTrail.note("tx exp fail " + preset + " st=" + String(session.status.rawValue)
                         + " " + String((session.error?.localizedDescription ?? "").prefix(80)))
            try? FileManager.default.removeItem(at: dest)
        }
        return false
    }
}

// 元信息旁档（糖心_meta/<id>.json）：原站名/时长/付费/热度存根，将来追更/去重都靠它
func txWriteMeta(_ d: TxDetail) {
    let dir = SavePaths.docs.appendingPathComponent("糖心_meta", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let rec: [String: String] = [
        "id": d.id, "name": d.name ?? "", "duration": d.duration ?? "",
        "pay": d.pay_type ?? "", "money": d.money ?? "",
        "click": d.click ?? "", "love": d.love ?? "", "score": d.score ?? "",
        "author": d.user?.nickname ?? d.actors?.first?.nickname ?? "",
        "img": d.img ?? "",
        "at": ISO8601DateFormatter().string(from: Date()),
    ]
    if let jd = try? JSONSerialization.data(withJSONObject: rec) {
        try? jd.write(to: dir.appendingPathComponent(d.id + ".json"))
    }
}

// MARK: - 详情页（终端页，不再往外推）
struct TxDetailView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm: TxDetailVM
    init(itemID: String) { _vm = StateObject(wrappedValue: TxDetailVM(id: itemID)) }

    private var navName: String {
        let t = vm.detail?.name ?? "糖心影片"
        return t.count > 22 ? String(t.prefix(22)) + "…" : t
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TxThumb(url: vm.detail?.img, h: 220, fill: true)

                Text(vm.detail?.name ?? (vm.loading ? "载入中…" : "（没拿到详情）"))
                    .font(.title3.bold())

                HStack(spacing: 14) {
                    if let dur = vm.detail?.duration, !dur.isEmpty {
                        InfoBit(k: "时长", v: dur)
                    }
                    InfoBit(k: "体积估", v: txEstStr(txDurSec(vm.detail?.duration)))
                    if let c = vm.detail?.click, !c.isEmpty { InfoBit(k: "观看", v: c) }
                    if let l = vm.detail?.love, !l.isEmpty { InfoBit(k: "点赞", v: l) }
                }
                HStack(spacing: 14) {
                    if let w = vm.detail?.width, let h = vm.detail?.height, w != "0" {
                        InfoBit(k: "画面", v: w + "×" + h)
                    }
                    if let p = vm.detail?.pay_type, p == "vip" { InfoBit(k: "付费", v: "VIP 会员") }
                    else if let m = vm.detail?.money, !m.isEmpty { InfoBit(k: "付费", v: "¥" + m + " 单片") }
                    else { InfoBit(k: "付费", v: "免费") }
                    if let s = vm.detail?.score, !s.isEmpty, s != "0" { InfoBit(k: "评分", v: s) }
                }

                if let tags = vm.detail?.tags, !tags.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(tags.enumerated()), id: \.offset) { _, t in
                                Text(t.name ?? "")
                                    .font(.caption2).foregroundColor(HgAcc.c)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(HgAcc.c.opacity(0.12)).clipShape(Capsule())
                            }
                        }
                    }
                }
                if let acts = vm.detail?.actors, !acts.isEmpty {
                    Text("演员：" + acts.compactMap { $0.nickname }.joined(separator: " "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let desc = vm.detail?.description, !desc.isEmpty {
                    Text(desc).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                }
                if vm.quotaWarn {
                    Text("今日预览配额已尽（只给 30 秒试看），下载按钮暂时按下不表，明天再来。")
                        .font(.caption).foregroundStyle(.orange)
                }

                Button {
                    vm.run(app)
                } label: {
                    Text(vm.downloading ? "下载中…" : "下载到私密（面容锁后）")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).tint(HgAcc.c)
                .disabled(vm.downloading || !TxPrefs.on || vm.detail == nil || vm.quotaWarn)

                if vm.downloading {
                    ProgressView(value: max(0, min(1, vm.frac)))
                    HStack {
                        Text("\(Int(max(0, min(1, vm.frac)) * 100))%")
                        Spacer()
                        Text(vm.speed)
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if !vm.status.isEmpty {
                    Text(vm.status)
                        .font(.caption)
                        .foregroundStyle(vm.status.contains("✓") ? Color.green : Color.secondary)
                }
                Text("落点：私密 → 糖心（藏页第四格，进格验面容）。断过电/杀进程再点同片自动续传。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            .padding(14)
        }
        .navigationTitle(navName)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { vm.fetch() }
    }
}

private struct InfoBit: View {
    let k: String
    let v: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.caption).monospacedDigit()
        }
    }
}

// 板块卡进 ForEach 要 Identifiable：TxBlock 自带 String id，白捡
extension TxBlock: Identifiable {}
