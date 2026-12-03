import Foundation
import UIKit
import CryptoKit
import CommonCrypto
import Compression

// ================= 糖心 vlog 源（v1.10.196 首发）=================
// 两级协议（按 D:\AI\handoff\avbox_txvlog 交接单逐字节复刻）：
//   ① 盒子后端(怪手 AVBox, http://IP:6868, 18 池轮换) GET box/api/splash → token_txvlog（每日变，绝不硬编码）
//   ② 糖心站(7 域择路, POST txapi/*)：body = iv‖AES-256-CBC(gzip(json))，key = HMAC-SHA256 派生自 reqUid；
//      sign = md5hex(salt + reqUid|ts|uri)_ts；响应 key 就用本请求的 reqUid 再派生（PC 实锤）。
// 红线：糖心与盒子后端全是海外站 → 一律走 viaProxy 会话（尊重 Clash 节点），与红果 direct 会话泾渭分明。
// 配方参数皆可 UserDefaults 覆写（TxCfg），上游换配方时改默认值即可，不烧死。

// MARK: - 通用加密小工具
enum AvboxCrypto {
    static func md5Hex(_ d: Data) -> String {
        Insecure.MD5.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }
    static func md5Hex(_ s: String) -> String { md5Hex(Data(s.utf8)) }

    static func hexToBytes(_ h: String) -> [UInt8] {
        var out: [UInt8] = []; var it = h.utf8.makeIterator()
        while let a = it.next(), let b = it.next() {
            let x = String(UnicodeScalar(a)) + String(UnicodeScalar(b))
            out.append(UInt8(x, radix: 16) ?? 0)
        }
        return out
    }

