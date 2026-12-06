import Foundation

// MARK: - 合集数据（免费公开接口，不耗 ifphp 配额）
struct MixEpisode: Identifiable {
    let id: String
    let title: String
    let embedded: URL?
    var durMs: Int = 0      // 官方时长，<20s = 卡片/预告碎料
    var num: Int = 0
}

struct MixData: Identifiable {
    let id: String          // mixID
    let name: String
    let eps: [MixEpisode]
    var freeDefault: Bool = false   // 短剧升级合集标记(存档兼容)；v1.10.179 起批量默认改扛多平台API
}

enum MixAPI {
    static let iosUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1"

    static func resolve(_ link: String) async -> String? {
        guard let u = RegexHelper.firstFullURL(link), let url = URL(string: u) else { return nil }
        var req = URLRequest(url: url)
        req.setValue(iosUA, forHTTPHeaderField: "User-Agent")
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let task = URLSession.shared.dataTask(with: req) { _, resp, _ in
                c.resume(returning: (resp as? HTTPURLResponse)?.url?.absoluteString ?? u)
            }
            task.resume()
        }
    }

    /// 抖音单集分享 → 查剧集关联：reflow 详情免签吐 series_id（红果剧在抖音官方号
    /// 以整剧合集分发；该 id 可直接喂 mix 接口）。找到返回 id，否则 nil。
    static func seriesID(for finalURL: String) async -> String? {
        guard let aid = RegexHelper.firstGroup(finalURL, pattern: "/share/video/(\\d{15,20})")
                ?? RegexHelper.firstGroup(finalURL, pattern: "/video/(\\d{15,20})") else { return nil }
        let u = "https://www.iesdouyin.com/aweme/v1/aweme/detail/?reflow_source=reflow_page"
              + "&web_id=undefined&device_id=undefined&aid=1128&aweme_id=\(aid)"
              + "&device_type=&device_platform=web&app=aweme&os=ios&ac=wifi"
        var req = URLRequest(url: URL(string: u)!)
        req.setValue(iosUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.iesdouyin.com/", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 12
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let s = String(data: data, encoding: .utf8) else { return nil }
        return RegexHelper.firstGroup(s, pattern: "\"series_id\":\"?(\\d{15,20})\"?")
    }

    static func mixID(from finalURL: String) -> String? {
        RegexHelper.firstGroup(finalURL, pattern: "/mix(?:/detail)?/(\\d{15,20})")
            ?? RegexHelper.firstGroup(finalURL, pattern: "mix_id=(\\d{15,20})")
            ?? RegexHelper.firstGroup(finalURL, pattern: "/collection/(\\d{15,20})")
            ?? RegexHelper.firstGroup(finalURL, pattern: "/playlet/detail/(\\d{15,20})")  // 抖音播剧=合集，id 即 mix_id（实测 mix 接口直接吐集列表）
    }

    static func fetch(mixID: String) async throws -> MixData {
        var eps: [MixEpisode] = []
        var cursor = 0
        var name = ""
        for _ in 0..<40 {   // 页上限护栏
            let u = "https://www.iesdouyin.com/aweme/v1/mix/aweme/?reflow_source=reflow_page"
                  + "&web_id=undefined&device_id=undefined&aid=1128&mix_id=\(mixID)"
                  + "&count=20&cursor=\(cursor)&device_type=&device_platform=web"
                  + "&publish_videocut=0&app=aweme&os=ios&ac=wifi"
            let d = try await getJSON(u)
            let lst = (d["aweme_list"] as? [[String: Any]]) ?? []
            for item in lst {
                guard let id = strOf(item["aweme_id"]) else { continue }
                let title = (item["desc"] as? String) ?? ""
                var emb: URL? = nil
                var dur = 0
                if let v = item["video"] as? [String: Any] {
                    dur = intOf(v["duration"]) ?? 0
                    if let pa = v["play_addr"] as? [String: Any],
                       let arr = pa["url_list"] as? [String], let first = arr.first {
                        emb = URL(string: first)
                    }
                }
                eps.append(MixEpisode(id: id, title: title.isEmpty ? "第\(eps.count + 1)集" : title, embedded: emb, durMs: dur))
            }
            if name.isEmpty { name = (d["mix_name"] as? String) ?? "" }
            let hasMore = intOf(d["has_more"]) ?? ((d["has_more"] as? Bool == true) ? 1 : 0)
            cursor = intOf(d["cursor"]) ?? (cursor + lst.count)
            if lst.isEmpty || hasMore == 0 { break }
            try await Task.sleep(nanoseconds: 400_000_000)
        }
        if eps.isEmpty { throw GError.failed("没读到合集内容（可能是付费合集或接口变动）") }
        for i in eps.indices { eps[i].num = i + 1 }
        if name.isEmpty {
            let du = "https://www.iesdouyin.com/aweme/v1/mix/detail/?reflow_source=reflow_page"
                   + "&web_id=undefined&device_id=undefined&aid=1128&mix_id=\(mixID)"
                   + "&device_type=&device_platform=web&app=aweme&os=ios&ac=wifi"
            if let d = try? await getJSON(du),
               let mi = d["mix_info"] as? [String: Any],
               let n = mi["mix_name"] as? String, !n.isEmpty { name = n }
        }
        return MixData(id: mixID, name: name.isEmpty ? "合集\(mixID.prefix(6))" : name, eps: eps)
    }

    private static func getJSON(_ u: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: u)!)
        req.setValue(iosUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.iesdouyin.com/", forHTTPHeaderField: "Referer")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200...299).contains(h.statusCode) { throw GError.http(h.statusCode) }
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw GError.noData }
        return d
    }
}

