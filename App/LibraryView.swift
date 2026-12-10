import SwiftUI
import AVFoundation

// 容量显示：GB 优先，小文件退 MB/KB
private func fmtGB(_ b: Int) -> String {
    let gb = Double(b) / 1_073_741_824.0
    if gb >= 0.05 { return String(format: "%.2f GB", gb) }
    let mb = Double(b) / 1_048_576.0
    if mb >= 1 { return String(format: "%.0f MB", mb) }
    return String(format: "%.0f KB", Double(b) / 1024.0)
}

// v1.10.94 方案A第二刀: 内层四段切换器(视频/图集/音频/收藏)废除, 本组件按 kind 参数化
// (0 视频 2 音频 3 收藏); 图集旧"图集_"系统搬去 画 段当"抖音图集"分区;
// 藏 tab 统一一排五段 影|音|藏|画|私, 一屏一段一张网格, 不再俄罗斯套娃
struct LibraryView: View {
    let kind: Int
    @EnvironmentObject var app: AppState
    @State private var search = ""
    @State private var sort = UserDefaults.standard.integer(forKey: "libSort")   // v178 排序持久: 0最新 1名称 2大小 3时长
    @State private var filterTags: Set<String> = []   // 多选筛选，任一命中
    @State private var shownLimit = 180   // 分批渲染，几万条也丝滑
    @State private var showNewTag = false
    @State private var newTagName = ""
    @State private var delTagCandidate: String?
    // v1.10.175 多选管理: 工具条开门, 点卡勾选, 底栏批量收藏/打标签/删除
    @State private var selMode = false
    @State private var sel: Set<String> = []
    @State private var batchTagShow = false
    @State private var batchTagName = ""
    @State private var batchDelShow = false
    @State private var durMap: [String: Int] = [:]   // v176 时长燃料: id->秒, 现读现铺
    private let cols = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]   // v1.10.214 dir-1: 三列改双列(戏单版式要更大封面)

    private func pool(_ kind: Int) -> [VideoItem] {
        var list: [VideoItem]
        switch kind {
        case 2:  list = app.videos.filter { $0.isAudio }
        case 3:  list = app.videos.filter { app.favHas($0.id) }
        default: list = app.videos.filter { !$0.isAudio }
        }
        if !filterTags.isEmpty {
            let tm = TagStore.tagsMap()   // v1.10.205: 一次取全表筛, 免得每视频跑一遍 dict()(O(N×V) 主线程冻结)
            list = list.filter { v in tm[Ledger.normID(v.id)]?.contains { filterTags.contains($0) } ?? false }
        }
        if !search.isEmpty { list = list.filter { $0.title.localizedCaseInsensitiveContains(search) } }
        switch sort {
        case 1: list.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case 2: list.sort { $0.size > $1.size }
        case 3:   // v176 时长排序: 没读到的以体积垫后, 账本边灌边精排
            list.sort { a, b in
                let da = durMap[a.id] ?? 0, db = durMap[b.id] ?? 0
                return da == db ? a.size > b.size : da > db
            }
        default: list.sort { $0.modDate > $1.modDate }
        }
        return list
    }

    // v176 时长燃料泵: DurCache 串行现读, 排序切档即点火, 每读到一条精排一次
    private func fillDurs() async {
        for v in pool(kind) where durMap[v.id] == nil {
            let s = await DurCache.shared.dur(v.url)
            if !Task.isCancelled, sort == 3 { durMap[v.id] = Self.durSec(s) }
        }
    }
    static func durSec(_ s: String) -> Int {
        let p = s.split(separator: ":").map { Int($0) ?? 0 }
        if p.count == 3 { return p[0] * 3600 + p[1] * 60 + p[2] }
        if p.count == 2 { return p[0] * 60 + p[1] }
        return 0
    }

    private var vidCount: Int { app.videos.filter { !$0.isAudio }.count }
    private var audCount: Int { app.videos.filter { $0.isAudio }.count }
    private var favCount: Int { app.videos.count { app.favHas($0.id) } }
    private var tagChips: [String] { TagStore.chips(ids: Set(app.videos.map { $0.id })) }

    // v1.10.164 标签改名工单状态
    @State private var renameTagFrom: String?
    @State private var renameTagTo = ""

    private var navTitle: String {
        switch kind {
        case 2: return "音频"
        case 3: return "收藏"
        default: return "视频库"
        }
    }

    // v1.10.214 dir-1: 统计卡描边盒化(等宽大字朱砂 + 发丝占比), 纸墨语汇
    private var statsCard: some View {
        let list = pool(kind)   // 统计跟随标签/搜索筛选
        let total = list.reduce(0) { $0 + $1.size }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()))?[.systemFreeSize] as? Int ?? 0
        let frac = (total + free) > 0 ? min(max(Double(total) / Double(total + free), 0.015), 1) : 0
        let filtered = !filterTags.isEmpty || !search.isEmpty
        return HStack(spacing: 8) {
            Text("\(list.count)")
                .font(HgFont.mono(22, weight: .heavy)).foregroundStyle(HgTok.cin)
                .minimumScaleFactor(0.6).lineLimit(1)
            Text(filtered ? "个 · \(fmtGB(total)) · 筛选中" : "个 · \(fmtGB(total))")
                .font(.system(size: 11)).foregroundStyle(HgTok.ink55)
                .fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 5) {
                Text("本机剩 \(fmtGB(free))").font(.system(size: 10)).foregroundStyle(HgTok.ink55)
                HgHair(frac: frac).frame(width: 110)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .decoBox()
        .padding(.horizontal, 14).padding(.top, 6).padding(.bottom, 2)
    }

    private var chipRow: some View {
        let cnts = TagStore.counts(ids: Set(app.videos.map { $0.id }))   // v1.10.180 每标签在挂数
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("全部", on: filterTags.isEmpty) { filterTags = [] }
                ForEach(tagChips, id: \.self) { t in
                    chip(t, count: cnts[t] ?? 0, on: filterTags.contains(t)) {
                        if filterTags.contains(t) { filterTags.remove(t) } else { filterTags.insert(t) }
                    }
                    .contextMenu {
                        if !TagStore.suggestions.contains(t) {
                            Button { renameTagFrom = t; renameTagTo = t } label: { Label("改名", systemImage: "pencil") }
                            Button(role: .destructive) {
                                delTagCandidate = t
                            } label: { Label("删除这个标签", systemImage: "tag") }
                        }
                    }
                }
                // v1.10.164 新建标签改虚线胶囊(一眼是个按钮不是一块标签)
                Button { showNewTag = true } label: {
                    Text("＋ 新建标签").font(.footnote)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .foregroundStyle(HgAcc.c)
                        .overlay(Capsule().strokeBorder(HgAcc.c.opacity(0.6),
                                                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }.buttonStyle(.plain)
                if !filterTags.isEmpty {   // v1.10.180 一键清空筛选
                    Button { filterTags = [] } label: {
                        Label("清空", systemImage: "xmark.circle.fill").font(.footnote)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(HgAcc.c.opacity(0.13)))
                    }
                    .buttonStyle(.plain)
                }
                if filterTags.count > 1 {
                    Text("（任一命中）").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal)
            .padding(.top, 2)
        }
    }

    private func chip(_ text: String, count: Int = -1, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(text).font(.footnote)
                if count >= 0 {   // v1.10.180 标签带在挂数
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                        .foregroundStyle(on ? Color.white.opacity(0.9) : Color.secondary)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(on ? HgTok.ink : HgTok.paper2)   // v1.10.214 dir-1: 选中 ink 底纸字+金内边, 未选纸2底墨描边
            .overlay(Capsule().strokeBorder(on ? HgTok.gold : HgTok.ink.opacity(0.35), lineWidth: 1))
            .foregroundStyle(on ? HgTok.paper : HgTok.ink)
            .clipShape(Capsule())
        }.buttonStyle(.plain)
    }

    // v175b alert 标题提成计算属性, 给 body 巨链减重
    private var batchTagTitle: String { "给选中的 \(sel.count) 个打标签" }
    private var batchDelTitle: String { "删除选中的 \(sel.count) 个？" }

    // v1.10.214 dir-1 多选底栏: ink 底 + gold 顶线 + 纸色字(设计稿语汇), 删除钮朱砂
    private var selBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(HgTok.gold).frame(height: 2)
            HStack(spacing: 18) {
                Text("已选 \(sel.count)").font(HgFont.song(13)).bold()
                    .foregroundStyle(HgTok.paper)
                Button {   // v178 全选: 当前筛选结果一锅端
                    for v in pool(kind) { sel.insert(v.id) }
                } label: { Text("全选").font(.system(size: 12, weight: .semibold)) }
                Button {
                    for id in sel where !app.favHas(id) { app.toggleFav(id) }
                } label: { Image(systemName: "star.fill") }
                Button { batchTagName = ""; batchTagShow = true } label: { Image(systemName: "tag.fill") }
                Button { batchDelShow = true } label: { Image(systemName: "trash") }
                    .foregroundStyle(HgTok.cin)
                Button { sel.removeAll() } label: { Image(systemName: "xmark.circle.fill") }
            }
            .font(.system(size: 15))
            .foregroundStyle(HgTok.paper)
            .buttonStyle(.plain)
            .padding(.horizontal, 20).padding(.vertical, 11)
        }
        .background(HgTok.ink)
        .padding(.bottom, 8)
    }

    var body: some View {
        Group {
            VStack(spacing: 0) {
                statsCard   // v1.10.180 统计卡上任

                if kind == 0 { chipRow }   // 标签是视频的事, 音/藏页不摆

                fileGrid(kind)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if selMode && !sel.isEmpty { selBar }   // v175 多选底栏
                    }
                    .task(id: sort) {
                        if sort == 3 { await fillDurs() }   // v176 时长燃料点火
                    }
            }
            .navigationTitle(navTitle)
            .searchable(text: $search, prompt: "搜索")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        withAnimation(.snappy) { selMode.toggle() }
                        if !selMode { sel.removeAll() }
                    } label: {
                        Image(systemName: selMode ? "checkmark.circle.fill" : "checkmark.circle")
                            .foregroundStyle(selMode ? HgAcc.c : Color.primary)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("最新") { sort = 0 }
                        Button("名称") { sort = 1 }
                        Button("大小") { sort = 2 }
                        Button("时长") { sort = 3 }   // v176
                    } label: { Image(systemName: "arrow.up.arrow.down") }
                }
            }
            .alert(batchTagTitle, isPresented: $batchTagShow) {
                TextField("标签名（12 字内）", text: $batchTagName)
                Button("取消", role: .cancel) { batchTagName = "" }
                Button("打上") {
                    let t = TagStore.createTag(batchTagName)
                    batchTagName = ""
                    if !t.isEmpty { TagStore.batchAdd(Array(sel), t) }
                }
            }
            .alert(batchDelTitle, isPresented: $batchDelShow) {
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    for v in app.videos.filter({ sel.contains($0.id) }) { app.deleteVideo(v) }
                    sel.removeAll()
                    selMode = false
                }
            }
            .refreshable { await app.refreshAsync() }
            .onAppear { shownLimit = 180 }
            .onChange(of: search) { _ in shownLimit = 180 }
            .onChange(of: filterTags) { _ in shownLimit = 180 }
            .onChange(of: sort) { nv in shownLimit = 180; UserDefaults.standard.set(nv, forKey: "libSort") }   // v178 记档
            .alert("新建标签", isPresented: $showNewTag) {
                TextField("标签名（12 字内）", text: $newTagName)
                Button("取消", role: .cancel) { newTagName = "" }
                Button("创建") {
                    let t = TagStore.createTag(newTagName)
                    newTagName = ""
                    if !t.isEmpty { filterTags.insert(t) }
                }
            } message: {
                Text("建好立刻出现在这一行；长按视频→标签里即可勾选")
            }
            .alert("删除标签",
                   isPresented: Binding(get: { delTagCandidate != nil },
                                        set: { if !$0 { delTagCandidate = nil } }),
                   presenting: delTagCandidate) { t in
                Button("取消", role: .cancel) {}
                Button("删除", role: .destructive) {
                    TagStore.removeTag(t)
                    filterTags.remove(t)
                    delTagCandidate = nil
                }
            } message: { t in
                Text("「\(t)」将从标签库和所有视频上一起移除")
            }
            // v1.10.164 标签改名: 登记簿+全部挂载点一次迁, 重名自动去重
            .alert("改名标签", isPresented: Binding(get: { renameTagFrom != nil },
                                                    set: { if !$0 { renameTagFrom = nil } })) {
                TextField("新标签名（12 字内）", text: $renameTagTo)
                Button("取消", role: .cancel) { renameTagTo = "" }
                Button("改名") {
                    if let f = renameTagFrom {
                        let to = TagStore.tagRename(from: f, to: renameTagTo)
                        if filterTags.contains(f) {
                            filterTags.remove(f)
                            if !to.isEmpty { filterTags.insert(to) }
                        }
                    }
                    renameTagFrom = nil
                    renameTagTo = ""
                }
            }
        }
    }

    // 一个网格页（kind: 0视频 2音频 3收藏）
    @ViewBuilder private func fileGrid(_ kind: Int) -> some View {
        let list = pool(kind)
        let page = Array(list.prefix(shownLimit))
        if list.isEmpty {
            emptyState(kind)
        } else {
            ScrollView {
                LazyVGrid(columns: cols, spacing: 12) {
                    ForEach(page) { v in
                        let picked = selMode && sel.contains(v.id)   // v175b 拆引信: 勾选态提前算, 巨链里的双三元是噎死主凶
                        Button {
                            if selMode {
                                if sel.contains(v.id) { sel.remove(v.id) } else { sel.insert(v.id) }
                            } else { app.playInPlace(v) }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                RowCover(v: v)
                                    // v1.10.214 dir-1: 在追 cin 小标(常态)/提取中 cin 小标/勾选 22px 角标(多选态, 纸勾+纸环)
                                    .overlay(alignment: .topLeading) {
                                        if !selMode, app.favHas(v.id) {
                                            Text("在追")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(HgTok.paper)
                                                .padding(.horizontal, 5).padding(.vertical, 2)
                                                .background(HgTok.cin)
                                                .padding(4)
                                        }
                                        if app.exportingID == v.id {
                                            Text("提取中")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(HgTok.paper)
                                                .padding(.horizontal, 5).padding(.vertical, 2)
                                                .background(HgTok.cin)
                                                .padding(4)
                                        }
                                    }
                                    .overlay(alignment: .topLeading) {   // 多选勾选角标(后画压顶)
                                        if picked {
                                            ZStack {
                                                Rectangle().fill(HgTok.cin)
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 12, weight: .bold))
                                                    .foregroundStyle(HgTok.paper)
                                            }
                                            .frame(width: 22, height: 22)
                                            .overlay(Rectangle().strokeBorder(HgTok.paper, lineWidth: 1.5))
                                            .padding(4)
                                        }
                                    }
                                    .overlay(alignment: .bottomTrailing) { CardSpec(v: v) }   // 大小·分辨率 ink85 底纸色等宽小标
                                    .overlay(alignment: .bottom) {   // 看一半发丝进度(轨 ink15 + cin 填, ≥90% gold)
                                        if let f = ProgressStore.frac(v.id), f > 0.02 {
                                            HgHair(frac: min(f, 1))
                                        }
                                    }
                                    .clipShape(Rectangle())   // 直角 + ink 描边(戏单语汇)
                                    .overlay(Rectangle().strokeBorder(picked ? HgTok.cin : HgTok.ink,
                                                                      lineWidth: picked ? 2 : 1.5))
                                TitleDuo(raw: v.title)   // v183 一行作者二行文案
                            }
                        }
                        .buttonStyle(PressButtonStyle())   // v182 按压走系统链
                        .contextMenu {
                            Button { app.toggleFav(v.id) } label: {
                                Label(app.favHas(v.id) ? "取消收藏" : "收藏",
                                      systemImage: app.favHas(v.id) ? "star.slash" : "star")
                            }
                            if !v.isAudio {
                                Button { app.extractAudio(v) } label: {
                                    Label("提取音频", systemImage: "music.note.list")
                                }
                                .disabled(app.exportingID != nil && app.exportingID != v.id)
                            }
                            ShareLink(item: v.url) { Label("分享文件", systemImage: "square.and.arrow.up") }
                            Button { app.beginRename(v) } label: { Label("改名", systemImage: "pencil") }
                            Button(role: .destructive) { app.deleteVideo(v) } label: { Label("删除", systemImage: "trash") }
                            Button { app.tagEditor = v } label: {
                                let ts = TagStore.tags(v.id)
                                Label(ts.isEmpty ? "标签（可多选/新建）"
                                                 : "标签 · 已挂 \(ts.count) 个",
                                      systemImage: "tag")
                            }
                        }
                    }
                }
                .padding()
                if list.count > page.count {
                    HStack(spacing: 8) {
                        Spacer()
                        ProgressView()
                        Text("再载 \(min(360, list.count - page.count)) 个…")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.vertical, 12)
                    .task {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        shownLimit += 360
                    }
                }
            }
            // v1.10.155 悬浮 TabBar 安全垫
            .contentMargins(.bottom, 90, for: .scrollContent)
        }
    }

    @ViewBuilder private func emptyState(_ kind: Int) -> some View {
        if kind == 3 {
            EmptyArt("star", "还没有收藏", "播放页点 ☆ 收藏，或长按视频选「收藏」")   // v174
        } else if kind == 2 {
            EmptyArt("music.note", "还没有音频", "视频库长按视频 → 提取音频，生成 m4a 存进 App")   // v174
        } else if !search.isEmpty || !filterTags.isEmpty {
            EmptyArt("magnifyingglass", "没有匹配", "换个关键词/少选一个标签")   // v174
        } else {
            EmptyArt("square.grid.3x3.fill", "还没有视频", "去「拾」粘贴链接下载视频")   // v174
        }
    }

    private var albumsPage: some View {
        // v1.10.94 旧"图集_"系统已迁至 画 段(GalleryHomeView·抖音图集) — 此段留档勿用
        EmptyView()
    }
    #if false
    private var albumsPageOld: some View {
        ScrollView {
            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(app.albums) { a in
                    Button { app.openAlbum = a } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Color.clear
                                .frame(maxWidth: .infinity)
                                .aspectRatio(0.667, contentMode: .fit)
                                .background(Color.gray.opacity(0.15))
                                .overlay {
                                    AlbumThumb(url: a.cover)
                                        .clipped()
                                }
                                .overlay(alignment: .bottomTrailing) {
                                    Text("\(a.count)图")
                                        .font(.caption2).foregroundStyle(.white)
                                        .padding(4).background(.black.opacity(0.5), in: Capsule())
                                        .padding(4)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(a.title).font(.caption).lineLimit(1)
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) {
                            try? FileManager.default.removeItem(at: a.url)
                            app.refresh()
                        } label: { Label("删除整本", systemImage: "trash") }
                    }
                }
            }
            .padding()
        }
        .overlay {
            if app.albums.isEmpty {
                EmptyArt("photo.stack", "还没有图集", "解析抖音「图文作品」→ 存入 App")   // v174
            }
        }
    }
    #endif
}