    static func rand16() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }

    static func hmacSHA256(key: Data, msg: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: key)))
    }

    // gzip：Compression 框架输出实测可能是裸 deflate（v9.35 lift 血案），智能剥壳后套标准 gz 壳
    static func gzip(_ d: Data) -> Data {
        let cap = d.count + 512
        var comp = Data(count: cap)
        let n = comp.withUnsafeMutableBytes { ob in
            d.withUnsafeBytes { ib in
                compression_encode_buffer(ob.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          ib.bindMemory(to: UInt8.self).baseAddress!, d.count, nil,
                                          COMPRESSION_ZLIB)
            }
        }
        comp = comp.subdata(in: 0..<max(n, 1))
        var body = comp
        if comp.count > 6, comp[0] & 0x0f == 8, (Int(comp[0]) << 8 | Int(comp[1])) % 31 == 0 {
            body = comp.subdata(in: 2..<(comp.count - 4))   // zlib 流壳：剥 2 头 + 4 adler
        }
        var out = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff])
        out.append(body)
        out.append(Data([UInt32(truncatingIfNeeded: crc32(d))].leLE()))
        out.append(Data([UInt32(truncatingIfNeeded: d.count)].leLE()))
        return out
    }

    static func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        }
        return ~c
    }

    // gunzip：1f8b 容器(含 FLG 扩展头) / zlib 流 / 裸 deflate 三路智能分流，失败回 nil
    static func gunzip(_ d: Data) -> Data? {
        if d.count > 18, d[0] == 0x1f, d[1] == 0x8b {
            var off = 10
            let flg = d[3]
            if flg & 0x01 != 0, off + 2 <= d.count {           // FEXTRA
                off += 2 + Int(d[off]) + Int(d[off + 1]) * 256
            }
            if flg & 0x08 != 0 { while off < d.count, d[off] != 0 { off += 1 }; off += 1 }   // FNAME
            if flg & 0x10 != 0 { while off < d.count, d[off] != 0 { off += 1 }; off += 1 }   // FCOMMENT
            if flg & 0x02 != 0 { off += 2 }                                                  // FHCRC
            guard off + 8 <= d.count else { return nil }   // 头后至少留 crc+isize 8 字节，防坏 FLG 把 off 顶过界
            let payload = d.subdata(in: off..<(d.count - 8))
            if let r = inflateRaw(payload, hint: Int(readLE32(d, d.count - 4))) { return r }
            // 万一解码器只认 zlib 壳：借 78 9C 壳把裸 deflate 递过去（尾巴凑 4 字节让它吞）
            return inflateZlib(Data([0x78, 0x9C]) + payload + Data(count: 4))
        }
        if d.count > 6, d[0] & 0x0f == 8, (Int(d[0]) << 8 | Int(d[1])) % 31 == 0 {
            if let r = inflateZlib(d) { return r }             // zlib 流
            if d.count > 10, let r = inflateRaw(d.subdata(in: 2..<(d.count - 4))) { return r }
        }
        return inflateRaw(d)
    }

    static func readLE32(_ d: Data, _ at: Int) -> UInt32 {
        UInt32(d[at]) | UInt32(d[at+1]) << 8 | UInt32(d[at+2]) << 16 | UInt32(d[at+3]) << 24
    }

    static func inflateRaw(_ d: Data, hint: Int = 0) -> Data? {
        let cap = max(hint, d.count * 8 + 4096)
        guard cap < 400_000_000 else { return nil }
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { ob in
            d.withUnsafeBytes { ib in
                compression_decode_buffer(ob.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          ib.bindMemory(to: UInt8.self).baseAddress!, d.count, nil,
                                          COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return out.subdata(in: 0..<n)
    }

    static func inflateZlib(_ d: Data) -> Data? {
        let cap = max(d.count * 8 + 4096, 4096)
        guard cap < 400_000_000 else { return nil }
        var out = Data(count: cap)
        let n = out.withUnsafeMutableBytes { ob in
            d.withUnsafeBytes { ib in
                compression_decode_buffer(ob.bindMemory(to: UInt8.self).baseAddress!, cap,
                                          ib.bindMemory(to: UInt8.self).baseAddress!, d.count, nil,
                                          COMPRESSION_ZLIB)
            }
        }
        guard n > 0 else { return nil }
        return out.subdata(in: 0..<n)
    }

    // AES-CBC (PKCS7)，key 16/24/32 字节通吃（CommonCrypto）
    static func aesCBC(key: Data, iv: Data, data: Data, decrypt: Bool) -> Data? {
        guard key.count == 16 || key.count == 24 || key.count == 32, iv.count == 16 else { return nil }
        var out = Data(count: data.count + 16)
        var moved = 0
        let st = out.withUnsafeMutableBytes { ob in
            data.withUnsafeBytes { ib in
                key.withUnsafeBytes { kb in
                    iv.withUnsafeBytes { ivb in
                        CCCrypt(decrypt ? CCOperation(kCCDecrypt) : CCOperation(kCCEncrypt),
                                CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                kb.baseAddress!, key.count, ivb.baseAddress!,
                                ib.baseAddress!, data.count,
                                ob.baseAddress!, ob.count, &moved)
                    }
                }
            }
        }
        guard st == CCStatus(kCCSuccess), moved > 0 else { return nil }
        return out.subdata(in: 0..<moved)
    }

    // AES-ECB (PKCS7)：糖心封面 .bnc 专用
    static func aesECB(key: Data, data: Data, decrypt: Bool) -> Data? {
        guard key.count == 16 || key.count == 24 || key.count == 32 else { return nil }
        var out = Data(count: data.count + 16)
        var moved = 0
        let st = out.withUnsafeMutableBytes { ob in
            data.withUnsafeBytes { ib in
                key.withUnsafeBytes { kb in
                    CCCrypt(decrypt ? CCOperation(kCCDecrypt) : CCOperation(kCCEncrypt),
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode),
                            kb.baseAddress!, key.count, nil,
                            ib.baseAddress!, data.count,
                            ob.baseAddress!, ob.count, &moved)
                }
            }
        }
        guard st == CCStatus(kCCSuccess), moved > 0 else { return nil }
        return out.subdata(in: 0..<moved)
    }
}

private extension Array where Element == UInt32 {
    func leLE() -> [UInt8] {
        var o: [UInt8] = []
        for v in self { o.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]) }
        return o
    }
}

