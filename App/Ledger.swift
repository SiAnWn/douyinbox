import Foundation

// MARK: - 盒账本 (v1.10.186 改判大案)
// 病历翻案: 账本从来没丢(defaults 与文件双活, 文件里躺着 1083 条进度=尸骨堆积明证)——
// 丢的是"对上号": iOS 每次重装给沙盒 Application/<UUID> 换门牌, 账本钥匙是全路径,
// 每装一版钥匙全换新, 旧账集体变孤儿。根治三件套:
// ① 钥匙统一去门牌化(存 Documents/ 之后的相对路径, 重装随便换)
// ② 开机自动复活: 旧绝对路径账归一化并表去重压缩(用户资产原样回魂, 账本顺带减肥)
// ③ 每次记账同步落盘(不等防抖班车) + UserDefaults 影子双领地 + 设置页体检行
enum Ledger {
    private static let lock = NSRecursiveLock()   // v1.10.205: 必须可重入——get/put/decoded 持锁调 ensureLoaded, migrated/shadowHit 时 writeNowThreadSafe 同线程二次 lock, 旧 NSLock 当场死锁(开机僵死)
    private static var mem: [String: Data]?
    private static var decodedCache: [String: Any] = [:]
    private static var flushGen = 0
    private static var scheduled = false
    static var diag = "未扫描"
    // v186c 诊断留痕解耦: 主 App 开机挂 HGTrail.note(扩展编译单元没有 HongguoLift, 直连编不过)
    static var trailLog: ((String) -> Void)?