// MARK: - 断点/追更清单：mixID -> [集ID: 相对路径]
enum MixManifest {
    static func map(_ mixID: String) -> [String: String] {
        Ledger.decoded("mixdl", [String: [String: String]].self)?[mixID] ?? [:]
    }
    static func record(_ mixID: String, epID: String, rel: String) {
        var m = map(mixID); m[epID] = rel
        var all = Ledger.decoded("mixdl", [String: [String: String]].self) ?? [:]
        all[mixID] = m
        Ledger.putMap("mixdl", all)
    }
}

// MARK: - 后台下载会话：切去别的 app / 锁屏后 iOS 原生继续传输
final class BatchTransfer: NSObject, URLSessionDownloadDelegate {
    static let shared = BatchTransfer()
    private struct Pending { let cont: CheckedContinuation<URL, Error>; var dest: URL?; var status = 0 }
    private var table: [Int: Pending] = [:]
    private let lock = NSLock()   // 主线程登记 vs 后台回调线程，双向访问需加锁

    private func reg(_ id: Int, _ p: Pending) { lock.lock(); table[id] = p; lock.unlock() }
    private func setDest(_ id: Int, _ d: URL) {
        lock.lock(); if var p = table[id] { p.dest = d; table[id] = p }; lock.unlock()
    }
    private func setStatus(_ id: Int, _ s: Int) {
        lock.lock(); if var p = table[id] { p.status = s; table[id] = p }; lock.unlock()
    }
    private func take(_ id: Int) -> Pending? { lock.lock(); defer { lock.unlock() }; return table.removeValue(forKey: id) }

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.sian.douyinbox.batch")
        cfg.httpAdditionalHeaders = ["User-Agent": DouyinAPI.ua]
        return URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }()

    func download(_ url: URL, referer: String = "", cookie: String = "",
                  extra: [String: String] = [:]) async throws -> URL {
        var req = URLRequest(url: url)
        req.setValue(referer.isEmpty ? DouyinAPI.referer(for: url) : referer, forHTTPHeaderField: "Referer")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        for (k, v) in extra where k.lowercased() != "referer" { req.setValue(v, forHTTPHeaderField: k) }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
            let t = session.downloadTask(with: req)
            reg(t.taskIdentifier, Pending(cont: c))
            t.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // v1.10.201 状态码闸：4xx/5xx 的错误页 Body 别冒充成品（糖心分片案：假分片混进 TS 流最阴）
        if let hr = downloadTask.response as? HTTPURLResponse, !(200 ..< 300 ~= hr.statusCode) {
            setStatus(downloadTask.taskIdentifier, hr.statusCode)
            return
        }
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("bg_\(downloadTask.taskIdentifier).mp4")
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.moveItem(at: location, to: dest)) != nil {
            setDest(downloadTask.taskIdentifier, dest)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        guard let p = take(id) else { return }
        if let e = error { p.cont.resume(throwing: e) }
        else if p.status != 0 { p.cont.resume(throwing: GError.failed("HTTP \(p.status)")) }
        else if let d = p.dest { p.cont.resume(returning: d) }
        else { p.cont.resume(throwing: GError.failed("传输结束但文件丢失")) }
    }
}

