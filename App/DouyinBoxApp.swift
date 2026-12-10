import SwiftUI
import AVFoundation
import UIKit
import UserNotifications

// 方向策略（iOS16 SwiftUI 通道）：主窗按 tab 动态放开；播放器 cover 自带 .all
enum Orient {
    private static var scene: UIWindowScene? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }
    // 离开播放 tab 时强制归位竖屏
    static func forcePortrait() {
        scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        UIDevice.current.setValue(UIDeviceOrientation.portrait.rawValue, forKey: "orientation")
    }
    static var isLandscape: Bool {
        scene?.interfaceOrientation.isLandscape ?? false
    }
    // 手动横竖切换（旋转锁定开着也生效）
    static func toggle() {
        if isLandscape { forcePortrait() }
        else {
            scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            UIDevice.current.setValue(UIDeviceOrientation.landscapeLeft.rawValue, forKey: "orientation")
        }
    }
}

enum Tab: Hashable { case pick, feed, play, theater }   // v1.10.104 终局IA: 拾|坊|映|场; 映复活放映厅, 藏收进场书架

@MainActor
final class AppState: ObservableObject {
    @Published var videos: [VideoItem] = []
    @Published var albums: [AlbumItem] = []
    @Published var openAlbum: AlbumItem?
    @Published var dramaSeries: [Series] = []
    @Published var privateSeries: [Series] = []
    @Published var privateUnlocked = false
    @Published var galleryUnlocked = false   // v1.10.188 画廊面容锁(与私密同闸, 离开即锁)
    @Published var favorites: Set<String> = []
    @Published var current: VideoItem?
    // v1.10.104 全播放器默认"适配"(不裁切不拉伸 留边), 用户手动切拉伸后记住选择
    @Published var aspectFill: Bool { didSet { UserDefaults.standard.set(aspectFill, forKey: "boxAspectFill") } }
    init() {
        videos = []
        aspectFill = UserDefaults.standard.object(forKey: "boxAspectFill") as? Bool ?? false
    }
    @Published var order: [String] = []
    @Published var idx = -1
    @Published var selection: Tab = .pick
    @Published var feedFull: FeedPageItem?
    @Published var feedFullIdx = 0
    @Published var hgWant: HgWant?      // 剧场页→拾页发车单
    // 坊页互斥音响登记簿: 每页注册自己的闭嘴函数, 谁开播谁点名其他人全部闭嘴
    var reelPausers: [String: () -> Void] = [:]
    func muteReels(except id: String) {
        for (k, f) in reelPausers where k != id { f() }
    }
    @Published var coverVideo: VideoItem?
    @Published var revealUI = false
    @Published var autoAdvance = true
    @Published var renameTarget: VideoItem?
    @Published var renameText = ""
    @Published var exportingID: String?      // 正在提取音频的文件 id
    @Published var extractNote: String?      // 提取结果提示
    @Published var subs: [SubData] = []
    @Published var subsChecking = false
    @Published var tagEditor: VideoItem?
    @Published var islandPending: String?
    @Published var autoReturn = (UserDefaults.standard.object(forKey: "autoReturnV1") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(autoReturn, forKey: "autoReturnV1") }
    }
    @Published var islandOn = (UserDefaults.standard.object(forKey: "islandOn") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(islandOn, forKey: "islandOn")
            if islandOn { BoxIsland.ensureStandby() } else { BoxIsland.endAll() }
        }
    }

    static let shared = AppState()
    let keepAlive = BGKeepAlive()

    var immersive: Bool { (selection == .feed || selection == .play) && !revealUI }

    // 灵动岛“开始下载”按钮 → 回 App 自动解析+下最优档
    func islandDownload(_ link: String) {
        guard !link.isEmpty else { return }
        selection = .pick
        BoxIsland.update { $0.note = "已回App，即将自动下载" }
        islandPending = link
    }

    private let favKey = "favorites"

    func refresh() { videos = Library.scanRootByDate(); albums = Library.scanAlbums() }
    func refreshDramaSeries() { dramaSeries = Library.series(in: Library.sub("红果短剧")) }
    func refreshPrivateSeries() { privateSeries = Library.series(in: Library.sub("私密")) }

    // 大库性能：扫描全部挪后台线程，扫完再一次性上屏（打开界面不再卡）
    func refreshSoon() {
        Task { @MainActor in
            let v = await Task.detached(priority: .userInitiated) { Library.scanRootByDate() }.value
            let a = await Task.detached(priority: .userInitiated) { Library.scanAlbums() }.value
            videos = v
            albums = a
        }
    }
    func refreshSeriesSoon() {
        Task { @MainActor in
            let d = await Task.detached(priority: .userInitiated) { Library.series(in: Library.sub("红果短剧")) }.value
            let p = await Task.detached(priority: .userInitiated) { Library.series(in: Library.sub("私密")) }.value
            dramaSeries = d
            privateSeries = p
        }
    }
    func refreshAsync() async {
        let v = await Task.detached(priority: .userInitiated) { Library.scanRootByDate() }.value
        let a = await Task.detached(priority: .userInitiated) { Library.scanAlbums() }.value
        videos = v
        albums = a
    }
    func refreshSeriesAsync() async {
        let d = await Task.detached(priority: .userInitiated) { Library.series(in: Library.sub("红果短剧")) }.value
        let p = await Task.detached(priority: .userInitiated) { Library.series(in: Library.sub("私密")) }.value
        dramaSeries = d
        privateSeries = p
    }

    // MARK: 订阅追更
    var subsBadge: Int { subs.reduce(0) { $0 + $1.newCount } }
    func loadSubs() { subs = SubscriptionStore.all() }

    func checkOne(_ s: SubData) async {
        guard let mx = try? await MixAPI.fetch(mixID: s.mixID) else { return }
        var c = s
        c.newCount = SubscriptionStore.pendings(mx).count
        c.lastTotal = mx.eps.count
        c.lastCheck = Date().timeIntervalSince1970
        SubscriptionStore.update(c)
        subs = SubscriptionStore.all()
    }

    func checkSubs() async {
        guard !subsChecking else { return }
        subsChecking = true
        defer { subsChecking = false }
        var list = SubscriptionStore.all()
        for i in 0 ..< list.count {
            if let mx = try? await MixAPI.fetch(mixID: list[i].mixID) {
                list[i].newCount = SubscriptionStore.pendings(mx).count
                list[i].lastTotal = mx.eps.count
                list[i].lastCheck = Date().timeIntervalSince1970
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }
        SubscriptionStore.save(list)
        subs = list
    }

    // v1.10.186 收藏判定的统一门口: 调用方全丢绝对路径, 这里去门牌再查(账本存相对路径)
    func favHas(_ id: String) -> Bool { favorites.contains(Ledger.normID(id)) }
    func loadFav() {
        // v1.10.186 收藏钥匙去门牌(UUID 全路径归一), 老账原样回魂
        let raw = Ledger.decoded("favorites", [String].self) ?? []
        let n = Set(raw.map(Ledger.normID))
        favorites = n
        if n != Set(raw) { saveFav() }
    }
    private func saveFav() { Ledger.putMap("favorites", Array(favorites)) }

    func toggleFav(_ id: String) {
        let nid = Ledger.normID(id)   // v186 去门牌
        if favorites.contains(nid) { favorites.remove(nid) } else { favorites.insert(nid) }
        saveFav()
    }

    func startShuffle() {
        order = videos.map { $0.id }.shuffled()
        idx = -1
        advance()
    }

    func advance() {
        guard !order.isEmpty else { return }
        if idx + 1 < order.count {
            idx += 1
            current = videos.first { $0.id == order[idx] }
        } else {
            startShuffle()
        }
    }

    func back() {
        guard idx - 1 >= 0 else { return }
        idx -= 1
        current = videos.first { $0.id == order[idx] }
    }

    func playInPlace(_ v: VideoItem) { coverVideo = v }

    func deleteVideo(_ v: VideoItem) {
        try? FileManager.default.removeItem(at: v.url)
        ProgressStore.clear(v.id)
        if favorites.contains(Ledger.normID(v.id)) { favorites.remove(Ledger.normID(v.id)); saveFav() }   // v186 去门牌
        if current?.id == v.id { current = nil }
        videos.removeAll { $0.id == v.id }
        if let di = order.firstIndex(of: v.id) {   // v1.10.205: 随机序列同步摘除并回拨 idx, 否则 advance() 命中 nil 映 tab 中途变空页
            order.remove(at: di)
            if di <= idx { idx = max(0, idx - 1) }
        }
        albums.removeAll { $0.id == v.url.deletingLastPathComponent().path }
        refreshSeriesSoon()
    }

    func beginRename(_ v: VideoItem) { renameTarget = v; renameText = v.title }

    // 提取音频：原视频旁生成 "标题 音频.m4a"（纯音轨复制/转码，不改动源文件）
    func extractAudio(_ v: VideoItem) {
        guard exportingID == nil, !v.isAudio else { return }
        exportingID = v.id
        Task { @MainActor in
            defer { exportingID = nil; refresh(); refreshDramaSeries(); refreshPrivateSeries() }
            let safe = Naming.sanitize(v.title)
            guard !safe.isEmpty else { return }
            let dest = Library.sub("抖音音频").appendingPathComponent(safe + " 音频.m4a")   // v189 提取音频归堆
            try? FileManager.default.removeItem(at: dest)
            let asset = AVURLAsset(url: v.url)
            guard !asset.tracks(withMediaType: .audio).isEmpty else {
                extractNote = "该视频没有音轨"; return
            }
            guard let session = AVAssetExportSession(asset: asset,
                                                     presetName: AVAssetExportPresetAppleM4A) else { return }
            session.outputURL = dest
            session.outputFileType = .m4a
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { c.resume() }
            }
            if session.status == .completed {
                extractNote = "音频已生成（存视频同目录，App 内不列表展示，可在系统「文件」里查看）"
            } else {
                try? FileManager.default.removeItem(at: dest)
                extractNote = "提取失败：\(session.error?.localizedDescription ?? "未知错误")"
            }
        }
    }

    func commitRename() {
        guard let v = renameTarget else { return }
        renameTarget = nil
        let base = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return }
        let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|\n\r\t")
        let safe = base.components(separatedBy: illegal).joined(separator: " ")
        guard !safe.isEmpty else { return }
        let dest = v.url.deletingLastPathComponent()
            .appendingPathComponent(safe)
            .appendingPathExtension(v.url.pathExtension)
        guard dest.path != v.url.path, !FileManager.default.fileExists(atPath: dest.path) else { return }
        do { try FileManager.default.moveItem(at: v.url, to: dest) } catch { return }
        TagStore.move(old: v.url.path, new: dest.path)
        refresh(); refreshDramaSeries(); refreshPrivateSeries()
    }
}