    // v1.10.189 账本住 App Support(系统隐藏区): 文件App 里只见四大内容夹
    static var fileURL: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DouyinBox", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("box_ledger.json")
    }
    // Documents 根的老账本文件一见即搬(幂等: 搬过就没得搬)
    private static func carryOldFile() {
        let old = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("box_ledger.json")
        guard FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try? FileManager.default.moveItem(at: old, to: fileURL)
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
        carryOldFile()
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
    // MARK: v1.10.189 大扫除: 文件柜归四夹(抖音视频/红果短剧/图集/抖音音频; 私密不动)
    // 幂等逐件判迁; 账本钥匙与已下账 rel 同步改写 —— 物理书和账本书签一起搬, 永不断号
    static func migrateLayout() {
        let fm = FileManager.default
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let vidExt: Set<String> = ["mp4", "mov", "m4v", "ts", "tsv", "video"]
        let audExt: Set<String> = ["m4a", "mp3", "aac", "wav", "m4b", "flac"]
        func dir(_ n: String) -> URL { docs.appendingPathComponent(n, isDirectory: true) }
        func ensure(_ n: String) -> URL { let d = dir(n); try? fm.createDirectory(at: d, withIntermediateDirectories: true); return d }
        func mergeMoveDir(_ src: URL, _ dest: URL) {
            let subs = (try? fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for s2 in subs {
                let d2 = dest.appendingPathComponent(s2.lastPathComponent)
                if fm.fileExists(atPath: d2.path) { continue }
                try? fm.moveItem(at: s2, to: d2)
            }
            try? fm.removeItem(at: src)
        }
        func moveDir(_ src: URL, _ dest: URL) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &isDir), isDir.boolValue else { return }
            if !fm.fileExists(atPath: dest.path) {
                do { try fm.moveItem(at: src, to: dest) } catch { mergeMoveDir(src, dest) }
            } else { mergeMoveDir(src, dest) }
        }
        let imgRoot = ensure("图集"); let vRoot = ensure("抖音视频"); let aRoot = ensure("抖音音频")
        // 1) 大柜改名/并柜
        moveDir(dir("短剧"), dir("红果短剧"))
        moveDir(dir("画廊"), imgRoot)
        // 2) 根散"图集_*"相册归柜
        let rootSubs = (try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for s2 in rootSubs where s2.lastPathComponent.hasPrefix("图集_") {
            let d2 = imgRoot.appendingPathComponent(s2.lastPathComponent)
            if !fm.fileExists(atPath: d2.path) { try? fm.moveItem(at: s2, to: d2) }
        }
        // 3) 根散件上架
        for f in rootSubs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: f.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let ext = f.pathExtension.lowercased()
            let dest: URL? = vidExt.contains(ext) ? vRoot.appendingPathComponent(f.lastPathComponent)
                           : audExt.contains(ext) ? aRoot.appendingPathComponent(f.lastPathComponent) : nil
            guard let dd = dest, !fm.fileExists(atPath: dd.path) else { continue }
            try? fm.moveItem(at: f, to: dd)
        }
        // 4) 柜内散音频归堆(红果短剧/抖音视频 两层深; 私密语义自持不动)
        for base in ["红果短剧", "抖音视频"] {
            let subs = (try? fm.contentsOfDirectory(at: dir(base), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for s2 in subs {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: s2.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let inner = (try? fm.contentsOfDirectory(at: s2, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                for x in inner where audExt.contains(x.pathExtension.lowercased()) {
                    let d2 = aRoot.appendingPathComponent(x.lastPathComponent)
                    if !fm.fileExists(atPath: d2.path) { try? fm.moveItem(at: x, to: d2) }
                }
            }
        }
        // 5) 账本书签同步改写
        rewriteLayoutKeys()
        // 6) v193 驱逐搬空后的旧门牌鬼城(含 v189~192 期间下载误造的 短剧/ 新空壳)
        for ghost in ["短剧", "画廊"] {
            let g = dir(ghost)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: g.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let left = (try? fm.contentsOfDirectory(at: g, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            if left.isEmpty { try? fm.removeItem(at: g) }
        }
        Ledger.trailLog?("layout swept")
    }

    // 相对路径钥匙映射(只认已定柜门; 未知多段路径原样过 = 物理也没动 = 书签不假搬)
    static func relMap(_ rel: String) -> String {
        for keep in ["红果短剧/", "抖音视频/", "图集/", "抖音音频/", "私密/"] where rel.hasPrefix(keep) { return rel }
        let name = (rel as NSString).lastPathComponent
        let audExt: Set<String> = ["m4a", "mp3", "aac", "wav", "m4b", "flac"]
        if rel.hasPrefix("短剧/") {
            if audExt.contains(name.lowercased()) { return "抖音音频/" + name }
            return "红果短剧/" + String(rel.dropFirst("短剧/".count))
        }
        if rel.hasPrefix("画廊/") { return "图集/" + String(rel.dropFirst("画廊/".count)) }
        if rel.hasPrefix("图集_") { return "图集/" + rel }
        if !rel.contains("/") {
            if audExt.contains(name.lowercased()) { return "抖音音频/" + name }
            return "抖音视频/" + rel
        }
        return rel
    }

    private static func rewriteLayoutKeys() {
        func fixNum(_ key: String) {
            let raw = decoded(key, [String: Double].self) ?? [:]
            var m = [String: Double](); var dirty = false
            for (k, v) in raw {
                let nk = relMap(k); if nk != k { dirty = true }
                if let old = m[nk] { m[nk] = max(old, v) } else { m[nk] = v }
            }
            if dirty { putMap(key, m) }
        }
        fixNum("prog"); fixNum("progF"); fixNum("watch")
        let tags = decoded("videoTags", [String: [String]].self) ?? [:]
        if !tags.isEmpty {
            var m: [String: Set<String>] = [:]; var dirty = false
            for (k, v) in tags {
                let nk = relMap(k); if nk != k { dirty = true }
                m[nk, default: []].formUnion(v)
            }
            if dirty { putMap("videoTags", m.mapValues { Array($0).sorted() }) }
        }
        let fav = decoded("favorites", [String].self) ?? []
        if !fav.isEmpty {
            let n = Set(fav.map(relMap))
            if n != Set(fav) { putMap("favorites", Array(n).sorted()) }
        }
        let dm = decoded("downloadedMap", [String: String].self) ?? [:]
        if !dm.isEmpty {
            var m = [String: String](); var dirty = false
            for (k, v) in dm { let nv = relMap(v); m[k] = nv; if nv != v { dirty = true } }
            if dirty { putMap("downloadedMap", m) }
        }
        let mx = decoded("mixdl", [String: [String: String]].self) ?? [:]
        if !mx.isEmpty {
            var m = [String: [String: String]](); var dirty = false
            for (k, inner) in mx {
                var mm = [String: String]()
                for (ek, ev) in inner { let nv = relMap(ev); mm[ek] = nv; if nv != ev { dirty = true } }
                m[k] = mm
            }
            if dirty { putMap("mixdl", m) }
        }
        invalidateCaches()
    }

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
