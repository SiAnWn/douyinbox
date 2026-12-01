import Foundation

// MARK: - 盒账本 (v1.10.186 改判大案)
// 病历翻案: 账本从来没丢(defaults 与文件双活, 文件里躺着 1083 条进度=尸骨堆积明证)——
// 丢的是"对上号": iOS 每次重装给沙盒 Application/<UUID> 换门牌, 账本钥匙是全路径,
// 每装一版钥匙全换新, 旧账集体变孤儿。根治三件套:
// ① 钥匙统一去门牌化(存 Documents/ 之后的相对路径, 重装随便换)
// ② 开机自动复活: 旧绝对路径账归一化并表去重压缩(用户资产原样回魂, 账本顺带减肥)
// ③ 每次记账同步落盘(不等防抖班车) + UserDefaults 影子双领地 + 设置页体检行
enum Ledger {
    private static let lock = NSLock()
    private static var mem: [String: Data]?
    private static var decodedCache: [String: Any] = [:]
    private static var flushGen = 0
    private static var scheduled = false
    static var diag = "未扫描"
    // v186c 诊断留痕解耦: 主 App 开机挂 HGTrail.note(扩展编译单元没有 HongguoLift, 直连编不过)
    static var trailLog: ((String) -> Void)?

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("box_ledger.json")
    }

    // 去门牌钥匙: /private/var/.../Application/<UUID>/Documents/xxx -> xxx
    static func normID(_ id: String) -> String {
        if let r = id.range(of: "/Documents/") { return String(id[r.upperBound...]) }
        return id
    }

    // 一次性移民: 旧容器里 UserDefaults 散账捞进文件账(v184 机制保留)
    private static func migrate(_ m: inout [String: Data]) -> Bool {
        let ud = UserDefaults.standard
        let allKeys = ud.dictionaryRepresentation().keys
        var changed = false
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
        if m["mixdl"] == nil {
            var all = [String: [String: String]]()
            for k in allKeys where k.hasPrefix("mixdl_") {
                if let d = ud.dictionary(forKey: k) as? [String: String] { all[String(k.dropFirst(6))] = d }
            }
            if !all.isEmpty { m["mixdl"] = try? JSONEncoder().encode(all); changed = true }
        }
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
        // 影子兜底: 文件缺的槽从 UserDefaults 影子键捡回(双领地互为镜像, 谁活着都能开机)
        var shadowHit = false
        for slot in ["prog", "progF", "watch", "favorites", "videoTags", "tagRegistryV1",
                     "mixSubsV1", "boxBookmarksV1", "downloadedMap", "mixdl", "apiKeys"]
        where m[slot] == nil {
            if let d = UserDefaults.standard.data(forKey: "led_" + slot) { m[slot] = d; shadowHit = true }
        }
        mem = m
        if migrated || shadowHit { writeNowThreadSafe() }
    }

    private static func scheduleFlush() {
        flushGen += 1
        let myGen = flushGen
        if scheduled { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            lock.lock(); scheduled = false
            if flushGen == myGen {
                lock.unlock()
                writeNowThreadSafe()
            } else {
                lock.unlock()
                scheduleFlush()
            }
        }
    }

    private static func writeNowThreadSafe() {
        lock.lock()
        let snap = mem
        lock.unlock()
        guard let snap = snap, let out = try? JSONEncoder().encode(snap) else { return }
        let file = fileURL
        let tmp = file.appendingPathExtension("tmp")
        var err: Error?
        try? out.write(to: tmp, options: .atomic)
        if FileManager.default.fileExists(atPath: file.path) {
            do { try FileManager.default.removeItem(at: file) } catch { err = error }
        }
        if err == nil {
            do { try FileManager.default.moveItem(at: tmp, to: file) }
            catch { try? out.write(to: file, options: .atomic) }
        } else {
            try? out.write(to: file, options: .atomic)
        }
        // 体检留痕(成/败都记, HGTrail 里可查)
        let sz = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? -1
        Ledger.trailLog?(sz >= 0 ? "ledger flush ok \(sz)B slots=\(snap.count)"
                                 : "ledger flush FAIL size=\(sz) out=\(out.count)")
    }

    static func flushNow() {
        lock.lock()
        let snap = mem
        lock.unlock()
        guard snap != nil else { return }
        writeNowThreadSafe()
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
        UserDefaults.standard.set(data, forKey: "led_" + key)   // 影子双领地
        writeNowThreadSafe()   // v186 同步落盘, 不给挂起/替换留蒸发窗
        scheduleFlush()        // 班车仍作兜底(合并连写省 IO)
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

    static func keyValue(_ name: String) -> String? {
        decoded("apiKeys", [String: String].self)?[name]
    }
    static func setKeyValue(_ name: String, _ value: String) {
        var ks = decoded("apiKeys", [String: String].self) ?? [:]
        ks[name] = value
        putMap("apiKeys", ks)
    }

    // MARK: v1.10.186 旧账复活: UUID 全路径钥匙 -> Documents 相对钥匙, 并表去重
    // 开机主线程调一次(读方各自也归一, 双保险; 这里负责回写清理+体检上报)
    static func reviveAll() {
        func mergeNum(_ key: String) {
            let raw = decoded(key, [String: Double].self) ?? [:]
            guard !raw.isEmpty else { return }
            var m = [String: Double](); var dirty = false
            for (k, v) in raw {
                let nk = normID(k)
                if nk != k { dirty = true }
                if let old = m[nk] { m[nk] = max(old, v) } else { m[nk] = v }
            }
            if dirty { putMap(key, m) }
        }
        mergeNum("prog"); mergeNum("progF"); mergeNum("watch")
        // 标签并表
        let tagsRaw = decoded("videoTags", [String: [String]].self) ?? [:]
        if !tagsRaw.isEmpty {
            var m: [String: Set<String>] = [:]; var dirty = false
            for (k, v) in tagsRaw {
                let nk = normID(k)
                if nk != k { dirty = true }
                m[nk, default: []].formUnion(v)
            }
            if dirty { putMap("videoTags", m.mapValues { Array($0).sorted() }) }
        }
        // 收藏并表
        let favRaw = decoded("favorites", [String].self) ?? []
        if !favRaw.isEmpty {
            let n = Set(favRaw.map(normID))
            if n != Set(favRaw) { putMap("favorites", Array(n).sorted()) }
        }
        invalidateCaches()
        bootReport()
    }

    private static func invalidateCaches() {
        lock.lock()
        decodedCache = [:]
        lock.unlock()
    }

    // 体检: 账本大小/槽数/最后落盘时间 -> 设置页 + HGTrail
    static func bootReport() {
        Task.detached(priority: .utility) {
            let file = fileURL
            let att = try? FileManager.default.attributesOfItem(atPath: file.path)
            let sz = att?[.size] as? Int ?? -1
            let mod = att?[.modificationDate] as? Date
            var slots = "?"
            if let d = try? Data(contentsOf: file),
               let m = try? JSONDecoder().decode([String: Data].self, from: d) { slots = "\(m.count)" }
            let stamp = mod.map { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: $0) } ?? "?"
            let line = "文件 \(max(sz, 0) / 1024)KB · \(slots) 类账 · 上次落盘 \(stamp)"
            diag = line
            Ledger.trailLog?("ledger boot " + line)
        }
    }
}
