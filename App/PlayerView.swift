import SwiftUI
import AVFoundation
import UIKit
import MediaPlayer   // v178 锁屏/控制中心媒体卡

// 每个视频（按路径）记住播放进度，下次续播
// v1.10.184 迁账大案: 进度/分率/最近观看全部住进 Ledger 文件账
// (LCSign 重签覆盖安装蒸发 UserDefaults, 视频文件活着 —— 账本改跟视频同领地, 版本更新不再丢)
enum ProgressStore {
    private static var prog: [String: Double] { Ledger.decoded("prog", [String: Double].self) ?? [:] }
    private static var progF: [String: Double] { Ledger.decoded("progF", [String: Double].self) ?? [:] }
    private static var watch: [String: Double] { Ledger.decoded("watch", [String: Double].self) ?? [:] }

    // v1.10.186 钥匙去门牌: 账本全存 Documents 相对路径, 重装换 UUID 门牌不再丢账
    static func get(_ id: String) -> Double { prog[Ledger.normID(id)] ?? 0 }
    static func set(_ id: String, _ t: Double) {
        var m = prog; m[Ledger.normID(id)] = t
        Ledger.putMap("prog", m)
        markWatch(id)   // v1.10.170 每次存进度顺手记一笔"最后看过"时刻(拾页接着看排序用)
    }
    static func clear(_ id: String) {
        var m = prog; m.removeValue(forKey: Ledger.normID(id))
        Ledger.putMap("prog", m)
        var f = progF; f.removeValue(forKey: Ledger.normID(id))
        Ledger.putMap("progF", f)   // v178 分率同穴同清
    }

    // v1.10.178 看一半分率: 单独存百分比(封顶1, 播完记1), 影卡封面进度线用
    static func setFrac(_ id: String, _ f: Double) {
        var m = progF; m[Ledger.normID(id)] = min(max(f, 0.01), 1)
        Ledger.putMap("progF", m)
    }
    static func frac(_ id: String) -> Double? { progF[Ledger.normID(id)] }
    // v1.10.83 分得清"没播过"与"播完清零"(get 两头都是 0)
    static func has(_ id: String) -> Bool { prog[Ledger.normID(id)] != nil }

    // v1.10.170 最近观看账本: [视频id: epoch秒], 滚动封顶 400 条
    private static func markWatch(_ id: String) {
        var m = watch
        m[Ledger.normID(id)] = Date().timeIntervalSince1970
        if m.count > 400 {
            m = Dictionary(uniqueKeysWithValues: Array(m.sorted { $0.value > $1.value }.prefix(400)))
        }
        Ledger.putMap("watch", m)
    }
    static func watchDates() -> [String: Double] { watch }
}

@MainActor
final class AVPlayerRegistry {
    static let shared = AVPlayerRegistry()
    // 弱引用池: 播放器销毁自动出列, 孤儿 AVPlayer(view 没了但声音还在跑)也会被点名掐掉
    private let table = NSHashTable<AnyObject>.weakObjects()
    func register(_ c: AnyObject) { table.add(c) }
    func quiet(except c: AnyObject) {
        for p in table.allObjects where p !== c {
            guard let other = p as? PlayerController, other.playing else { continue }
            other.player.pause()
            other.playing = false
        }
    }
}

// v1.10.178 锁屏/控制中心媒体卡: 自绘播放墙不会自动上报媒体信息,
// 手动扛 MPNowPlayingInfoCenter + 遥控命令(播停/拖动/快进退/变速) + 来电中断续播
@MainActor
final class NowPlayingHub {
    static let shared = NowPlayingHub()
    weak var owner: PlayerController?
    private var wired = false
    private var resumeAfterCall = false
    private var artMemo: [URL: MPMediaItemArtwork] = [:]
    private var lastPush = Date()

