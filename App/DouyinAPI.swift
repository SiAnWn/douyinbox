import Foundation
import UIKit

struct QualityOption {
    let label: String
    let url: URL
    let width: Int
    let height: Int
    let sizeBytes: Int
    let isOriginal: Bool
    var isHLS = false          // true=清单流(走 HLS 管线下载，url 仅作占位/真实 m3u8)
}

struct ParseResult: Identifiable {
    let id = UUID()
    let videoID: String
    let title: String
    let author: String
    let options: [QualityOption]
    var images: [String] = []          // 图文作品图片直链（ifphp type=image）
}

enum GError: LocalizedError {
    case noURL, failed(String), noData, noStream, http(Int), timeout
    var errorDescription: String? {
        switch self {
        case .noURL: return "链接里没找到网址"
        case .failed(let m): return m
        case .noData: return "接口没返回数据"
        case .noStream: return "没有可下载的清晰度"
        case .http(let c): return "HTTP \(c)"
        case .timeout: return "解析超时（抖音可能弹了登录/验证，可稍后重试或换引擎）"
        }
    }
}

enum DouyinAPI {
    static let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    static func extractURL(_ text: String) -> String? { RegexHelper.firstFullURL(text) }

    // 按下载域名自动带 Referer（抖音 CDN 要 douyin；B站直链要 bilibili，否则 403）
    static func referer(for url: URL) -> String {
        let h = url.host?.lowercased() ?? ""
        if h.contains("bilivideo") || h.contains("bilibili") { return "https://www.bilibili.com/" }
        if h.contains("kuaishou") || h.contains("gifshow") || h.contains("klivo") { return "https://www.kuaishou.com/" }
        return "https://www.douyin.com/"
    }

    static func download(_ url: URL, referer: String = "", cookie: String = "",
                         uaOverride: String = "",
                         progress: @escaping @Sendable (Double, Double) -> Void) async throws -> URL {
        let ref = referer.isEmpty ? DouyinAPI.referer(for: url) : referer
        let ua2 = uaOverride.isEmpty ? ua : uaOverride
        var rd: Data? = nil
        var lastErr: Error? = nil
        var stallTries = 0
        for attempt in 0..<8 {
            let d = Downloader(progress: progress)
            let final = stallTries >= 3          // 连续3次确认是慢线路后不再掐，认命下完
            do {
                return try await d.start(url, referer: ref, ua: ua2, cookie: cookie,
                                         resumeData: rd, stallOff: final)
            } catch {
                lastErr = error
                rd = d.resumeDataOut
                if d.isStall { stallTries += 1 }
                if attempt == 7 { break }
            }
        }
        throw lastErr ?? GError.failed("下载失败")
    }
}

enum RegexHelper {
    static func firstFullURL(_ s: String) -> String? {
        if let r = range(s, pattern: "https?://[^\\s，,、]+") { return String(s[r]) }
        return nil
    }
    static func range(_ s: String, pattern: String) -> Range<String.Index>? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: ns), let r = Range(m.range, in: s) else { return nil }
        return r
    }
    static func firstGroup(_ s: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: ns) else { return nil }
        for g in 1..<m.numberOfRanges {
            if let r = Range(m.range(at: g), in: s) { return String(s[r]) }
        }
        return nil
    }
}

func strOf(_ v: Any?) -> String? {
    if let s = v as? String { return s }
    if let n = v as? NSNumber { return n.stringValue }
    return nil
}
func intOf(_ v: Any?) -> Int? {
    if let i = v as? Int { return i }
    if let n = v as? NSNumber { return n.intValue }
    return nil
}

