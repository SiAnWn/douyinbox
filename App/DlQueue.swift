import SwiftUI
import AVFoundation

// v1.10.228 下载队列: 多条链接进队、并发泳道跑(设置页 1-3 可调, 默认 2), 完一条自动提下一条;
// 泳道 job = resolve → 解析 → 自动选档(首个非红果档) → 直链/HLS 下载主干(与拾页 pick 同 API 同记账口径);
// 合集/红果命中不进泳道( item 标注记, 回拾页面板走选择/选档 ); 逐条可取消; 完成/失败/取消可一键清。
// 队列固定落视频库(一键流语义, 不吃面板位置记忆)。

@MainActor
final class DlQueue: ObservableObject {
    static let shared = DlQueue()

    enum State: Equatable {
        case queued
        case parsing
        case downloading
        case done(String)
        case failed(String)
        case canceled
    }

    struct Item: Identifiable {
        let id = UUID()
        let link: String
        var title: String
        var state: State = .queued
        var frac: Double = 0
        var speed = ""
        var task: Task<Void, Never>?
        var runner: BatchRunner?   // v1.10.229 短剧进队: 骑 BatchRunner(内部 3 并发+碎料闸+续传)
        var updated = Date()       // v1.10.231 看门狗用: 任何 upd 都刷新, 静止超阈判僵死
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var running = 0
    private weak var app: AppState?
    private var watchdog: Task<Void, Never>?

    private let lanesMax = 3

    // v1.10.231 全链路日志(铁律: 新功能必带钩子)
    private func note(_ s: String) { HGTrail.note("dlq " + s) }

    private func upd(_ id: UUID, _ body: (inout Item) -> Void) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        body(&items[i])
        items[i].updated = Date()
    }

    // v1.10.231 终态横幅: 队列完/败岛通知报功, 不用盯面板
    private func finishNote(_ id: UUID, _ text: String) {
        BoxIsland.banner("勾栏 · 队列", text)
    }

    var lanes: Int {
        let v = UserDefaults.standard.integer(forKey: "dlLanes")
        return min(lanesMax, max(1, v == 0 ? 2 : v))
    }

    func enqueue(link: String, app: AppState) {
        let l = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !l.isEmpty else { return }
        self.app = app
        note("enqueue " + String(l.suffix(20)))
        items.append(Item(link: l, title: String(l.suffix(24))))
        pump()
    }

    func cancel(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let st = items[i].state
        items[i].task?.cancel()
        items[i].task = nil
        items[i].runner?.cancel()
        if st == .downloading || st == .parsing {
            items[i].state = .canceled
            running = max(0, running - 1)
        } else {
            items.remove(at: i)
        }
        pump()
    }

    func clearFinished() {
        items.removeAll { it in
            switch it.state {
            case .done, .failed, .canceled: return true
            default: return false
            }
        }
        pump()
    }

    private func pump() {
        // v1.10.231 自愈: 泳道数夹回真实非终态条目数(僵尸 job 不再占坑饿死新条目)
        let live = items.filter { $0.state == .parsing || $0.state == .downloading }.count
        if running > live { note("running clamp \(running)->\(live)"); running = live }
        while running < lanes {
            guard let i = items.firstIndex(where: { $0.state == .queued }) else { break }
            let id = items[i].id
            running += 1
            note("lane start " + items[i].title)
            items[i].task = Task { await runItem(id: id) }
        }
        startWatchdog()
    }