    func adopt(_ c: PlayerController) {
        owner = c
        ensureWired()
        try? AVAudioSession.sharedInstance().setCategory(.playback)   // 播片即接管音频焦点(锁屏卡前提)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: c.nowTitle ?? c.curURL?.deletingPathExtension().lastPathComponent ?? "百宝箱",
            MPMediaItemPropertyMediaType: MPMediaType.movie.rawValue,
            MPMediaItemPropertyPlaybackDuration: max(c.duration, 0),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: c.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: Double(c.playing ? c.rate : 0),
        ]
        if let sub = c.nowSub { info[MPMediaItemPropertyAlbumTitle] = sub }
        if let u = c.curURL, let a = artMemo[u] { info[MPMediaItemPropertyArtwork] = a }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if let u = c.curURL, artMemo[u] == nil { fetchArt(c, u) }
    }
    func setTitle(_ c: PlayerController) {
        guard owner === c else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = c.nowTitle ?? c.curURL?.deletingPathExtension().lastPathComponent ?? "百宝箱"
        if let sub = c.nowSub { info[MPMediaItemPropertyAlbumTitle] = sub }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    func push(_ c: PlayerController) {
        guard owner === c else { return }
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyPlaybackDuration] = max(c.duration, 0)
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = c.currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = Double(c.playing ? c.rate : 0)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    func pushThrottled(_ c: PlayerController) {   // 心跳观察器顺车上货, 1 秒一档
        if Date().timeIntervalSince(lastPush) >= 1 { lastPush = Date(); push(c) }
    }
    func release(_ c: PlayerController) {
        guard owner === c else { return }
        owner = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)   // 交还 politely(下载保活音不再打扰人)
    }
    private func fetchArt(_ c: PlayerController, _ url: URL) {   // 封面=视频首帧, 后台抽帧缓存
        Task.detached(priority: .utility) {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 600, height: 600)
            guard let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) else { return }
            let img = UIImage(cgImage: cg)
            let art = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            Task { @MainActor in
                let h = NowPlayingHub.shared
                if h.artMemo[url] == nil { h.artMemo[url] = art }
                guard h.owner === c, var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
                info[MPMediaItemPropertyArtwork] = art
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
    }
    private func ensureWired() {
        if wired { return }
        wired = true
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.addTarget { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner else { return .commandFailed }
            o.player.play(); o.playing = true
            return .success
        }
        cc.pauseCommand.addTarget { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner else { return .commandFailed }
            o.player.pause(); o.playing = false
            return .success
        }
        cc.togglePlayPauseCommand.addTarget { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner else { return .commandFailed }
            o.togglePlay()
            return .success
        }
        cc.changePlaybackPositionCommand.addTarget { [weak self] (e: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner, let ev = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            o.seek(ev.positionTime)
            return .success
        }
        cc.skipForwardCommand.preferredIntervals = [30]
        cc.skipForwardCommand.addTarget { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner else { return .commandFailed }
            o.seek(min(o.currentTime + 30, max(o.duration - 1, 0)))
            return .success
        }
        cc.skipBackwardCommand.preferredIntervals = [15]
        cc.skipBackwardCommand.addTarget { [weak self] (_: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner else { return .commandFailed }
            o.seek(max(o.currentTime - 15, 0))
            return .success
        }
        cc.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]
        cc.changePlaybackRateCommand.addTarget { [weak self] (e: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus in
            guard let o = self?.owner, let ev = e as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            o.setRate(Float(ev.playbackRate))
            return .success
        }
        // 来电/Siri 打断: 先停, 系统放行才续, 没人打扰时绝不偷开
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification,
                                               object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] n in
            guard let s = self, let raw = n.userInfo else { return }
            if let t = (raw[AVAudioSessionInterruptionTypeKey] as? NSNumber).flatMap({ AVAudioSession.InterruptionType(rawValue: $0.uintValue) }) {
                switch t {
                case .began:
                    if let o = s.owner, o.playing { s.resumeAfterCall = true; o.player.pause(); o.playing = false }
                case .ended:
                    let opts = (raw[AVAudioSessionInterruptionOptionKey] as? NSNumber).flatMap { AVAudioSession.InterruptionOptions(rawValue: $0.uintValue) } ?? []
                    if s.resumeAfterCall, opts.contains(.shouldResume) {
                        s.resumeAfterCall = false
                        if let o = s.owner { o.player.play(); o.playing = true }
                    }
                @unknown default: break
                }
            }
        }
    }
}

@MainActor
final class PlayerController: ObservableObject {
    let player = AVPlayer()
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var rate: Float = 1
    @Published var playing = true
    // v1.10.178 锁屏卡料仓: 标题缺省用文件名(剧集文件名自带 第N集·标题 语义)
    private(set) var curURL: URL?
    var nowTitle: String? { didSet { NowPlayingHub.shared.setTitle(self) } }
    var nowSub: String? { didSet { NowPlayingHub.shared.setTitle(self) } }

    init() { AVPlayerRegistry.shared.register(self) }

    func togglePlay() {
        if player.timeControlStatus == .paused {
            AVPlayerRegistry.shared.quiet(except: self)
            player.playImmediately(atRate: max(rate, 0.5))
            playing = true
        } else {
            player.pause()
            playing = false
        }
        NowPlayingHub.shared.push(self)   // v178 播停换挡同步锁屏卡
    }

    private var endObs: NSObjectProtocol?
    private var timeObs: Any?
    private var statusObs: NSKeyValueObservation?
    private var currentID: String?