struct CoverTile: View {
    let v: VideoItem
    @State private var img: UIImage?

    var body: some View {
        // 固定 2:3 底座(v1.9.50 同款铁律): 横版视频封面不再撑爆行/错峰, 一律居中裁切
        Color.clear
            .frame(maxWidth: .infinity)
            .aspectRatio(0.667, contentMode: .fit)
            .overlay {
                ZStack {
                    Color(white: 0.12)
                    if v.isAudio {
                        LinearGradient(colors: [Color(white: 0.22), Color(white: 0.10)],
                                       startPoint: .top, endPoint: .bottom)
                        Image(systemName: "music.note")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                    } else if let i = img {
                        Image(uiImage: i).resizable().scaledToFill()
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                // v1.10.96 横版卡吃邻案: scaledToFill 的 view frame=按图比例放大(横图撑到2.6倍卡宽),
                // .clipped() 只剪像素不剪点击区 → 透明溢出盖邻卡截胡(点"大哼"播出"画卷" 只能点边缘).
                // 真解=.frame 把 view 尺寸钉回底座 bounds, 点击区立正
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            .contentShape(Rectangle())   // 整卡热区=底座 保险栓
            .task(id: v.url) {
                if v.isAudio { return }
                img = await ThumbCache.shared.image(v.url)
            }
    }
}

private struct RowCover: View {
    let v: VideoItem
    var body: some View { CoverTile(v: v) }
}

struct AlbumThumb: View {
    let url: URL?
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            if let i = img {
                Image(uiImage: i).resizable().scaledToFill()
            } else {
                Image(systemName: "photo.on.rectangle.angled").font(.title2).foregroundStyle(.secondary)
            }
        }
        // v1.10.96 同族补丁: 图集封面也有横图 点击区钉回框内
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: url) {
            if let u = url, img == nil {
                img = await Task.detached(priority: .utility) {
                    UIImage(contentsOfFile: u.path)
                }.value
            }
        }
    }
}