    // v1.10.231 看门狗: 解析停摆 5min / 下载停摆 10min 判死放坑(用户真机"没开始"疑僵尸占坑案)
    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self else { return }
                let now = Date()
                for it in self.items {
                    guard case .parsing = it.state else { continue }
                    if now.timeIntervalSince(it.updated) > 300 {
                        self.note("stall parsing " + it.title)
                        self.upd(it.id) { $0.state = .failed("解析停摆") }
                        self.finishNote(it.id, it.title + " 解析停摆")
                    }
                }
                for it in self.items {
                    guard case .downloading = it.state else { continue }
                    if it.frac == 0, it.speed.isEmpty, now.timeIntervalSince(it.updated) > 600 {
                        self.note("stall downloading " + it.title)
                        it.runner?.cancel()
                        self.upd(it.id) { $0.state = .failed("下载停摆") }
                        self.finishNote(it.id, it.title + " 下载停摆")
                    }
                }
                self.pump()
            }
        }
    }

    private func runItem(id: UUID) async {
        defer {
            running = max(0, running - 1)
            pump()
        }
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let link = items[i].link
        note("job start " + String(link.suffix(20)))
        do {
            try Task.checkCancellation()
            upd(id) { $0.state = .parsing }
            let resolved = await MixAPI.resolve(link) ?? link
            // v1.10.229 用户点单: 短剧(合集)进队 = 骑 BatchRunner 整批跑(碎料闸/续传/3 并发内部自治)
            let mid = MixAPI.mixID(from: resolved)
            if let mid {
                guard let m = try? await MixAPI.fetch(mixID: mid), m.eps.count > 1 else {
                    upd(id) { $0.state = .failed("合集拉取失败"); $0.title = String(resolved.suffix(24)) }
                    return
                }
                let isWeb = EngineStore.current == .web
                let useApi = !isWeb && !KeyStore.value(for: .svparse).isEmpty
                let runner = BatchRunner()
                upd(id) { $0.state = .downloading; $0.runner = runner; $0.title = String(m.name.prefix(24)) }
                Task { @MainActor [weak self] in
                    while runner.phase == .running {
                        self?.upd(id) { it in
                            guard it.state == .downloading else { return }
                            let done = runner.got + runner.skipped + runner.failed + runner.junk
                            it.speed = "第\(min(done + 1, runner.total))/\(runner.total)集 " + String(runner.current.suffix(10))
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
                await runner.start(mix: m, base: "红果短剧",
                    useEngine: useApi, folderName: m.name,
                    apiEngine: useApi ? .svparse : nil) { [weak self] in
                    guard let self else { return }
                    Task { @MainActor in
                        self.upd(id) { it in
                            it.runner = nil
                            guard it.state == .downloading else { return }
                            if it.state == .canceled { return }
                            if runner.got > 0 {
                                it.state = .done("已存 \(runner.got) 集" + (runner.junk > 0 ? " · 拒收\(runner.junk)" : ""))
                            } else if runner.failed > 0 {
                                it.state = .failed("批量失败 \(runner.failed) 集")
                            } else {
                                it.state = .done("无待下集")
                            }
                        }
                        self.app?.refreshDramaSeries()
                        self.app?.refresh()
                    }
                }
                return
            }
            let r = Hongguo.isHongguo(link)
                ? try await Hongguo.parseWithHeal(link)
                : try await ParseRouter.parse(link: resolved)
            upd(id) { $0.title = String(r.title.prefix(24)) }
            try Task.checkCancellation()
            guard let opt = r.options.first(where: { !($0.url.scheme ?? "").hasPrefix("hg") }) else {
                upd(id) { $0.state = .failed("红果档：回拾页面板选画质") }
                return
            }
            let rel = try await download(id: id, r: r, opt: opt, link: link)
            upd(id) { $0.state = .done(rel) }
            note("done " + rel)
            finishNote(id, (items.first(where: { $0.id == id })?.title ?? "") + " 已存 " + rel)
        } catch is CancellationError {
            upd(id) { $0.state = .canceled }
            note("canceled")
        } catch {
            let msg = String(error.localizedDescription.prefix(60))
            upd(id) { $0.state = .failed(msg) }
            note("fail " + msg)
            finishNote(id, (items.first(where: { $0.id == id })?.title ?? "") + " 失败 " + msg)
        }
    }

    // 下载主干: 直链或 HLS, 与拾页 pick 同口径(30KB 产物闸/记账/刷新)
    private func download(id: UUID, r: ParseResult, opt: QualityOption, link: String) async throws -> String {
        let name = Naming.fileName(r.author, r.title, opt, vid: r.videoID)
        if opt.isHLS {
            var m3u8 = opt.url.absoluteString
            if link.contains("/videos/") || m3u8.contains("placeholder.local") {
                let st = try? await BoatSite.streams(pageURL: link)
                if let st, !st.isEmpty { m3u8 = st[0].m3u8 }
            }
            let baseName = name.hasSuffix(".mp4") ? String(name.dropLast(4)) : name
            upd(id) { $0.state = .downloading }
            let saved = try await HLSSmart.download(
                baseName: baseName, m3u8Str: m3u8,
                tok: HLSToken(referer: link.isEmpty ? m3u8 : link, cookie: "", headers: [:]),
                preferApple: false) { frac, sps in
                Task { @MainActor in
                    self.upd(id) { $0.frac = frac; $0.speed = Naming.fmtSpeed(sps) }
                }
            }
            let sz = (try? FileManager.default.attributesOfItem(atPath: SavePaths.docs.appendingPathComponent(saved).path))?[.size] as? Int ?? 0
            guard sz >= 30_000 else {
                try? FileManager.default.removeItem(at: SavePaths.docs.appendingPathComponent(saved))
                throw GError.failed("产物过小(\(sz / 1024)KB)：流地址可能已过期")
            }
            // HLSSmart 写相对根; 队列落视频库
            let fm = FileManager.default
            let dstRel = "抖音视频/" + saved
            let src = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(saved)
            let dst = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(dstRel)
            try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: dst)
            guard (try? fm.moveItem(at: src, to: dst)) != nil else { throw GError.failed("移动到目标位置失败") }
            DownloadStore.set("\(r.videoID)|\(opt.label)", dstRel)
            app?.refresh()
            return dstRel
        }
        upd(id) { $0.state = .downloading }
        let file = try await DouyinAPI.download(opt.url) { frac, sps in
            Task { @MainActor in
                self.upd(id) { $0.frac = frac; $0.speed = Naming.fmtSpeed(sps) }
            }
        }
        let sz = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
        guard sz >= 30_000 else {
            try? FileManager.default.removeItem(at: file)
            throw GError.failed("文件过小(\(sz / 1024)KB)：直链可能已失效")
        }
        let rel = "抖音视频/" + name
        guard SavePaths.write(file, rel: rel) else { throw GError.failed("保存失败：无法写入目录") }
        DownloadStore.set("\(r.videoID)|\(opt.label)", rel)
        app?.refresh()
        return rel
    }
}