    func load(_ url: URL, id: String? = nil) {
        removeTime()   // v172 内功: 换集重入时旧心跳观察器被覆盖了没摘走, 越换攒越多
        saveProgress()
        currentID = id
        curURL = url   // v178 锁屏卡取料
        currentTime = 0; duration = 0
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)
        if let id {
            let t = ProgressStore.get(id)
            if t > 2 {
                statusObs = item.observe(\.status, options: [.new]) { it, _ in
                    if it.status == .readyToPlay {
                        it.seek(to: CMTime(seconds: t, preferredTimescale: 600))
                    }
                }
            }
        }
        AVPlayerRegistry.shared.quiet(except: self)
        player.playImmediately(atRate: rate)
        playing = true
        NowPlayingHub.shared.adopt(self)   // v178 锁屏卡上任
        timeObs = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            guard let self = self, let it = self.player.currentItem else { return }
            let t = CMTimeGetSeconds(it.currentTime())
            let d = CMTimeGetSeconds(it.duration)
            Task { @MainActor in
                if t.isFinite { self.currentTime = t }
                if d.isFinite { self.duration = d }
                NowPlayingHub.shared.pushThrottled(self)   // v178 心跳顺带报锁屏
            }
        }
    }

    func seek(_ t: Double) {
        player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600))
        currentTime = t
        NowPlayingHub.shared.push(self)   // v178 拖动同步
    }
    func setRate(_ r: Float) { rate = r; player.rate = r; NowPlayingHub.shared.push(self) }   // v178 变速同步

    func saveProgress() {
        guard let id = currentID, let it = player.currentItem else { return }
        let t = CMTimeGetSeconds(it.currentTime())
        let d = CMTimeGetSeconds(it.duration)
        guard t.isFinite, d.isFinite, d > 3 else { return }
        let done = t >= d - 1.5
        ProgressStore.set(id, done ? 0 : t)
        ProgressStore.setFrac(id, done ? 1 : t / d)   // v178 进度线分率
    }

    func observeEnd(_ onEnd: @escaping @MainActor () -> Void) {
        removeEnd()
        let mine = player
        // 关键: 播完通知是全 App 广播(object:nil), 必须自滤 item 归属 —
        // 否则影页看完一部, 映的休眠播放器也以为轮到自己, 后台偷开下一部=幽灵声
        endObs = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) { note in
                guard let it = note.object as? AVPlayerItem, it === mine.currentItem else { return }
                Task { @MainActor in onEnd() }
            }
    }
    private func removeEnd() { if let o = endObs { NotificationCenter.default.removeObserver(o); endObs = nil } }
    private func removeTime() {
        if let t = timeObs { player.removeTimeObserver(t); timeObs = nil }
        statusObs?.invalidate(); statusObs = nil
    }

    func pause() { saveProgress(); player.pause(); playing = false }
    func stop() { saveProgress(); player.pause(); player.replaceCurrentItem(with: nil); removeObs(); NowPlayingHub.shared.release(self) }   // v178 卸任交还锁屏卡   // v172 内功: 离场连播完广播观察器一并摘净(原先只摘心跳, 广播块被 NotificationCenter 攥着陪葬)
    func removeObs() { removeEnd(); removeTime() }
}

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    var player: AVPlayer? {
        get { videoLayer.player }
        set { videoLayer.player = newValue }
    }
}

struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    let fill: Bool
    func makeUIView(context: Context) -> PlayerContainerView {
        let v = PlayerContainerView()
        v.isUserInteractionEnabled = false
        v.player = player
        v.videoLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        return v
    }
    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        uiView.player = player
        uiView.videoLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}

// 细进度条（连续拖动）+ 倍速
struct PlayerScrubber: View {
    @ObservedObject var pc: PlayerController
    @State private var dragging = false
    @State private var dragFrac: CGFloat = 0
    private let rates: [Float] = [1.0, 1.25, 1.5, 2.0, 0.5, 0.75]

    private func cycleRate() {
        let i = rates.firstIndex(of: pc.rate) ?? -1
        pc.setRate(rates[((i + 1) + rates.count) % rates.count])
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(Self.fmt(dragging ? Double(dragFrac) * pc.duration : pc.currentTime))
                .font(.caption2.monospacedDigit()).foregroundStyle(.white)
            GeometryReader { geo in
                let w = max(geo.size.width, 1)
                let frac = CGFloat(pc.duration > 0
                    ? (dragging ? Double(dragFrac) : min(max(pc.currentTime / pc.duration, 0), 1))
                    : 0)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.28)).frame(height: 3)
                    Capsule().fill(Color.white).frame(width: max(0, w * frac), height: 3)
                    Circle().fill(.white)
                        .frame(width: dragging ? 13 : 9, height: dragging ? 13 : 9)
                        .offset(x: w * frac - (dragging ? 6.5 : 4.5))
                        .shadow(radius: 2)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            dragging = true
                            dragFrac = min(max(g.location.x / w, 0), 1)
                        }
                        .onEnded { g in
                            let f = min(max(g.location.x / w, 0), 1)
                            pc.seek(Double(f) * pc.duration)
                            dragging = false
                        }
                )
            }
            .frame(height: 22)
            Text(Self.fmt(pc.duration))
                .font(.caption2.monospacedDigit()).foregroundStyle(.white)
            Button { cycleRate() } label: {
                Text("\(Self.rateText(Double(pc.rate)))x")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.45)))
            }
        }
        .padding(.horizontal)
    }

    static func fmt(_ t: Double) -> String {
        guard t.isFinite, t >= 0 else { return "0:00" }
        let s = Int(t); return String(format: "%d:%02d", s / 60, s % 60)
    }
    static func rateText(_ r: Double) -> String {
        r == r.rounded() ? String(Int(r)) : String(format: "%g", r)
    }
}