struct Thumb: View {
    let url: URL
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            Color(white: 0.12)
            if let i = img {
                Image(uiImage: i).resizable().scaledToFill()
            } else {
                ProgressView().tint(.white)
            }
        }
        // v1.10.96 同 CoverTile: frame 钉死防横图点击区溢出 (剧墙册卡/搜索格全用此件)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .task(id: url) { img = await ThumbCache.shared.image(url) }
    }
}

// ===================== 分辨率角标（库卡片大小旁, 用户点单） =====================
// 每卡读一次视频轨 naturalSize(轻, 只解析 moov), 会话级缓存;
// 6% 容差归一到标准档位(1088 之类编码宏块垫边 -> 1080P)
@MainActor
final class ResCache {
    static let shared = ResCache()
    static var probe = 0
    private var memo: [URL: String] = [:]
    private var inflight: [URL: Task<String, Never>] = [:]
    private let standard = [240, 270, 360, 480, 540, 576, 720, 1080, 1440, 2160, 2880]
    func tag(_ url: URL) async -> String {
        if let s = memo[url] { return s }
        if let t = inflight[url] { return await t.value }
        let std = standard
        let t = Task.detached(priority: .utility) { () -> String in
            let asset = AVURLAsset(url: url)
            let vt = (try? await asset.loadTracks(withMediaType: .video)) ?? []
            let tr = vt.first
            guard let tr2 = tr, let sz = try? await tr2.load(.naturalSize) else {
                return "#" + String(vt.count) + "/" + (FileManager.default.fileExists(atPath: url.path) ? "f" : "x")
            }
            let p = Int(round(min(fabs(sz.width), fabs(sz.height))))
            guard p >= 144 else { return "#" + String(Int(sz.width)) + "x" + String(Int(sz.height)) }
            if let c = std.min(by: { abs($0 - p) < abs($1 - p) }), abs(c - p) <= max(2, Int(Double(c) * 0.06)) {
                return "\(c)P"
            }
            return "\(p)P"
        }
        inflight[url] = t
        let r = await t.value
        if Self.probe < 40 { Self.probe += 1; HGTrail.note("res " + r + " | " + url.lastPathComponent) }
        if memo.count > 400 { for k in memo.keys.prefix(200) { memo[k] = nil } }   // v172 内功: 账本封顶
        memo[url] = r
        inflight[url] = nil
        return r
    }
}