@main
struct DouyinBoxApp: App {
    @StateObject private var app = AppState.shared
    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .onAppear {
                    HGCrash.install()
                    Ledger.trailLog = { HGTrail.note($0) }   // v186c 诊断挂线(账本异动进红果遗嘱)
                    // v1.10.189 开机大扫除(后台扫, 完事回主线程复活归一+补刷新)
                    Task.detached(priority: .userInitiated) {
                        Ledger.migrateLayout()
                        DispatchQueue.main.async {
                            Ledger.reviveAll()   // v1.10.186 开机复活旧账(UUID钥匙归一)+体检上报
                            app.refreshSoon(); app.refreshSeriesSoon()
                        }
                    }
                    // v1.10.184 退后台/锁屏前把盒账本落盘(2s 防抖班车之外再加一道保险)
                    NotificationCenter.default.addObserver(
                        forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
                        Ledger.flushNow()
                    }
                    app.loadFav()
                    app.refreshSoon(); app.refreshSeriesSoon()
                    app.loadSubs()
                    if !app.subs.isEmpty { Task { await app.checkSubs() } }
                    if app.islandOn { BoxIsland.ensureStandby() }
                    if UserDefaults.standard.object(forKey: "doneNotify") as? Bool ?? true {
                        UNUserNotificationCenter.current()
                            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.scenePhase) private var scenePhase

    private var tabOrientMask: UIInterfaceOrientationMask {
        .portrait   // v1.10.95 映退tab后无人常驻横屏; InlinePlayer 横屏钮走 Orient 自请求
    }

    var body: some View {
        TabView(selection: $app.selection) {
            ParseView()
                .tabItem { Label("拾", systemImage: "tray.and.arrow.down") }.tag(Tab.pick)
            TheaterFeedView()
                .tabItem { Label("坊", systemImage: "rectangle.stack") }.tag(Tab.feed)
            PlayerView()
                .tabItem { Label("映", systemImage: "play.rectangle") }.tag(Tab.play)
            TheaterHomeView()
                .tabItem { Label("场", systemImage: "ticket") }.tag(Tab.theater)
                .badge(app.subsBadge)
        }
        .tint(HgTok.cin)            // v1.10.210 dir-1: 选中态朱砂(原生 tab 栏过渡; ink 底自定义栏在第二步)
        .background(HgTok.paper)    // 宣纸底(透明屏透出; 各屏系统底 ③ 起逐屏换 paper)
        .safeAreaInset(edge: .bottom) {
            // v1.10.211 dir-1 第二步: 自定义 ink 底 tab 栏(原生栏四根页全隐藏); 沉浸态让位
            if !app.immersive { HgTabBar() }
        }
        .fullScreenCover(item: $app.coverVideo) { v in
            // v1.10.107 剧里点进去也有弹幕: 视频文件所在文件夹即剧目录, 顺手加载弹幕.json
            InlinePlayer(video: v, dmDir: v.url.deletingLastPathComponent()).environmentObject(app)
        }
        .fullScreenCover(item: $app.feedFull) { pg in
            InlinePlayer(video: pg.eps[min(app.feedFullIdx, pg.eps.count - 1)],
                         eps: pg.eps, startIdx: min(app.feedFullIdx, pg.eps.count - 1),
                         dmDir: pg.series.url)
                .environmentObject(app)
        }
        .fullScreenCover(item: $app.openAlbum) { a in
            AlbumViewer(album: a).environmentObject(app)
        }
        .onOpenURL { _ in
            // 岛/深链唤起：立刻用剪贴板链接触发一键流
            // 坊当默认落地页后, ParseView 可能还没实例化——先把用户踢回拾页
            // (拾页 onAppear 的 autoFillAndParse 会兜住剪贴板)
            app.selection = .pick
            if let t = BoxIsland.clipText(), let u = DouyinAPI.extractURL(t) {
                app.islandPending = u
            }
        }
        .onChange(of: app.selection) { sel in
            if sel != .theater { app.privateUnlocked = false }   // v1.10.104 藏在场栈 modal/push 内, 离场页才锁
        }
        .onChange(of: scenePhase) { p in
            if p == .active { BoxIsland.checkStale() }        // 前台补刀：卡"下载中"立刷终态
            else {
                BoxIsland.ensureStandby()
                // v1.10.188 离开即锁: 退后台私密与画廊双双落锁(面容面板自身挤后台时不误伤)
                if !FaceAuth.authing { app.privateUnlocked = false; app.galleryUnlocked = false }
            }
        }
        .alert("重命名",
               isPresented: Binding(get: { app.renameTarget != nil },
                                   set: { if !$0 { app.renameTarget = nil } }),
               presenting: app.renameTarget) { v in
            TextField("新名称", text: Binding(get: { app.renameText }, set: { app.renameText = $0 }))
            Button("取消", role: .cancel) {}
            Button("确定") { app.commitRename() }
        } message: { v in
            Text("当前：\(v.title)")
        }
        .alert("提示",
               isPresented: Binding(get: { app.extractNote != nil },
                                    set: { if !$0 { app.extractNote = nil } })) {
            Button("好") { app.extractNote = nil }
        } message: {
            Text(app.extractNote ?? "")
        }
        .sheet(item: $app.tagEditor) { v in
            TagEditor(video: v)
        }
    }
}