// MARK: - 播放标签页

// v1.10.95 映退tab: 本页播放器整体封箱留档(sel == .play 续播分支随 tab 退役),
// 活下来的播放器是下面的 InlinePlayer(藏·inline / 场·连播 / feedFull 全屏)
// v1.10.104 映 tab 复活: 解除 95 号存档封印(#if false), PlayerView 原编原上岗
struct PlayerView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var pc = PlayerController()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let cur = app.current {
                PlayerSurface(player: pc.player, fill: app.aspectFill)
                    .ignoresSafeArea()

                Color.clear.contentShape(Rectangle())
                    .ignoresSafeArea()
                    .gesture(nav)
                    .onTapGesture(count: 2) { pc.togglePlay() }

                if app.revealUI {
                    VStack {
                        topBar(cur)
                        Spacer()
                        bottomBar(cur)
                    }
                    .transition(.opacity)
                }
                if !pc.playing {
                    // v1.10.217 dir-1: 暂停徽标 = ink55 圆 + 白细环 + 纸色播符(与坊同款)
                    ZStack {
                        Circle().fill(HgTok.ink.opacity(0.55))
                        Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                        Image(systemName: "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(HgTok.paper)
                    }
                    .frame(width: 68, height: 68)
                }
            } else {
                empty
            }
        }
        .onAppear {
            app.revealUI = false
            app.refresh()
            if app.current == nil && !app.videos.isEmpty { app.startShuffle() }
            if let c = app.current { pc.load(c.url, id: c.id) }
            pc.observeEnd { if app.autoAdvance { goNext() } else { pc.seek(pc.currentTime) } }
        }
        .onChange(of: app.selection) { sel in
            if sel == .play {
                AVPlayerRegistry.shared.quiet(except: pc)
                pc.player.playImmediately(atRate: pc.rate)
                pc.playing = true
            } else { pc.pause() }
        }
        .onDisappear { pc.pause(); pc.removeObs() }
        .background(TabBarAccessor(hidden: app.immersive))
        .toolbar(.hidden, for: .tabBar)   // v1.10.211 dir-1: 原生栏全隐藏, 自定义 ink 栏接管
        .statusBarHidden(app.immersive)
    }

    private func goNext() {
        app.advance()
        if let c = app.current { pc.load(c.url, id: c.id) }
    }
    private func goPrev() {
        app.back()
        if let c = app.current { pc.load(c.url, id: c.id) }
    }

    private var nav: some Gesture {
        DragGesture().onEnded { g in
            let dx = g.translation.width, dy = g.translation.height
            if abs(dx) > abs(dy) {
                withAnimation { app.revealUI = (dx > 0) }
            } else {
                if dy < -60 { goNext() }
                else if dy > 60 { goPrev() }
            }
        }
    }

    @ViewBuilder private func topBar(_ cur: VideoItem) -> some View {
        HStack {
            Button { app.toggleFav(cur.id) } label: {
                Image(systemName: app.favHas(cur.id) ? "star.fill" : "star")
                    .font(.title2)
                    .foregroundStyle(app.favHas(cur.id) ? HgTok.cin : HgTok.paper)
                    .shadow(color: HgTok.ink.opacity(0.7), radius: 3)   // v1.10.217 dir-1: 在追=朱砂星
            }
            Spacer()
            Button { app.autoAdvance.toggle() } label: {
                Text(app.autoAdvance ? "自动" : "手动").font(.subheadline)
                    .foregroundStyle(HgTok.paper)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(HgTok.ink.opacity(0.75))   // v1.10.217 dir-1 ink85 直角
            }
            Button { app.aspectFill.toggle() } label: {
                Text(app.aspectFill ? "拉伸" : "适配").font(.subheadline)
                    .foregroundStyle(HgTok.paper)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(HgTok.ink.opacity(0.75))
            }
        }
        .padding()
    }

    @ViewBuilder private func bottomBar(_ cur: VideoItem) -> some View {
        VStack(spacing: 10) {
            PlayerScrubber(pc: pc)
            HStack(spacing: 8) {
                Button { Orient.toggle() } label: {
                    Text(Orient.isLandscape ? "竖屏" : "横屏")
                        .font(.subheadline).foregroundStyle(HgTok.paper)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(HgTok.ink.opacity(0.75))
                }
                Spacer()
                Text(cur.title).font(HgFont.song(15)).bold()
                    .foregroundStyle(HgTok.paper).lineLimit(1)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                    .shadow(color: HgTok.ink.opacity(0.7), radius: 0, x: 2, y: 2)   // v1.10.217 dir-1 宋体纸色错影
                Spacer()
                Color.clear.frame(width: 60, height: 1)
            }
            .padding(.horizontal)
        }
        .padding(.bottom, 56)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            // v1.10.217 dir-1: 空态戏单化(纸色符号+朱砂直角块钮)
            Image(systemName: "play.circle").font(.system(size: 54))
                .foregroundStyle(HgTok.paper.opacity(0.6))
            Text("还没有视频\n去「解析」下载，或到「库」选择")
                .multilineTextAlignment(.center).foregroundStyle(HgTok.paper.opacity(0.7))
            Button { app.startShuffle() } label: {
                Text("开始随机播放").font(HgFont.song(14)).bold()
                    .foregroundStyle(HgTok.paper)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(HgTok.cin)
            }
        }
        .padding()
    }
}