// MARK: - 存储目录：根(视频库) / 短剧/<名> / 私密/<名>
enum SavePaths {
    static var docs: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static func root(_ base: String) -> URL {          // base = "短剧" / "私密"
        let d = docs.appendingPathComponent(base, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func seriesDir(base: String, name: String) -> URL {   // 合集/创作者文件夹
        let d = root(base).appendingPathComponent(Naming.sanitize(name), isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func exists(rel: String) -> Bool {
        FileManager.default.fileExists(atPath: docs.appendingPathComponent(rel).path)
    }
    @discardableResult
    static func write(_ file: URL, rel: String) -> Bool {   // rel 如 "红果短剧/王某/01_x.mp4" 或 "抖音视频/x.mp4"
        let dest = docs.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: dest)
        return (try? FileManager.default.copyItem(at: file, to: dest)) != nil
    }
}

enum DownloadStore {
    private static let key = "downloadedMap"
    static func map() -> [String: String] {
        Ledger.decoded("downloadedMap", [String: String].self) ?? [:]
    }
    static func set(_ k: String, _ rel: String) {
        var m = map(); m[k] = rel; Ledger.putMap("downloadedMap", m)
    }
}

// MARK: - 命名/格式工具
enum Naming {
    static let illegal = CharacterSet(charactersIn: "\\/:*?\"<>|\n\r\t")
    static func sanitize(_ s: String) -> String {
        var t = s.components(separatedBy: illegal).joined(separator: " ")
        while t.contains("  ") { t = t.replacingOccurrences(of: "  ", with: " ") }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func fileName(_ author: String, _ title: String, _ opt: QualityOption, vid: String = "") -> String {
        let a = sanitize(author), c = sanitize(title)
        var base = [a, c].filter { !$0.isEmpty }.joined(separator: " ")
        // 1.10.134 无标题防覆盖: 同作者多条无题视频 base 全同 → 后者静默覆盖前者(用户实锤"当前视频被下一个无标题替换")
        // title 缺失即把抖音 ID 尾巴烧进名字保唯一; vid 自带唯一性且顺带方便日后对账
        if c.isEmpty, !vid.isEmpty { base = (base.isEmpty ? "douyin" : base) + "_" + String(vid.suffix(12)) }
        let tag = sanitize(opt.label).replacingOccurrences(of: "（最高画质）", with: "")
        if !tag.isEmpty { base += "_" + tag }
        if base.count > 60 { base = String(base.prefix(60)) }
        if base.isEmpty { base = "douyin_\(opt.width)x\(opt.height)_\(Int(Date().timeIntervalSince1970))" }
        return base + ".mp4"
    }
    static func fmtSpeed(_ bps: Double) -> String {
        if bps <= 0 { return "计算中…" }
        if bps >= 1048576 { return String(format: "%.1f MB/s", bps / 1048576.0) }
        return String(format: "%.0f KB/s", bps / 1024.0)
    }
    static func fmtSize(_ b: Int) -> String {
        b > 0 ? String(format: "%.1f MB", Double(b) / 1048576.0) : "大小未知"
    }
    // v1.10.183 双行题(用户点单): 拆 (作者名, 文案)。#话题/@提及/纯表情 token 全进碎纸机,
    // 剩下的第一口=行一(多为作者昵称), 余文=行二; 展示美容, 不动真文件名
    nonisolated static func duo(_ raw: String) -> (String, String) {
        var t = beautify(raw)
        if let r = try? NSRegularExpression(pattern: #"#[^\s]+|@[^\s]+"#) {
            t = r.stringByReplacingMatches(in: t, options: [], range: NSRange(t.startIndex..., in: t), withTemplate: " ")
        }
        let ws = CharacterSet.whitespacesAndNewlines
        let emojiOnly: (String) -> Bool = { s in
            let sc = s.unicodeScalars
            guard !sc.isEmpty else { return false }
            for u in sc {
                let v = u.value
                let emo = (v >= 0x1F000 && v <= 0x1FAFF) || (v >= 0x2600 && v <= 0x27BF) ||
                          (v >= 0x2B00 && v <= 0x2BFF) || (v >= 0x2190 && v <= 0x21FF) ||
                          v == 0xFE0F || v == 0x200D || (v >= 0x1F1E6 && v <= 0x1F1FF)
                if !emo && !ws.contains(u) { return false }
            }
            return true
        }
        let toks = t.split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty && !emojiOnly($0) }
        guard let first = toks.first else {
            return (t.trimmingCharacters(in: ws), "")
        }
        return (first, toks.dropFirst().joined(separator: " "))
    }

    // v1.10.171 展示美容: 只改显示不动真文件名(改名/搜索/查重走原名)
    // ①删画质尾巴(角标已展示) ②20开头12~15位时间戳→MM-DD HH:MM ③中文头+随机码尾→留头
    nonisolated static func beautify(_ raw: String) -> String {
        var t = raw
        if t.count > 90 { t = String(t.prefix(90)) }
        // ① 画质后缀
        if let r = try? NSRegularExpression(pattern: #"[ _\-]*(1080|720|968|1440|2160|480|540|576|360|240)([ _\-]*(P|p|超清|高清|标清|最高画质))?[ _\-]*$"#) {
            let rng = NSRange(t.startIndex..., in: t)
            if let m = r.firstMatch(in: t, options: [], range: rng),
               let rr = Range(m.range, in: t), rr.lowerBound != t.startIndex {
                t = String(t[..<rr.lowerBound])
            }
        }
        // ② 时间戳段
        if let r = try? NSRegularExpression(pattern: #"20\d{10,13}"#) {
            let rng = NSRange(t.startIndex..., in: t)
            if let m = r.firstMatch(in: t, options: [], range: rng),
               let rr = Range(m.range, in: t) {
                let digits = String(t[rr])
                let mo = digits.dropFirst(4).prefix(2), dd = digits.dropFirst(6).prefix(2)
                let hh = digits.dropFirst(8).prefix(2), mi = digits.dropFirst(10).prefix(2)
                let moi = Int(mo) ?? 99, ddi = Int(dd) ?? 99, hhi = Int(hh) ?? 99, mii = Int(mi) ?? 99
                if moi >= 1, moi <= 12, ddi >= 1, ddi <= 31, hhi <= 23, mii <= 59 {
                    let stamp = mo + "-" + dd + " " + hh + ":" + mi
                    let cut = CharacterSet(charactersIn: " _-·")
                    let head = String(t[..<rr.lowerBound]).trimmingCharacters(in: cut)
                    let tail = String(t[rr.upperBound...]).trimmingCharacters(in: cut)
                    var parts: [String] = []
                    if !head.isEmpty {
                        if head.count > 7 && head.allSatisfy({ $0.isNumber }) {
                            parts.append(String(head.prefix(4)) + "…")
                        } else { parts.append(head) }
                    }
                    parts.append(stamp)
                    if !tail.isEmpty && tail.count <= 12 { parts.append(tail) }
                    t = parts.joined(separator: " · ")
                }
            }
        }
        // ③ 随机码尾巴(头含中文才敢砍)
        if let r = try? NSRegularExpression(pattern: #"[ _\-][a-z0-9]{8,}$"#) {
            let rng = NSRange(t.startIndex..., in: t)
            if let m = r.firstMatch(in: t, options: [], range: rng),
               let rr = Range(m.range, in: t) {
                let head = String(t[..<rr.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " _-·"))
                if !head.isEmpty && Naming.hasCJK(head) { t = head }
            }
        }
        let cleaned = t.trimmingCharacters(in: CharacterSet(charactersIn: " _-·"))
        return cleaned.isEmpty ? raw : cleaned
    }
    nonisolated private static func hasCJK(_ s: String) -> Bool {
        for u in s.unicodeScalars where (0x4E00...0x9FFF).contains(u.value)
            || (0x3000...0x303F).contains(u.value) || (0xFF00...0xFFEF).contains(u.value) { return true }
        return false
    }

    static func epName(num: Int, title: String) -> String {
        let c = sanitize(title)
        var base = String(format: "%02d_", num) + c
        if base.count > 64 { base = String(base.prefix(64)) }
        return base + ".mp4"
    }
}

// MARK: - 下载代理（进度/速度回调 + 限速断线自动续传重连）
struct StallError: Error {}

final class Downloader: NSObject, URLSessionDownloadDelegate {
    private let progress: @Sendable (Double, Double) -> Void
    private var cont: CheckedContinuation<URL, Error>?
    private var lastBytes: Int64 = 0
    private var lastTime = Date()
    private var smooth: Double = 0
    private var slowSince: Date?
    private var stalled = false
    private var stallOff = false
    private var resumeData: Data?

    var resumeDataOut: Data? { resumeData }
    var isStall: Bool { stalled }

    init(progress: @escaping @Sendable (Double, Double) -> Void) { self.progress = progress }

    func start(_ url: URL, referer: String, ua: String, cookie: String = "",
               resumeData rd: Data? = nil, stallOff off: Bool = false) async throws -> URL {
        stallOff = off
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        let task: URLSessionDownloadTask
        if let rd = rd {
            task = session.downloadTask(withResumeData: rd)
        } else {
            var req = URLRequest(url: url)
            req.setValue(referer, forHTTPHeaderField: "Referer")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
            task = session.downloadTask(with: req)
        }
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
            self.cont = c; self.lastTime = Date(); task.resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let now = Date(); let dt = now.timeIntervalSince(lastTime)
        let frac = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        if dt > 0 { let inst = Double(totalBytesWritten - lastBytes) / dt; smooth = smooth == 0 ? inst : smooth * 0.8 + inst * 0.2 }
        lastBytes = totalBytesWritten; lastTime = now
        // 限速猎手：平滑速度连续 8 秒低于 120KB/s → 主动掐线产断点（新连接=新配额）
        if !stallOff, bytesWritten > 0, smooth > 1024, smooth < 122_880 {
            if slowSince == nil { slowSince = now }
            if let t0 = slowSince, now.timeIntervalSince(t0) > 8 {
                stalled = true
                downloadTask.cancel(byProducingResumeData: { [weak self] rd in self?.resumeData = rd } )
                return
            }
        } else {
            slowSince = nil
        }
        progress(frac, smooth)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("dy_\(UUID().uuidString).mp4")   // v1.10.205: 秒级名同秒并发被互删互踩(先 removeItem 同名), 静默存错内容
        try? FileManager.default.removeItem(at: dest)
        if (try? FileManager.default.moveItem(at: location, to: dest)) != nil { cont?.resume(returning: dest) }
        else { cont?.resume(throwing: GError.failed("保存临时文件失败")) }
        cont = nil; session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let e = error, cont != nil else { return }
        if let rd = (e as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data { resumeData = rd }
        cont?.resume(throwing: stalled ? StallError() : e)
        cont = nil; session.finishTasksAndInvalidate()
    }
}