// 下载并发槽（最多3路）与引擎调用节拍/健康度
actor Slots {
    private var used = 0
    func acquire() async { while used >= 3 { try? await Task.sleep(nanoseconds: 250_000_000) }; used += 1 }
    func release() { if used > 0 { used -= 1 } }
}
actor ParseGate {
    private var next = Date()
    func space() async {
        let w = next.timeIntervalSinceNow
        if w > 0 { try? await Task.sleep(nanoseconds: UInt64(w * 1_000_000_000)) }
        next = Date().addingTimeInterval(4)   // ≥4秒间隔 → 天然 ≤15次/分
    }
}
actor EngineHealth {
    private var fails = 0
    func noteError() -> Int { fails += 1; return fails }
    func reset() { fails = 0 }
    func dead() -> Bool { fails >= 4 }
}
actor StopFlag {
    private var stopped = false
    func setStop() { stopped = true }
    func clear() { stopped = false }
    func check() -> Bool { stopped }
}
actor EpQueue {
    private var q: [MixEpisode]
    init(_ eps: [MixEpisode]) { q = eps }
    func take() -> MixEpisode? { q.isEmpty ? nil : q.removeFirst() }
    func requeue(_ eps: [MixEpisode]) { q = eps + q }   // v1.10.179 卡片集打头回炉重下一轮
}

// v1.10.179 API路卡片计数器: 连吃两集卡片 = 接口方在发卡, 整批永久改道内嵌(省时不空转)
actor CardMeter {
    private var hits = 0
    private var fellBack = false
    func hit() -> Bool {            // 返回 true = 刚刚触发整批改道
        guard !fellBack else { return false }
        hits += 1
        if hits >= 2 { fellBack = true; return true }
        return false
    }
    func ok() { hits = 0 }
    func fell() -> Bool { fellBack }
}

// MARK: - 批量执行器（v1.3.1：后台会话 + 4 workers + 3并发下载）
@MainActor
final class BatchRunner: ObservableObject {
    enum Phase { case ready, running, done, failed }
    @Published var phase: Phase = .ready
    @Published var total = 0
    @Published var got = 0
    @Published var junk = 0    // 下发文件是卡片/空壳被拒收的集数
    @Published var junkEps: [MixEpisode] = []   // 缺片清单，供浏览器逐个补漏
    @Published var switched = false   // v1.10.179 连吃两卡片已整批转内嵌
    @Published var skipped = 0
    @Published var failed = 0
    @Published var current = ""

    private let stopFlag = StopFlag()
    func cancel() { Task { await stopFlag.setStop() } }