// MARK: - 就地全屏播放器（库/收藏）

struct InlinePlayer: View {
    let video: VideoItem
    var eps: [VideoItem]? = nil        // 传入整部剧分集=自动连播模式(坊·观看全集)
    var startIdx: Int = 0
    var dmDir: URL? = nil              // 剧文件夹→弹幕.json 离线飘屏
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pc = PlayerController()
    @State private var fill = true
    @State private var curVid: VideoItem?
    @State private var eIdx = 0
    @State private var chrome = true
    @State private var dmAll: [Int: [DMItem]] = [:]
    @State private var dmItems: [DMItem] = []
    // v1.10.168 控制台化(163 皮肤同款): 选集弹层 / 锁屏 / 弹幕开关(与坊共档 feedDmOn)
    @State private var showEpSheet = false
    @State private var locked = false
    @State private var dmOn = UserDefaults.standard.object(forKey: "feedDmOn") as? Bool ?? true

    private var shown: VideoItem { curVid ?? video }

    private func syncDm() {
        dmItems = (eps != nil && dmOn) ? (dmAll[eIdx + 1] ?? []) : []
    }

    private func flipDm() {
        dmOn.toggle()
        UserDefaults.standard.set(dmOn, forKey: "feedDmOn")
        syncDm()
    }