// v1.10.183 影页双行题: 上=作者名(12号加粗), 下=文案(10号灰), 话题/提及/表情token已碎;
// 等高铁律: 无论几行占位恒定, 墙面不错峰
struct TitleDuo: View {
    let raw: String
    var body: some View {
        let p = Naming.duo(raw)
        VStack(alignment: .leading, spacing: 2) {
            Text(p.0).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(HgTok.ink).lineLimit(1)   // v1.10.214 dir-1 纸墨语汇
            Text(p.1.isEmpty ? " " : p.1).font(.system(size: 10))
                .foregroundStyle(HgTok.ink55).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 30, alignment: .top)
    }
}

// v1.10.214: ResBadge/DurBadge 退役(卡面角标合并为 CardSpec 单小标), 结构零引用清除

// v1.10.214 dir-1 卡面小标: 大小永远在+分辨率读到即追加(单视图单 task), ink85 底纸色等宽右下角
struct CardSpec: View {
    let v: VideoItem
    @State private var res = ""
    var body: some View {
        Text(Naming.fmtSize(v.size) + (res.isEmpty ? "" : " · " + res))
            .font(HgFont.mono(9, weight: .semibold))
            .foregroundStyle(HgTok.paper)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(HgTok.ink.opacity(0.85))
            .padding(4)
            .task(id: v.url) {
                if res.isEmpty { res = await ResCache.shared.tag(v.url) }
                else if v.isAudio { res = "" }
            }
    }
}