// MARK: - 可配常量（UserDefaults 覆写位在前，出厂值兜底）
enum TxCfg {
    static func s(_ key: String, _ def: String) -> String {
        (UserDefaults.standard.string(forKey: "tx_" + key)) ?? def
    }
    // 盒子后端 18 池（mbox/vbox/abox/xbox，全部 http:6868）
    static var pools: [String] {
        (UserDefaults.standard.string(forKey: "tx_pools") ??
         "38.46.10.2,38.46.10.3,38.46.10.4,38.46.10.5,38.46.10.6,198.44.248.101,198.44.248.102,122.10.20.249,202.95.22.200,202.95.22.201,202.95.22.202,202.95.22.203,202.95.22.204,168.76.70.26,168.76.70.27,168.76.70.28,168.76.70.29,168.76.70.30")
            .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
    }
    static let splashSalt  = { s("splashSalt",  "1f2b2cd0f9503f960c2ad3f0194b4175") }()
    static let respKey     = { s("respKey",     "8992d27bceae2962") }()
    static let respIV      = { s("respIV",      "62233532ac9029c6") }()
    static let ua          = { s("ua",          "Dart/3.12 (dart:io)") }()
    // 糖心 api 实测 UA = Dart 前缀 + 安卓 webview 尾巴（txtest 全量样本）
    static let uaApi       = { s("uaApi", "Dart/3.12 (dart:io) Mozilla/5.0 (Linux; Android 9; NX729J Build/PKQ1.190623.001; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/126.0.0.0 Mobile Safari/537.36") }()

    static let domains: [String] = {
        (UserDefaults.standard.string(forKey: "tx_domains") ??
         "api.0yhxyky2v099lb9.com,w5r.ogrj4sml9o.com,voi.w9xntvyv4y.com,vtd.mjjvv8hckz.com,2uo.37qq1vajex.com,jnd.hkcch70le4.com,k0f.55txli9922.com")
            .split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
    }()
    static let sessionId   = { s("sessionid",   "2bd557a935cc4f889d4a13c689d5051f") }()
    static var salt: String { s("saltCore", "2DCiXDoNmuQrJjxktdLPy5cXcVhoC5pw") + "|" + sessionId + "|" }
    static let deviceId    = { s("deviceId",    "4310ced81499c24b") }()
    static let fingerprint = { s("fingerprint", "45f96859303705101251d93fe9d3adc59bf7d6d768be80860e8695cc40cbb983") }()
    static let version     = { s("version",     "4.79.0") }()
    static let fpVersion   = { s("fpversion",   "3.0.0") }()
    static let sdkVersion  = { s("sdkversion",  "1.4.8") }()
    static let hmacKey     = { s("hmacKey",     "45f6af497734161d") }()
    static let coverKey    = { s("coverKey",    "525202f9149e061d") }()
    static let tokenName   = { s("tokenName",   "token_txvlog") }()
}

// MARK: - viaProxy 会话（海外线：默认配置 = 尊重系统/Clash 代理，绝不绕）
enum TxNet {
    static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 25    // 冷 CloudFront 首打真机实测 15~20s，15 秒闸会掐死活线（v198）
        cfg.timeoutIntervalForResource = 90
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpAdditionalHeaders = ["User-Agent": TxCfg.ua, "Accept-Encoding": "identity"]
        return URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)
    }()
}

// MARK: - 盒子后端（splash 取票）
final class AvboxBox {
    static let shared = AvboxBox()
    private let ud = UserDefaults.standard
    private var poolIdx = 0
    private var dictCache: [String: Any]?
    private var dictAt = Date.distantPast