    private func reveal() {
        withAnimation(.easeOut(duration: 0.2)) { chrome = true }
        hideLater()
    }
    private func hideLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if chrome { withAnimation(.easeIn(duration: 0.25)) { chrome = false } }
        }
    }

    private func nextEp() {
        guard let es = eps else { return }
        if eIdx + 1 < es.count {
            eIdx += 1
            syncDm()
            let nx = es[eIdx]
            curVid = nx
            pc.load(nx.url, id: nx.id)
        } else {
            pc.pause()   // 全剧播完: 停住出徽标, 下滑退出
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: pc.player, fill: fill)
                .ignoresSafeArea()
                .onAppear {
                    var start = video
                    if let es = eps, !es.isEmpty {
                        eIdx = min(startIdx, es.count - 1)
                        start = es[eIdx]
                    }
                    if let d = dmDir { dmAll = DanmakuStore.loadEps(d) ?? [:] }
                    else {
                        // v1.10.125 弹幕目录自检: 视频躺在带 弹幕.json 的剧文件夹里就自动挂弹幕
                        let dir = start.url.deletingLastPathComponent()
                        if (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.contains("弹幕.json") == true {
                            dmAll = DanmakuStore.loadEps(dir) ?? [:]
                        }
                    }
                    syncDm()
                    curVid = start
                    pc.load(start.url, id: start.id)
                    if eps != nil { pc.observeEnd { nextEp() } }
                    hideLater()
                }
                .onDisappear { pc.stop() }

            DanmakuLayer(pc: pc, items: dmItems)
                .ignoresSafeArea()

            Color.clear.contentShape(Rectangle())
                .ignoresSafeArea()
                .gesture(DragGesture().onEnded { g in
                    if g.translation.height > 80 { dismiss() }
                })
                .onTapGesture(count: 2) { pc.togglePlay() }
                .onTapGesture { if !locked { reveal() } }   // v168 锁屏后单击不唤面板

            VStack {
                if chrome {
                    HStack(spacing: 10) {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.down").font(.title2).foregroundStyle(.white).shadow(radius: 3)
                        }
                        Spacer()
                        // v1.10.168 锁屏: 藏尽面板只留右上小钥匙(163 同款)
                        Button { withAnimation { locked = true; chrome = false } } label: {
                            Image(systemName: "lock").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 36, height: 28)
                                .background(Capsule().fill(.black.opacity(0.45)))
                        }
                    }
                    .transition(.opacity)
                    .padding()
                }
                Spacer()
                if chrome {
                    // v1.10.168 底部控制台(163 同款): 本集海报卡 | 竖栏 收藏/选集/弹幕/跳头/更多
                    // 倍速与进度行自带旋钮; 横竖屏与拉伸适配收进更多
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .bottom, spacing: 10) {
                            Color.clear
                                .frame(width: 54, height: 76)
                                .overlay { Thumb(url: shown.url) }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(alignment: .bottomTrailing) {
                                    Text("已存")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Capsule().fill(Color.black.opacity(0.55)))
                                        .padding(3)
                                }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dramaName).font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white).lineLimit(1)
                                if let es = eps {
                                    Text("第 \(eIdx + 1) 集 · 共 \(es.count) 集")
                                        .font(.caption).foregroundStyle(.white.opacity(0.85))
                                        .contentTransition(.numericText())   // v177 切集滚号
                                        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: eIdx)
                                }
                                Text(shown.title).font(.caption2)
                                    .foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                    .contentTransition(.interpolate)   // v177 集题渐变
                                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: eIdx)
                            }
                            Spacer(minLength: 6)
                            VStack(spacing: 12) {
                                inlineRail(app.favHas(shown.id) ? "star.fill" : "star",
                                           "收藏", app.favHas(shown.id)) {
                                    app.toggleFav(shown.id)
                                }
                                if eps != nil {
                                    inlineRail("square.grid.2x2", "选集", false) { showEpSheet = true }
                                }
                                if !dmAll.isEmpty {
                                    inlineRail(dmOn ? "bubble.left.fill" : "bubble.left", "弹幕", dmOn) { flipDm() }
                                }
                                inlineRail("forward.end.fill", "跳头", false) {
                                    let t = pc.currentTime
                                    pc.seek(t < 40 ? 40 : t + 15)
                                }
                                Menu {
                                    Button { app.beginRename(shown) } label: { Label("改名", systemImage: "pencil") }
                                    Button(role: .destructive) { app.deleteVideo(shown) } label: { Label("删除", systemImage: "trash") }
                                    ShareLink(item: shown.url) { Label("分享文件", systemImage: "square.and.arrow.up") }
                                    Divider()
                                    Button { fill.toggle() } label: { Label(fill ? "拉伸铺满" : "完整适配", systemImage: "arrow.up.arrow.down") }
                                    Button { Orient.toggle() } label: { Label(Orient.isLandscape ? "转竖屏" : "转横屏", systemImage: "arrow.up.arrow.down") }
                                } label: {
                                    VStack(spacing: 3) {
                                        Image(systemName: "ellipsis").font(.system(size: 19))
                                        Text("更多").font(.system(size: 9))
                                    }
                                    .foregroundStyle(.white)
                                    .frame(width: 44, height: 44)
                                    .background(Capsule().fill(.black.opacity(0.45)))
                                }.buttonStyle(.plain)
                            }
                        }
                        PlayerScrubber(pc: pc)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                    .transition(.opacity)
                }
            }

            if !pc.playing {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 60))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(radius: 6)
            }
        }
        .statusBarHidden(!chrome)
        .overlay(alignment: .topTrailing) {
            if locked {
                Button { locked = false } label: {
                    Image(systemName: "lock.fill").font(.title3)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(8).background(Capsule().fill(.black.opacity(0.35)))
                }.padding(14)
            }
        }
        .sheet(isPresented: $showEpSheet) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                    ForEach(Array((eps ?? []).enumerated()), id: \.element.id) { i, v in
                        Button { pickEpInline(i) } label: {
                            CoverTile(v: v)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(alignment: .bottom) {
                                    Text("第\(i + 1)集")
                                        .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Capsule().fill(.black.opacity(0.55)))
                                        .padding(3)
                                }
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(i == eIdx ? HgAcc.c : Color.clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            .presentationDetents([.medium, .large])
        }
        .onDisappear { Orient.forcePortrait() }
    }

    // ---- v1.10.168 控制台小件 ----
    private var dramaName: String { shown.url.deletingLastPathComponent().lastPathComponent }
    private func pickEpInline(_ i: Int) {
        guard let es = eps, i < es.count else { return }
        showEpSheet = false
        eIdx = i
        curVid = es[i]
        syncDm()
        pc.load(es[i].url, id: es[i].id)
    }
    private func inlineRail(_ icon: String, _ label: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19))
                Text(label).font(.system(size: 9))
            }
            .foregroundStyle(on ? HgAcc.c : .white)
            .frame(width: 44, height: 44)
            .background(Capsule().fill(.black.opacity(0.45)))
        }.buttonStyle(.plain)
    }
}

// MARK: - 私密全屏播放器（右滑出 UI）