// v1.10.171 时长角标: ResCache 同款骨架(memo+inflight, 后台只解析 moov 时长)
@MainActor
final class DurCache {
    static let shared = DurCache()
    private var memo: [URL: String] = [:]
    private var inflight: [URL: Task<String, Never>] = [:]
    func dur(_ url: URL) async -> String {
        if let s = memo[url] { return s }
        if let t = inflight[url] { return await t.value }
        let t = Task.detached(priority: .utility) { () -> String in
            let asset = AVURLAsset(url: url)
            guard let d = try? await asset.load(.duration) else { return "" }
            let sec = CMTimeGetSeconds(d)
            guard sec.isFinite, sec > 0.5 else { return "" }
            let s = Int(sec.rounded())
            if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
            return String(format: "%d:%02d", s / 60, s % 60)
        }
        inflight[url] = t
        let r = await t.value
        if memo.count > 400 { for k in memo.keys.prefix(200) { memo[k] = nil } }   // v172 内功: 账本封顶
        memo[url] = r
        inflight[url] = nil
        return r
    }
}
// v1.10.214: DurBadge 退役(时长角标下卡, 排序仍走 DurCache)

// 大小·分辨率合一行: 大小永远在, 分辨率读到即追加(单视图单 task, 无嵌套可疑结构)
struct SizeLine: View {
    let v: VideoItem
    @State private var res = ""
    var body: some View {
        Text(Naming.fmtSize(v.size) + (res.isEmpty ? "" : " · " + res))
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .task(id: v.url) {
                if res.isEmpty { res = await ResCache.shared.tag(v.url) }
                else if v.isAudio { res = "" }
            }
    }
}