    func invalidate() {
        dictCache = nil; dictAt = .distantPast
        ud.removeObject(forKey: "txSplashJSON"); ud.removeObject(forKey: "txSplashAt")
    }

    // splash 明文 dict（缓存 24h；池轮换重试，两次全挂才报）
    func splashDict() async throws -> [String: Any] {
        if let c = dictCache, Date().timeIntervalSince(dictAt) < 86_400 { return c }
        if let raw = ud.data(forKey: "txSplashJSON"),
           Date().timeIntervalSince(ud.object(forKey: "txSplashAt") as? Date ?? .distantPast) < 86_400,
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] {
            dictCache = obj; dictAt = Date(); return obj
        }
        let pools = TxCfg.pools
        guard !pools.isEmpty else { throw GError.failed("盒子后端池子空了") }
        var lastErr: Error? = GError.failed("盒子后端无响应")
        for _ in 0..<3 {                    // 三池轮换再判死（v198；池指针跨调用轮转）
            let pool = pools[poolIdx % pools.count]
            poolIdx += 1
            do {
                let obj = try await getJSON(pool, path: "box/api/splash")
                // 验票入库：这池要真带糖心票才算数，没票的池不算成功（继续转池，v199）
                guard AvboxBox.tokenValue(in: obj, TxCfg.tokenName) != nil else {
                    throw GError.failed("池 \(pool) 票单里没有 " + TxCfg.tokenName)
                }
                if let jd = try? JSONSerialization.data(withJSONObject: obj) {
                    ud.set(jd, forKey: "txSplashJSON")
                }
                ud.set(Date(), forKey: "txSplashAt")
                dictCache = obj; dictAt = Date()
                HGTrail.note("tx splash ok pool=" + pool)
                return obj
            } catch {
                lastErr = error
                HGTrail.note("tx splash fail pool=" + pool + " err=" + error.localizedDescription)
                if (error as? URLError)?.code == .cancelled { break }   // 被掐 = 退后台/离页，转池无益（v198）
            }
        }
        if (lastErr as? URLError)?.code == .cancelled {
            throw GError.failed("取票请求被掐断（退后台或离开页面会掐在途请求）——回来再试")
        }
        throw GError.failed("盒子后端取票失败（三池全灭）。真凶多半是你的代理节点不伺候 6868 端口——**把 Clash 关掉进糖心取一次票，取到后代理开回来**（票缓存 24 小时）：\(lastErr?.localizedDescription ?? "")")
    }

    // 票单取票：盒子真实形态是 data.token = [{id,name,token}] 数组（交接单 §3 白纸黑字，
    // v198 真机炸出当天才认账——当初照着字典 shape 写瞎了）；字典形态兼容兜底。
    static func tokenValue(in d: [String: Any], _ name: String) -> String? {
        guard let data = d["data"] as? [String: Any] else { return nil }
        switch data["token"] {
        case let arr as [[String: Any]]:
            for row in arr where row["name"] as? String == name {
                if let t = row["token"] as? String, !t.isEmpty { return t }
            }
        case let m as [String: Any]:
            if let t = m[name] as? String, !t.isEmpty { return t }
        default: break
        }
        return nil
    }

    func token(_ name: String) async throws -> String {
        let d = try await splashDict()
        guard let t = AvboxBox.tokenValue(in: d, name) else {
            invalidate()
            throw GError.failed("后端票单里没有 " + name + "（上游可能换配方了）")
        }
        return t
    }

    // GET 签名 + 响应解密（200/201/202 → base64 → AES-128-CBC → gunzip → json；其它状态 = 错误明文）
    private func getJSON(_ pool: String, path: String, token: String = "") async throws -> [String: Any] {
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        let sign = AvboxCrypto.md5Hex("/" + path + ts + TxCfg.splashSalt)
        var req = URLRequest(url: URL(string: "http://" + pool + ":6868/" + path)!)
        req.setValue(ts, forHTTPHeaderField: "time")
        req.setValue(sign, forHTTPHeaderField: "uuid")
        req.setValue("Dart/3.12 (dart:io)", forHTTPHeaderField: "User-Agent")  // 盒子后端= Dart 系，PC 金标准同款 UA（v198）
        req.timeoutInterval = 12                  // 单池 12 秒封顶：节点掐 6868 怪端口时别烧满会话闸（v198）
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "token") }
        let (data, resp) = try await TxNet.session.data(for: req)
        guard let h = resp as? HTTPURLResponse else { throw GError.failed("后端没回状态码") }
        let text = String(decoding: data, as: UTF8.self)
        var plain = Data()
        if h.statusCode == 200 || h.statusCode == 201 || h.statusCode == 202 {
            let b64 = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines),
                           options: [.ignoreUnknownCharacters])
            let dec = b64.flatMap { AvboxCrypto.aesCBC(key: Data(TxCfg.respKey.utf8),
                                                       iv: Data(TxCfg.respIV.utf8), data: $0, decrypt: true) }
            let gun = dec.flatMap { AvboxCrypto.gunzip($0) }
            plain = gun ?? dec ?? data       // 解密链哪环断了就照明文兜底
        } else {
            HGTrail.note("tx splash http=" + String(h.statusCode) + " body=" + String(text.prefix(120)))
            throw GError.failed("后端 HTTP \(h.statusCode)：\(String(text.prefix(80)))")
        }
        guard let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw GError.failed("后端回的不是 json（多半是节点不伺候 6868 端口、半路塞了张网页）：\(String(text.prefix(60)))")
        }
        if let code = obj["code"] as? Int, code != 200 {
            throw GError.failed("后端 code=\(code)：\(obj["msg"] as? String ?? "")")
        }
        return obj
    }
}