struct CleanPlayer: View {
    let video: VideoItem
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pc = PlayerController()
    @State private var showUI = false
    @State private var fill = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: pc.player, fill: fill)
                .ignoresSafeArea()
                .onAppear { pc.load(video.url, id: video.id) }
                .onDisappear { pc.stop() }

            Color.clear.contentShape(Rectangle())
                .ignoresSafeArea()
                .gesture(nav)
                .onTapGesture(count: 2) { pc.togglePlay() }

            if showUI {
                VStack {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.down").font(.title2).foregroundStyle(.white).shadow(radius: 3)
                        }
                        Spacer()
                        Button { fill.toggle() } label: {
                            Text(fill ? "拉伸" : "适配").font(.subheadline).foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Capsule().fill(.black.opacity(0.45)))
                        }
                    }.padding()
                    Spacer()
                    PlayerScrubber(pc: pc)
                    Text(video.title).font(.headline).foregroundStyle(.white).lineLimit(2)
                        .multilineTextAlignment(.center).padding(.horizontal)
                }
                .transition(.opacity)
            }
            if !pc.playing {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 60))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(radius: 6)
            }
        }
        .statusBarHidden(!showUI)
    }

    private var nav: some Gesture {
        DragGesture().onEnded { g in
            let dx = g.translation.width, dy = g.translation.height
            if abs(dx) > abs(dy) {
                withAnimation { showUI = (dx > 0) }
            } else {
                if dy > 60 { dismiss() }
            }
        }
    }
}

// MARK: - 短剧按序播放器（右滑出 UI；上滑下一集，下滑退出；自动下一集）

struct EpisodePlayer: View {
    let items: [VideoItem]
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pc = PlayerController()
    @State private var index: Int
    @State private var showUI = false
    @State private var fill = true
    // v1.10.125 短剧点集页补弹幕(用户报障: 只有坊入口有弹幕) — 与映/InlinePlayer 同款离线飘屏
    @State private var dmAll: [Int: [DMItem]] = [:]
    @State private var dmItems: [DMItem] = []
    // v1.10.163 控制台化三件状态 + app 环境(收藏/改名/删除走现成账)
    @State private var showEpSheet = false
    @State private var locked = false
    @State private var dmOn = true
    @EnvironmentObject private var app: AppState