    func start(mix: MixData, base: String, useEngine: Bool, folderName: String,
               apiEngine: Engine? = nil,
               onFinish: @escaping () -> Void) async {
        phase = .running
        AppState.shared.keepAlive.start()   // 老 BGKeepAlive 补接线(批量本体是后台会话, 此为保险)
        await stopFlag.clear()
        got = 0; skipped = 0; failed = 0; junk = 0; junkEps = []; switched = false; total = 0
        current = ""

        let rec = MixManifest.map(mix.id)
        // 碎料过滤：<20 秒的官方卡片/预告集不当正片下载（durMs=0 未知时长时放行）
        let junkCut = mix.eps.filter { $0.durMs > 0 && $0.durMs < 20_000 }
        let pendingList = mix.eps.filter { ep in
            if ep.durMs > 0 && ep.durMs < 20_000 { return false }
            if let rel = rec[ep.id], SavePaths.exists(rel: rel) { return false }
            return true
        }
        skipped = mix.eps.count - pendingList.count - junkCut.count
        junkEps = junkCut
        junk = junkCut.count
        total = pendingList.count   // 进度只算真正要下的集，已存的不再虚增百分比

        let eng = apiEngine ?? EngineStore.current
        let realEngine = useEngine && eng.isIfphp
        let endpoint = eng == .svparse ? "svparse" : "dyjx"
        let apikey = KeyStore.value(for: eng)
        let folder = Naming.sanitize(folderName.isEmpty ? mix.name : folderName)

        let queue = EpQueue(pendingList)
        let flags = stopFlag
        let slots = Slots(); let gate = ParseGate(); let health = EngineHealth()
        let meter = CardMeter()   // v1.10.179 卡片计数器

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<min(4, pendingList.count) {
                group.addTask { [weak self] in
                    while true {
                        guard let ep = await queue.take() else { break }
                        let chk1 = await flags.check()
                        if chk1 { break }
                        await self?.showCur(ep)
                        var dlURL: URL?
                        var viaEngine = false   // v1.10.179 本轮是否API路取货
                        var useEngNow = realEngine
                        if useEngNow {
                            let dead = await health.dead()
                            let fell = await meter.fell()
                            useEngNow = !dead && !fell   // v1.10.179 整批改道后不再走API
                        }
                        if useEngNow {
                            while CallStats.current().minute >= CallStats.limits.minute {
                                let stopped = await flags.check()
                                if stopped { break }
                                try? await Task.sleep(nanoseconds: 15_000_000_000)
                            }
                            await gate.space()
                            do {
                                let r = try await ifphpParse(endpoint: endpoint, key: apikey,
                                    link: "https://www.douyin.com/video/\(ep.id)")
                                dlURL = r.options.first?.url
                                await health.reset()
                                viaEngine = true   // v1.10.179 这单是API路下的
                            } catch {
                                _ = await health.noteError()
                                dlURL = ep.embedded    // 引擎故障退内嵌
                            }
                        } else {
                            dlURL = ep.embedded
                        }
                        guard let u2 = dlURL else { await self?.addFail(); continue }
                        await slots.acquire()
                        do {
                            let file = try await BatchTransfer.shared.download(u2)
                            let rel = "\(base)/\(folder)/\(Naming.epName(num: ep.num, title: ep.title))"
                            let sz = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
                            // 碎料保险：官方时长看着完整，下发文件却可能只有卡片/空壳
                            if sz < 7_000_000 {
                                try? FileManager.default.removeItem(at: file)
                                if viaEngine {
                                    // v1.10.179 API路吃到卡片: 先退内嵌重下这一集; 连吃两集整批改道
                                    let trip = await meter.hit()
                                    if trip { await self?.noteSwitched() }
                                    await queue.requeue([ep])
                                } else {
                                    await self?.markJunk(ep)   // 内嵌路也是卡片 = 真碎料, 记账待补
                                }
                                await slots.release()   // v1.10.205: 碎料拒收路别漏槽——下面 continue 跳过循环尾的 release, 漏满 3 次整批死锁
                                continue
                            }
                            let ok = SavePaths.write(file, rel: rel)
                            try? FileManager.default.removeItem(at: file)
                            if ok {
                                if viaEngine { await meter.ok() }   // v1.10.179 API路交货成功清连续账
                                await self?.persist(mix.id, ep.id, rel)
                                await self?.addGot()
                            } else { await self?.addFail() }
                        } catch {
                            await self?.addFail()
                        }
                        await slots.release()
                    }
                }
            }
        }
        let wasStop = await stopFlag.check()
        phase = wasStop ? .failed : .done
        if wasStop { current = "已取消（已下保留，再粘同链接续传）" }
        AppState.shared.keepAlive.stop()
        onFinish()
    }

    private func showCur(_ ep: MixEpisode) { current = "第 \(ep.num) 集 · \(String(ep.title.prefix(24)))" }
    private func addGot() { got += 1 }
    private func addFail() { failed += 1 }
    private func markJunk(_ ep: MixEpisode) {
        junk += 1
        if !junkEps.contains(where: { $0.id == ep.id }) { junkEps.append(ep) }
    }
    private func noteSwitched() {   // v1.10.179 整批改道公告
        switched = true
        current = "⚠️ API 路连吃两集卡片 → 剩余集已自动转内嵌"
    }
    private func persist(_ mixID: String, _ epID: String, _ rel: String) { MixManifest.record(mixID, epID: epID, rel: rel) }
}