// MARK: - 糖心 API 模型（服务器清一色回字符串，类型照样本钉死，多余字段自动忽略）
struct TxTag: Codable { let id: String?; let name: String? }
struct TxUserLite: Codable { let id: String?; let nickname: String?; let username: String?; let headico: String? }
struct TxItem: Codable, Identifiable, Hashable {
    let id: String
    let name: String?
    let type: String?
    let img: String?
    let pay_type: String?
    let money: String?
    let click: String?
    let love: String?
    let duration: String?
    let width: String?
    let height: String?
    let icon_color: String?
    var over18 = false   // 运行时标记：来自板块（服务器不给）
    // 显式钉 CodingKeys 把 over18 挡在外：服务器不发这键，
    // 若进合成解码器会因 keyNotFound 把所有条目一网打尽
    enum CodingKeys: String, CodingKey {
        case id, name, type, img, pay_type, money, click, love, duration, width, height, icon_color
    }
}
struct TxBlock: Decodable {
    let id: String
    let name: String?
    let type: String?
    var items: [TxItem]?   // var：应用层过滤纯图板块要就地改写
    enum CodingKeys: String, CodingKey { case id, name, type, items }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let s = try? c.decode(String.self, forKey: .id) { id = s }
        else if let i = try? c.decode(Int.self, forKey: .id) { id = String(i) }
        else { id = "" }
        name = try? c.decode(String.self, forKey: .name)
        type = try? c.decode(String.self, forKey: .type)
        items = try? c.decode([TxItem].self, forKey: .items)
    }
}
struct TxSearchResp: Codable {
    let data: [TxItem]?
    let total: String?
    let current_page: String?
    let last_page: String?
}
struct TxFreePlay: Codable { let limit: String?; let total: String?; let remain: String? }
struct TxPlayLink: Codable { let code: String?; let name: String?; let m3u8_url: String?; let hevc_url: String? }
struct TxDetail: Codable {
    let id: String
    let name: String?
    let img: String?
    let description: String?
    let duration: String?
    let width: String?
    let height: String?
    let click: String?
    let love: String?
    let score: String?
    let pay_type: String?
    let money: String?
    let cat_name: String?
    let tags: [TxTag]?
    let actors: [TxUserLite]?
    let user: TxUserLite?
    let free_play: TxFreePlay?
    let play_links: [TxPlayLink]?
}

