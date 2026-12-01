import Foundation

// MARK: - 盒账本 (v1.10.184 迁账大案)
// 病根: LCSign 重签覆盖安装会把 UserDefaults 整箱蒸发(观看进度/收藏/标签/最近观看/
// 追更订阅/书签/已下账 全灭), 而视频文件领地却安然无恙 —— 说明文件活着、defaults 死。
// 药方: 所有"资产账本"搬进 Documents/box_ledger.json —— 跟视频同一块安全领地,
// 覆盖装版本动不到它。UserDefaults 只留作 v184 首启的一次性移民通道。
// 开关类偏好(libSort/islandOn 等)丢了自动回默认, 不值搬家。
enum Ledger {
    private static let lock = NSLock()
    private static var mem: [String: Data]?
    private static var decodedCache: [String: Any] = [:]
    private static var flushGen = 0
    private static var scheduled = false

    private static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("box_ledger.json")
    }

    // 一次性移民: 旧容器(v184 之前的同装)里 UserDefaults 还活着时把账捞进文件
    private static func migrate(_ m: inout [String: Data]) -> Bool {
        let ud = UserDefaults.standard
        let allKeys = ud.dictionaryRepresentation().keys
        var changed = false

        // 逐键进度 → map 账
        if m["prog"] == nil || m["progF"] == nil {
            var prog = [String: Double](); var progF = [String: Double]()
            for k in allKeys where k.hasPrefix("prog_") || k.hasPrefix("progF_") {
                guard let n = ud.object(forKey: k) as? NSNumber else { continue }
                if k.hasPrefix("progF_") { progF[String(k.dropFirst(6))] = n.doubleValue }
                else { prog[String(k.dropFirst(5))] = n.doubleValue }
            }
            if m["prog"] == nil, !prog.isEmpty { m["prog"] = try? JSONEncoder().encode(prog); changed = true }
            if m["progF"] == nil, !progF.isEmpty { m["progF"] = try? JSONEncoder().encode(progF); changed = true }
        }
        if m["watch"] == nil, let d = ud.object(forKey: "lastWatchMap"),
           JSONSerialization.isValidJSONObject(d),
           let j = try? JSONSerialization.data(withJSONObject: d) {
            m["watch"] = j; changed = true
        }
        // 单键账(值本就是 plist 结构或 Data)
        let direct: [(String, String)] = [
            ("favorites", "favorites"), ("videoTags", "videoTags"), ("tagRegistryV1", "tagRegistryV1"),
            ("mixSubsV1", "mixSubsV1"), ("boxBookmarksV1", "boxBookmarksV1"), ("downloadedMap", "downloadedMap"),
        ]
        for pair in direct where m[pair.1] == nil {
            guard let o = ud.object(forKey: pair.0) else { continue }
            if let data = o as? Data { m[pair.1] = data; changed = true }
            else if JSONSerialization.isValidJSONObject(o),
                    let j = try? JSONSerialization.data(withJSONObject: o) { m[pair.1] = j; changed = true }
        }
        // 每 mix 已下账归并
        if m["mixdl"] == nil {
            var all = [String: [String: String]]()
            for k in allKeys where k.hasPrefix("mixdl_") {
                if let d = ud.dictionary(forKey: k) as? [String: String] { all[String(k.dropFirst(6))] = d }
            }
            if !all.isEmpty { m["mixdl"] = try? JSONEncoder().encode(all); changed = true }
        }
        // 引擎手填 key(重装要用户重输很烦)
        if m["apiKeys"] == nil {
            var ks = [String: String]()
            if let s = ud.string(forKey: "svApiKey") { ks["svApiKey"] = s }
            if let s = ud.string(forKey: "ifphpApiKey") { ks["ifphpApiKey"] = s }
            if !ks.isEmpty { m["apiKeys"] = try? JSONEncoder().encode(ks); changed = true }
        }
        return changed
    }

    private static func ensureLoaded() {
        if mem != nil { return }
        var m = [String: Data]()
        if let d = try? Data(contentsOf: fileURL) {
            m = (try? JSONDecoder().decode([String: Data].self, from: d)) ?? [:]
        }
        let migrated = migrate(&m)
        mem = m
        if migrated { writeNow() }   // 移民当刻落盘, 不给二次蒸发留窗口
    }

    private static func writeNow() {
        // 调用方持锁或已确保 mem 就绪; 这里只负责序列化+原子落盘
        let snap = mem ?? [:]
        guard let out = try? JSONEncoder().encode(snap) else { return }
        let tmp = fileURL.appendingPathExtension("tmp")
        try? out.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        do { try FileManager.default.moveItem(at: tmp, to: fileURL) }
        catch { try? out.write(to: fileURL, options: .atomic) }   // 首启或移动失败: 直写兜底
    }

    private static func scheduleFlush() {
        flushGen += 1
        let myGen = flushGen
        if scheduled { return }   // 已有班车: 2 秒后统一落盘(高频进度写不逐次 IO)
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            lock.lock(); scheduled = false
            if flushGen == myGen {
                let snap = mem
                lock.unlock()
                _ = snap
                writeNowThreadSafe()
            } else {
                lock.unlock()
                scheduleFlush()   // 又有新账: 续一班
            }
        }
    }

    private static func writeNowThreadSafe() {
        lock.lock()
        let snap = mem
        lock.unlock()
        guard let snap = snap, let out = try? JSONEncoder().encode(snap) else { return }
        let tmp = fileURL.appendingPathExtension("tmp")
        try? out.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        do { try FileManager.default.moveItem(at: tmp, to: fileURL) }
        catch { try? out.write(to: fileURL, options: .atomic) }
    }

    // 回主界面/退后台/将挂起: 立刻落盘
    static func flushNow() {
        DispatchQueue.main.async {
            lock.lock()
            let snap = mem
            lock.unlock()
            guard snap != nil else { return }
            writeNowThreadSafe()
        }
    }

    // MARK: 对外账本接口
    static func get(_ key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        ensureLoaded()
        return mem?[key]
    }

    static func put(_ key: String, _ data: Data) {
        lock.lock()
        ensureLoaded()
        mem?[key] = data
        decodedCache[key] = nil
        lock.unlock()
        scheduleFlush()
    }

    static func decoded<T: Decodable>(_ key: String, _ t: T.Type) -> T? {
        lock.lock(); defer { lock.unlock() }
        ensureLoaded()
        if let v = decodedCache[key] as? T { return v }
        guard let d = mem?[key], let v = try? JSONDecoder().decode(t, from: d) else { return nil }
        decodedCache[key] = v
        return v
    }

    static func putMap<T: Encodable>(_ key: String, _ map: T) {
        guard let d = try? JSONEncoder().encode(map) else { return }
        put(key, d)
    }

    // 引擎手填 key 专用小账
    static func keyValue(_ name: String) -> String? {
        decoded("apiKeys", [String: String].self)?[name]
    }
    static func setKeyValue(_ name: String, _ value: String) {
        var ks = decoded("apiKeys", [String: String].self) ?? [:]
        ks[name] = value
        putMap("apiKeys", ks)
    }
}