    init(items: [VideoItem], start: Int) {
        self.items = items
        _index = State(initialValue: max(0, min(start, max(0, items.count - 1))))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if index < items.count {
                PlayerSurface(player: pc.player, fill: fill)
                    .ignoresSafeArea()

                DanmakuLayer(pc: pc, items: dmItems)
                    .ignoresSafeArea()

                Color.clear.contentShape(Rectangle())
                    .ignoresSafeArea()
                    .gesture(nav)
                    .onTapGesture(count: 2) { pc.togglePlay() }

                if showUI {
                    VStack {
                        HStack(spacing: 10) {
                            Button { dismiss() } label: {
                                Image(systemName: "chevron.down").font(.title2).foregroundStyle(.white).shadow(radius: 3)
                            }
                            Spacer()
                            // 锁屏: 藏尽面板只留右上小锁(参考图同款)
                            Button { withAnimation { locked = true; showUI = false } } label: {
                                Image(systemName: "lock").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                                    .frame(width: 36, height: 28)
                                    .background(Capsule().fill(.black.opacity(0.45)))
                            }
                            Button { fill.toggle() } label: {
                                Text(fill ? "拉伸" : "适配").font(.subheadline).foregroundStyle(.white)
                                    .padding(.horizontal, 14).padding(.vertical, 7)
                                    .background(Capsule().fill(.black.opacity(0.45)))
                            }
                        }.padding()
                        Spacer()
                        // v1.10.163 底部控制台: 本集海报卡+剧名集数集题 | 右竖列 收藏/选集/弹幕/更多
                        // 倍速与进度行自带(Scrubber 旋钮), 不再重复造
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .bottom, spacing: 10) {
                                Color.clear
                                    .frame(width: 54, height: 76)
                                    .overlay { Thumb(url: items[index].url) }
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(alignment: .bottomTrailing) {
                                        Text("已存")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(Capsule().fill(Color.black.opacity(0.55)))
                                            .padding(3)
                                    }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(dramaName).font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(.white).lineLimit(1)
                                    Text("第 \(index + 1) 集 · 共 \(items.count) 集")
                                        .font(.caption).foregroundStyle(.white.opacity(0.85))
                                        .contentTransition(.numericText())   // v177 切集滚号
                                        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: index)
                                    Text(items[index].title).font(.caption2)
                                        .foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                                        .contentTransition(.interpolate)   // v177 集题渐变
                                        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: index)
                                }
                                Spacer(minLength: 6)
                                VStack(spacing: 12) {
                                    railBtn(app.favHas(items[index].id) ? "star.fill" : "star",
                                            "收藏", app.favHas(items[index].id)) {
                                        app.toggleFav(items[index].id)
                                    }
                                    railBtn("square.grid.2x2", "选集", false) { showEpSheet = true }
                                    if !dmAll.isEmpty {
                                        railBtn(dmOn ? "bubble.left.fill" : "bubble.left", "弹幕", dmOn) { toggleDanmaku() }
                                    }
                                    Menu {
                                        Button { app.beginRename(items[index]) } label: { Label("改名", systemImage: "pencil") }
                                        Button(role: .destructive) {
                                            app.deleteVideo(items[index])
                                        } label: { Label("删除", systemImage: "trash") }
                                        ShareLink(item: items[index].url) { Label("分享文件", systemImage: "square.and.arrow.up") }
                                    } label: {
                                        VStack(spacing: 3) {
                                            Image(systemName: "ellipsis").font(.system(size: 19))
                                            Text("更多").font(.system(size: 9))
                                        }
                                        .foregroundStyle(.white)
                                        .frame(width: 44, height: 44)
                                        .background(Capsule().fill(.black.opacity(0.45)))
                                    }.buttonStyle(.plain)
                                }
                            }
                            PlayerScrubber(pc: pc)
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                    }
                    .transition(.opacity)
                }
                if !pc.playing {
                    // v1.10.217 dir-1: 暂停徽标 = ink55 圆 + 白细环 + 纸色播符(与坊同款)
                    ZStack {
                        Circle().fill(HgTok.ink.opacity(0.55))
                        Circle().strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5)
                        Image(systemName: "play.fill")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(HgTok.paper)
                    }
                    .frame(width: 68, height: 68)
                }
            }
        }
        .statusBarHidden(!showUI)
        .overlay(alignment: .topTrailing) {
            if locked {
                Button { locked = false } label: {
                    Image(systemName: "lock.fill").font(.title3)
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(8).background(Capsule().fill(.black.opacity(0.35)))
                }.padding(14)
            }
        }
        .sheet(isPresented: $showEpSheet) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10),
                                    GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 12) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, v in
                        Button { pickEp(i) } label: {
                            CoverTile(v: v)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(alignment: .bottom) {
                                    Text("第\(i + 1)集")
                                        .font(.system(size: 9, weight: .semibold)).monospacedDigit()
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(Capsule().fill(.black.opacity(0.55)))
                                        .padding(3)
                                }
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(i == index ? HgAcc.c : Color.clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                    }
                }
                .padding(12)
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            if index < items.count {
                let dir = items[index].url.deletingLastPathComponent()
                if (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.contains("弹幕.json") == true {
                    dmAll = DanmakuStore.loadEps(dir) ?? [:]
                }
                dmItems = dmAll[index + 1] ?? []
                pc.load(items[index].url, id: items[index].id)
            }
            pc.observeEnd { next() }
        }
        .onDisappear { pc.stop(); pc.removeObs() }
    }

    // ---- v1.10.163 控制台小件 ----
    private var dramaName: String { items[index].url.deletingLastPathComponent().lastPathComponent }
    private func toggleDanmaku() {
        dmOn.toggle()
        dmItems = dmOn ? (dmAll[index + 1] ?? []) : []
    }
    private func pickEp(_ i: Int) {
        showEpSheet = false
        index = i
        dmItems = dmOn ? (dmAll[i + 1] ?? []) : []
        pc.load(items[i].url, id: items[i].id)
    }
    private func railBtn(_ icon: String, _ label: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19))
                Text(label).font(.system(size: 9))
            }
            .foregroundStyle(on ? HgAcc.c : .white)
            .frame(width: 44, height: 44)
            .background(Capsule().fill(.black.opacity(0.45)))
        }.buttonStyle(.plain)
    }

    private var nav: some Gesture {
        DragGesture().onEnded { g in
            let dx = g.translation.width, dy = g.translation.height
            if abs(dx) > abs(dy) {
                withAnimation { showUI = (dx > 0) && !locked }
            } else {
                if dy < -60 { next() }
                else if dy > 60 { dismiss() }
            }
        }
    }

    private func next() {
        if index + 1 < items.count {
            index += 1
            dmItems = dmOn ? (dmAll[index + 1] ?? []) : []
            pc.load(items[index].url, id: items[index].id)
        } else {
            pc.pause()
        }
    }
}

// 用 UIKit 直接控制标签栏/状态栏显隐
struct TabBarAccessor: UIViewControllerRepresentable {
    let hidden: Bool
    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        vc.view = UIView(frame: .zero)
        vc.view.backgroundColor = .clear
        return vc
    }
    func updateUIViewController(_ vc: UIViewController, context: Context) {
        DispatchQueue.main.async {
            vc.tabBarController?.tabBar.isHidden = hidden
        }
    }
}