// 糖心业务层错误（带 errorCode，上层据此判是否烧源熔断）
struct TxApiError: Error {
    let code: String
    let msg: String
    var localizedDescription: String {
        switch code {
        case "2002": return "糖心不认这张票（配额用尽或身份过期）：刷新后端再试，仍死就等上游换票"
        case "4002": return "这个板块不存在（上游可能下架了）"
        default:     return "糖心报错 " + code + "：" + msg
        }
    }
    var isAuth: Bool { code == "2002" }
}

// MARK: - 糖心 API 客户端
final class AvboxTxVlog {
    static let shared = AvboxTxVlog()
    private let ud = UserDefaults.standard

    private var cachedBase: String?
    private var baseCheckedAt = Date.distantPast

    func invalidateBase() { cachedBase = nil; ud.removeObject(forKey: "txBaseVlog") }

    // 择路：ping 通的第一个域进缓存；缓存超 6h 重择
    func base(force: Bool = false) async throws -> String {
        let ttl: TimeInterval = 6 * 3600
        if !force, let b = cachedBase ?? ud.string(forKey: "txBaseVlog"),
           Date().timeIntervalSince(baseCheckedAt) < ttl {
            cachedBase = b; return b
        }
        for dom in TxCfg.domains {
            do {
                if try await ping(dom) {
                    cachedBase = dom; baseCheckedAt = Date()
                    ud.set(dom, forKey: "txBaseVlog")
                    HGTrail.note("tx base picked " + dom)
                    return dom
                }
            } catch { continue }
        }
        throw GError.failed("糖心七个域都不开门（上游换配方或线路不通）：换个代理节点再试")
    }

    private func ping(_ dom: String) async throws -> Bool {
        let obj = try await rawSend(dom, path: "txapi/ping", biz: [:], token: nil)
        return obj["status"] as? String == "y"
    }

    // 业务调用：token 自动取票；域名级失败自动重择路一次
    func call(_ path: String, _ biz: [String: Any], token: Bool) async throws -> [String: Any] {
        var tk: String? = nil
        if token { tk = try await AvboxBox.shared.token(TxCfg.tokenName) }
        var b = try await base()
        var lastErr: Error?
        for attempt in 0..<3 {
            do { return try await rawSend(b, path: path, biz: biz, token: tk) }
            catch let e as TxApiError { throw e }               // 业务错误不重试（服务器说了算）
            catch {
                lastErr = error
                HGTrail.note("tx call fail " + path + " try=" + String(attempt) + " " + error.localizedDescription)
                if (error as? URLError)?.code == .cancelled {    // 离页/退后台掐在途：重试三连全白烧（v198 遗嘱案）
                    HGTrail.note("tx call cut " + path)
                    break
                }
                if attempt == 0 {                                 // 首败：域名可能凉了，重择一次
                    invalidateBase()
                    b = (try? await base(force: true)) ?? b
                } else {
                    try? await Task.sleep(nanoseconds: UInt64(1200 + 800 * attempt) * 1_000_000)  // 退避
                }
            }
        }
        if (lastErr as? URLError)?.code == .cancelled {
            throw GError.failed("请求被掐断（退后台或离开页面会掐在途请求）——回来下拉即重试")
        }
        throw GError.failed("糖心这次没谈拢：" + (lastErr?.localizedDescription ?? "线路抖动") + "，稍后再试")
    }

