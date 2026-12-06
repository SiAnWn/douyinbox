import Foundation
import AVFoundation
import UIKit
import UniformTypeIdentifiers
import CryptoKit
import SwiftUI   // v174b: EmptyArt 组件入驻此文件, View/VStack 都得认户口

struct VideoItem: Identifiable, Hashable {
    let id: String
    let url: URL
    let title: String
    let modDate: Date
    let size: Int
    var isAudio = false
    static func == (l: VideoItem, r: VideoItem) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

struct Series: Identifiable, Hashable {
    let id: String      // 文件夹路径
    let name: String    // 文件夹名（剧名/合集名）
    let count: Int
    let url: URL
    let cover: URL?
}

struct AlbumItem: Identifiable, Hashable {
    let id: String          // 文件夹路径
    let title: String       // 去前缀后的名字
    let count: Int
    let cover: URL?         // 首图
    let modDate: Date
    let url: URL
    static func == (l: AlbumItem, r: AlbumItem) -> Bool { l.id == r.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum ImgKinds {
    static let exts = ["jpg", "jpeg", "png", "webp", "heic", "gif", "bmp"]
    static let prefixes = ["图集_"]     // 库根下图集文件夹识别前缀
    static func isImage(_ u: URL) -> Bool { exts.contains(u.pathExtension.lowercased()) }
}

enum Library {
    static func root() -> URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    // 子文件夹（短剧 / 私密），不存在则创建
    static func sub(_ name: String) -> URL {
        let d = root().appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static let keys: [URLResourceKey] = [
        .contentModificationDateKey, .fileSizeKey, .isRegularFileKey, .contentTypeKey
    ]

    static func scan(in dir: URL) -> [VideoItem] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        var items: [VideoItem] = []
        for u in urls {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let ext = u.pathExtension.lowercased()
            let audExt = ["m4a", "mp3", "aac", "wav", "m4b", "flac"].contains(ext)
            var isAud = false, ok = false
            if let ct = v.contentType {
                if ct.conforms(to: .movie) || ct.conforms(to: .video) { ok = true }
                else if ct.conforms(to: .audio) || audExt { ok = true; isAud = true }
            } else {
                if ["mp4", "mov", "m4v", "ts", "tsv", "video"].contains(ext) { ok = true }
                else if audExt { ok = true; isAud = true }
            }
            guard ok else { continue }
            items.append(VideoItem(id: u.path, url: u,
                                   title: u.deletingPathExtension().lastPathComponent,
                                   modDate: v.contentModificationDate ?? .distantPast,
                                   size: v.fileSize ?? 0,
                                   isAudio: isAud))
        }
        return items
    }

    // v1.10.189 大扫除后单集住"抖音视频"架: 根散件(旧) + 新架 合并扫, 老新家一个不落
    static func scanRootByDate() -> [VideoItem] {
        var v = scan(in: root())
        v += scan(in: root().appendingPathComponent("抖音视频", isDirectory: true))
        return v.sorted { $0.modDate > $1.modDate }
    }

    // 图集：库根下 "图集_xxx" 文件夹，每夹一本
    static func imageFiles(in dir: URL) -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.filter { ImgKinds.isImage($0) && ($0.lastPathComponent != "说明.txt") }
            .sorted { a, b in
                let na = numKey(a.deletingPathExtension().lastPathComponent)
                let nb = numKey(b.deletingPathExtension().lastPathComponent)
                if na != nb { return na < nb }
                return a.lastPathComponent < b.lastPathComponent
            }
    }

    static func scanAlbums() -> [AlbumItem] {
        // v1.10.189 双根扫: 图集柜内"图集_*"(新家)优先, 根散同名(迁移半路)兼容补位
        let roots = [root().appendingPathComponent("图集", isDirectory: true), root()]
        var seenNames = Set<String>()
        var out: [AlbumItem] = []
        let subs = roots.flatMap { (try? FileManager.default.contentsOfDirectory(
            at: $0, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? [] }
        for d in subs {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: d.path, isDirectory: &isDir), isDir.boolValue,
                  d.lastPathComponent.hasPrefix("图集_"),
                  seenNames.insert(d.lastPathComponent).inserted else { continue }
            let files = imageFiles(in: d)
            guard !files.isEmpty else { continue }
            let mod = (try? d.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let name = String(d.lastPathComponent.dropFirst("图集_".count))
            out.append(AlbumItem(id: d.path, title: name, count: files.count,
                                 cover: files.first, modDate: mod, url: d))
        }
        return out.sorted { $0.modDate > $1.modDate }
    }

    // 按文件名中的数字升序（无数字排最后）
    static func scanNumeric(_ dir: URL) -> [VideoItem] {
        scan(in: dir).sorted { a, b in
            let na = numKey(a.title), nb = numKey(b.title)
            if na != nb { return na < nb }
            return a.title < b.title
        }
    }

    static func numKey(_ s: String) -> Int {
        if let r = s.range(of: "[0-9]+", options: .regularExpression) {
            return Int(s[r]) ?? Int.max
        }
        return Int.max
    }

    // 列出某根目录下的子文件夹（每个=一部短剧/一个合集）
    static func series(in root: URL) -> [Series] {
        let subs = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var out: [Series] = []
        for d in subs {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: d.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let vids = scan(in: d)
            guard !vids.isEmpty else { continue }
            // 官方海报优先: 剧档案领回的 封面.jpg 顶掉随手截图
            let poster = (try? FileManager.default.contentsOfDirectory(
                at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
                .first { $0.lastPathComponent.hasPrefix("封面")
                    && ["jpg", "jpeg", "png", "webp"].contains($0.pathExtension.lowercased()) }
            let cover = poster ?? vids.max(by: { $0.modDate < $1.modDate })?.url
            out.append(Series(id: d.path, name: d.lastPathComponent, count: vids.count, url: d, cover: cover))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // 读取某文件夹里的视频；numeric=true 按数字升序（短剧），false 按时间（私密）
    static func videos(in dir: URL, numeric: Bool) -> [VideoItem] {
        let v = scan(in: dir)
        if numeric {
            return v.sorted { a, b in
                let na = numKey(a.title), nb = numKey(b.title)
                if na != nb { return na < nb }
                return a.title < b.title
            }
        }
        return v.sorted { $0.modDate > $1.modDate }
    }
}

actor ThumbCache {
    static let shared = ThumbCache()
    private var mem = NSCache<NSString, UIImage>()
    private var genCount = 0
    private let diskDir: URL = {
        let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        return c
    }()

    init() {
        mem.countLimit = 250            // 几万条也不占爆内存，LRU 自动轮换
    }

    private nonisolated func diskKey(_ url: URL, _ mod: Double) -> String {
        let s = url.path + "@" + String(format: "%.0f", mod)
        let d = Insecure.MD5.hash(data: Data(s.utf8))
        return d.map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated func shrunken(_ img: UIImage, maxW: CGFloat) -> UIImage {
        let s = img.size
        guard s.width > maxW else { return img }
        let r = maxW / max(s.width, 1)
        let newSize = CGSize(width: maxW, height: (s.height * r).rounded())
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: fmt).image { _ in
            img.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    private nonisolated func purgeDiskIfNeeded() {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: diskDir, includingPropertiesForKeys: [
            .contentModificationDateKey, .fileSizeKey])) ?? []
        guard files.count > 4000 else { return }
        struct E: Comparable { let url: URL; let date: Date; static func < (a: E, b: E) -> Bool { a.date < b.date } }
        var es: [E] = []
        for f in files {
            let v = try? f.resourceValues(forKeys: [.contentModificationDateKey])
            es.append(E(url: f, date: v?.contentModificationDate ?? .distantPast))
        }
        es.sort()
        for e in es.prefix(es.count - 2500) { try? fm.removeItem(at: e.url) }
    }

    func image(_ url: URL) async -> UIImage? {
        let k = url.path as NSString
        if let c = mem.object(forKey: k) { return c }
        let mod = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate]
                   as? Date) ?? .distantPast
        let df = diskDir.appendingPathComponent(diskKey(url, mod.timeIntervalSince1970))
        if let d = UIImage(contentsOfFile: df.path) {
            mem.setObject(d, forKey: k)
            return d
        }
        var img: UIImage?
        if ["jpg", "jpeg", "png", "webp", "heic", "gif", "bmp"].contains(url.pathExtension.lowercased()) {
            img = UIImage(contentsOfFile: url.path).map { shrunken($0, maxW: 320) }
        } else {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 320, height: 320)
            if let res = try? await gen.image(at: .zero) {
                img = UIImage(cgImage: res.image)
            }
        }
        if let i = img {
            mem.setObject(i, forKey: k)
            if let dat = i.jpegData(compressionQuality: 0.72) {
                try? dat.write(to: df)
                genCount += 1
                if genCount >= 400 { genCount = 0; purgeDiskIfNeeded() }
            }
        }
        return img
    }
}

// MARK: - 应用内标签（key=文件路径；改名自动跟随；跨引擎位置无关仅库根）
extension VideoItem {
    static func fromURLString(_ s: String, kind: String) -> VideoItem? {
        guard let u = URL(string: s) else { return nil }
        return VideoItem(id: "web_\(s)", url: u,
                         title: u.deletingPathExtension().lastPathComponent,
                         modDate: Date(), size: 0)
    }
}

enum TagStore {
    private static let key = "videoTags"
    private static let regKey = "tagRegistryV1"
    static let suggestions = ["跳舞", "搞笑", "知识", "音乐", "游戏", "生活", "影视", "其他"]

    // v1.10.186 钥匙去门牌: 读到含旧 UUID 全路径就归一并表(并集去重), 顺手自愈回写
    private static func dict() -> [String: [String]] {
        let raw = Ledger.decoded("videoTags", [String: [String]].self) ?? [:]
        var m: [String: Set<String>] = [:]; var dirty = false
        for (k, v) in raw {
            let nk = Ledger.normID(k)
            if nk != k { dirty = true }
            m[nk, default: []].formUnion(v)
        }
        if dirty { save(m.mapValues { Array($0).sorted() }) }
        return m.mapValues { Array($0).sorted() }
    }
    private static func save(_ d: [String: [String]]) { Ledger.putMap("videoTags", d) }

    // 独立标签登记簿（建了没用上也保留）
    private static func registry() -> Set<String> {
        Set(Ledger.decoded("tagRegistryV1", [String].self) ?? [])   // v186 注册表存标签名本无路径事
    }
    private static func setRegistry(_ s: Set<String>) {
        Ledger.putMap("tagRegistryV1", Array(s))
    }

    @discardableResult
    static func createTag(_ name: String) -> String {
        var t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > 12 { t = String(t.prefix(12)) }
        guard !t.isEmpty else { return "" }
        var r = registry(); r.insert(t); setRegistry(r)
        return t
    }

    static func removeTag(_ name: String) {
        var r = registry(); r.remove(name); setRegistry(r)
        var d = dict()
        for (k, ts) in d {
            let nt = ts.filter { $0 != name }
            if nt.isEmpty { d.removeValue(forKey: k) } else if nt != ts { d[k] = nt }
        }
        save(d)
    }

    // v1.10.164 标签改名: 登记簿与全部视频挂载点一次迁移, 撞名自动去重
    static func tagRename(from: String, to: String) -> String {
        var t = to.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.count > 12 { t = String(t.prefix(12)) }
        guard !t.isEmpty, t != from else { return from }
        var r = registry(); r.remove(from); r.insert(t); setRegistry(r)
        var d = dict()
        for (k, ts) in d where ts.contains(from) {
            var seen = Set<String>()
            d[k] = ts.map { $0 == from ? t : $0 }.filter { seen.insert($0).inserted }
        }
        save(d)
        return t
    }

    // v1.10.205: 查询键统一归一——dict() 存的是归一化相对键, 调用方传的是绝对路径(VideoItem.id), 旧版恒空(标签不显/筛选恒空/取消勾选复活)
    static func tags(_ id: String) -> [String] { dict()[Ledger.normID(id)] ?? [] }

    // 一次取全表(库页批量筛选用, 免得每视频跑一遍 dict())
    static func tagsMap() -> [String: [String]] { dict() }

    static func toggle(_ id: String, _ tag: String) {
        let nid = Ledger.normID(id)   // v1.10.205: 写入侧也归一, 否则绝对路径键下轮被 dict() 合并, 取消勾选旧标签复活
        var d = dict(); var t = d[nid] ?? []
        if let i = t.firstIndex(of: tag) { t.remove(at: i) } else {
            t.append(tag)
            var r = registry(); r.insert(tag); setRegistry(r)
        }
        if t.isEmpty { d.removeValue(forKey: nid) } else { d[nid] = t }
        save(d)
    }

    static func move(old: String, new: String) {
        let o = Ledger.normID(old), n = Ledger.normID(new)   // v1.10.205: 两侧归一(改名后标签不再孤儿化)
        guard o != n else { return }
        var d = dict()
        if let t = d[o] { d.removeValue(forKey: o); d[n] = t; save(d) }
    }

    // 全库用过的标签名（含自建）
    static func allKnownTags() -> Set<String> {
        var s = Set<String>()
        for ts in dict().values { s.formUnion(ts) }
        return s
    }

    // 一次性覆盖设置某文件的全部标签
    static func setTags(_ id: String, _ tags: [String]) {
        let nid = Ledger.normID(id)   // v1.10.205: 归一
        var d = dict()
        let t = Array(Set(tags)).sorted()
        if t.isEmpty { d.removeValue(forKey: nid) } else { d[nid] = t }
        save(d)
        var r = registry(); r.formUnion(t); setRegistry(r)
    }

    // v1.10.175 批量打标签: 选中集合一次事务挂同名标签(已在的不重挂)
    static func batchAdd(_ ids: [String], _ tag: String) {
        guard !ids.isEmpty, !tag.isEmpty else { return }
        var d = dict()
        for id in ids {
            let nid = Ledger.normID(id)   // v1.10.205: 归一
            var t = d[nid] ?? []
            if !t.contains(tag) { t.append(tag) }
            d[nid] = t
        }
        save(d)
        var r = registry(); r.insert(tag); setRegistry(r)
    }

    // v1.10.180 每个标签实际挂载的视频数(库页筛选胶囊带数)
    static func counts(ids: Set<String>) -> [String: Int] {
        let nids = Set(ids.map { Ledger.normID($0) })   // v1.10.205: 调用方传绝对路径, 归一后再比对(旧版计数恒 0)
        var c: [String: Int] = [:]
        for (id, ts) in dict() where nids.contains(id) {
            for t in ts { c[t, default: 0] += 1 }
        }
        for t in registry() where c[t] == nil { c[t] = 0 }
        return c
    }

    // 库页顶部筛选：登记过的 + 实际在用的，全部可见
    static func chips(ids: Set<String>) -> [String] {
        let nids = Set(ids.map { Ledger.normID($0) })   // v1.10.205: 归一
        var set = registry()
        for (id, ts) in dict() where nids.contains(id) { set.formUnion(ts) }
        return Array(set).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

// MARK: - 空态换装 (v1.10.174 用户钦点自家画风): 橙渐晕圆徽 + 大气排版, 全盒空页统一面孔
struct EmptyArt<Actions: View>: View {
    let icon: String
    let title: String
    let hint: String
    let actions: () -> Actions
    init(_ icon: String, _ title: String, _ hint: String = "",
         @ViewBuilder actions: @escaping () -> Actions = { EmptyView() }) {
        self.icon = icon; self.title = title; self.hint = hint; self.actions = actions
    }
    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: [HgAcc.c.opacity(0.20), HgAcc.c.opacity(0.05)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 104, height: 104)
                Circle()
                    .strokeBorder(HgAcc.c.opacity(0.30), lineWidth: 1)
                    .frame(width: 104, height: 104)
                Image(systemName: icon)
                    .font(.system(size: 40, weight: .medium))
                    .foregroundStyle(HgAcc.c)
            }
            Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.primary)
            if !hint.isEmpty {
                Text(hint).font(.system(size: 13)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineSpacing(4)
            }
            actions()
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
// v1.10.182 按压微动效正解: 借 ButtonStyle 的 isPressed 走系统按钮按压链, 零自建手势。
// 前案: v176 版用 DragGesture(minimumDistance:0) 做按压, iOS 27 的手势仲裁下它会把
// 卡片所在 ScrollView 的纵向 pan 压死(藏/剧/场海报墙集体趴窝, 空白缝能滑卡上不能滑)。
struct PressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.965 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

extension EmptyArt where Actions == EmptyView {
    init(_ icon: String, _ title: String, _ hint: String = "") {
        self.init(icon, title, hint, actions: { EmptyView() })
    }
}