    // 一次完整收发：组体加密签名 → POST → 用本请求 reqUid 派生 key → 解密解 gzip
    private func rawSend(_ dom: String, path: String, biz: [String: Any], token: String?) async throws -> [String: Any] {
        let reqUid = UUID().uuidString                     // 带连字符，每请求新造
        let ts = String(Int(Date().timeIntervalSince1970)) // 糖心的 ts 是【秒】(盒子后端是毫秒，别记混)
        let uri = dom + "/" + path
        let sign = AvboxCrypto.md5Hex(TxCfg.salt + reqUid + "|" + ts + "|" + uri) + "_" + ts

        let wrapper: [String: Any] = ["token": token ?? "", "deviceId": TxCfg.deviceId, "data": biz]
        let json = try JSONSerialization.data(withJSONObject: wrapper, options: [.sortedKeys])
        let gz = AvboxCrypto.gzip(json)
        let uidHex = reqUid.replacingOccurrences(of: "-", with: "").lowercased()
        let uid16 = Data(AvboxCrypto.hexToBytes(String(uidHex.prefix(32))))
        let key = AvboxCrypto.hmacSHA256(key: Data(TxCfg.hmacKey.utf8), msg: uid16)
        let iv = AvboxCrypto.rand16()
        guard let ct = AvboxCrypto.aesCBC(key: key, iv: iv, data: gz, decrypt: false) else {
            throw GError.failed("糖心体加密失败")
        }
        var req = URLRequest(url: URL(string: "https://" + uri)!)
        req.httpMethod = "POST"
        req.httpBody = iv + ct                               // 二进制直发，不是 base64
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(reqUid, forHTTPHeaderField: "reqUid")
        req.setValue(reqUid, forHTTPHeaderField: "requestid")
        req.setValue(ts, forHTTPHeaderField: "time")
        req.setValue("Android", forHTTPHeaderField: "systemname")
        req.setValue("nubia", forHTTPHeaderField: "devicebrand")
        req.setValue("9", forHTTPHeaderField: "systemversion")
        req.setValue("NX729J", forHTTPHeaderField: "devicemodel")
        req.setValue("android", forHTTPHeaderField: "devicetype")
        req.setValue(TxCfg.fingerprint, forHTTPHeaderField: "devicefingerprint")
        req.setValue(TxCfg.version, forHTTPHeaderField: "version")
        req.setValue(TxCfg.fpVersion, forHTTPHeaderField: "fpversion")
        req.setValue(TxCfg.sdkVersion, forHTTPHeaderField: "sdkversion")
        req.setValue(TxCfg.sessionId, forHTTPHeaderField: "sessionid")
        req.setValue(sign, forHTTPHeaderField: "sign")
        req.setValue(TxCfg.uaApi, forHTTPHeaderField: "User-Agent")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

        let (data, resp) = try await TxNet.session.data(for: req)
        guard let h = resp as? HTTPURLResponse else { throw GError.failed("糖心没回状态码") }
        guard (200...299).contains(h.statusCode) else {
            HGTrail.note("tx http=" + String(h.statusCode) + " " + path + " body=" + String(String(decoding: data, as: UTF8.self).prefix(100)))
            throw GError.http(h.statusCode)
        }
        // 解密钥匙就用本请求的 reqUid（PC 实锤：响应头那族 uid 是装饰不是钥匙）
        let rHex = reqUid.replacingOccurrences(of: "-", with: "").lowercased()
        let rKey = AvboxCrypto.hmacSHA256(key: Data(TxCfg.hmacKey.utf8),
                                          msg: Data(AvboxCrypto.hexToBytes(String(rHex.prefix(32)))))
        guard data.count > 16,
              let plain1 = AvboxCrypto.aesCBC(key: rKey, iv: data.subdata(in: 0..<16),
                                              data: data.subdata(in: 16..<data.count), decrypt: true),
              let plain = AvboxCrypto.gunzip(plain1),
              let obj = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            HGTrail.note("tx resp undecryptable " + path + " len=" + String(data.count))
            throw GError.failed("糖心的回包拆不开（配方可能换了）")
        }
        let status = obj["status"] as? String ?? ""
        if status != "y" {
            let code = (obj["errorCode"] as? String) ?? (obj["errorCode"] as? Int).map { String($0) } ?? "?"
            let msg = obj["error"] as? String ?? obj["msg"] as? String ?? ""
            HGTrail.note("tx biz fail " + path + " code=" + code + " msg=" + String(msg.prefix(80)))
            throw TxApiError(code: code, msg: msg)
        }
        return obj
    }

    // ---- 业务接口 ----
    // navBlock 实测带空参数回 4002、空票不回 2002（参数校验在前）——照交接单免票走，实锤了再加票
    func navBlock(page: Int) async throws -> [TxBlock] {
        let obj = try await call("txapi/movie/navBlock", ["id": 1, "page": page], token: false)
        // data 可能是 [blocks] 直筒，也可能是 {"blocks":[...]} 之类外套
        let d = obj["data"]
        if let arr = d as? [[String: Any]] { return decodeBlocks(arr) }
        if let dd = d as? [String: Any] {
            for k in ["blocks", "list", "data", "items"] {
                if let arr = dd[k] as? [[String: Any]] { return decodeBlocks(arr) }
            }
        }
        HGTrail.note("tx navBlock shape unknown keys=" + ((d as? [String: Any]).map { $0.keys.sorted().joined(separator: ",") } ?? ""))
        return []
    }
    private func decodeBlocks(_ arr: [[String: Any]]) -> [TxBlock] {
        (try? JSONSerialization.data(withJSONObject: arr)).flatMap {
            try? JSONDecoder().decode([TxBlock].self, from: $0)
        } ?? []
    }

    func search(_ q: String, page: Int) async throws -> TxSearchResp {
        let obj = try await call("txapi/search/movie", ["search": q, "page": page], token: true)
        guard let d = obj["data"],
              let jd = try? JSONSerialization.data(withJSONObject: d),
              let r = try? JSONDecoder().decode(TxSearchResp.self, from: jd) else {
            throw GError.failed("糖心搜索结果读不出（结构可能换了）")
        }
        return r
    }

    func detail(_ id: String) async throws -> TxDetail {
        let obj = try await call("txapi/movie/detail", ["id": id, "lid": "", "referer": NSNull()], token: true)
        guard let d = obj["data"],
              let jd = try? JSONSerialization.data(withJSONObject: d),
              let r = try? JSONDecoder().decode(TxDetail.self, from: jd) else {
            throw GError.failed("糖心详情读不出（结构可能换了）")
        }
        return r
    }

    // m3u8 相对路径拼当前域（hash 每次 detail 现 mint，现取现用）
    func m3u8URL(_ link: TxPlayLink, base: String) -> String? {
        guard let u = link.m3u8_url, !u.isEmpty else { return nil }
        if u.contains("://") { return u }
        return "https://" + base + (u.hasPrefix("/") ? u : "/" + u)
    }
}

// MARK: - 封面（.bnc = AES-128-ECB+PKCS7 → JPEG；失败退明文）
enum TxCover {
    static func decode(_ raw: Data) -> Data? {
        if raw.count > 3, raw[0] == 0xFF, raw[1] == 0xD8 { return raw }
        if let p = AvboxCrypto.aesECB(key: Data(TxCfg.coverKey.utf8), data: raw, decrypt: true),
           p.count > 3, p[0] == 0xFF, p[1] == 0xD8 { return p }
        return nil
    }
}

// 缩图内存缓存（url → UIImage），糖心列表页反复滚动不重复解密
final class TxThumbCache {
    static let shared = TxThumbCache()
    private let cache = NSCache<NSString, UIImage>()
    init() { cache.countLimit = 300 }
    func get(_ url: String) -> UIImage? { cache.object(forKey: url as NSString) }
    func put(_ url: String, _ img: UIImage) { cache.setObject(img, forKey: url as NSString) }
}
