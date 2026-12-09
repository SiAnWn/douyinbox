import SwiftUI
import Photos

// MARK: - 图叻任务中枢（后台下载进度可查）

struct TJob: Identifiable {
    let id = UUID()
    var name: String
    var total: Int
    var done = 0
    var failed = 0
    var finished = false
}

@MainActor
final class TuoleiJobs: ObservableObject {
    static let shared = TuoleiJobs()
    @Published var list: [TJob] = []

    var runningCount: Int { list.filter { !$0.finished }.count }

    @discardableResult
    func add(_ name: String, total: Int) -> UUID {
        let j = TJob(name: name, total: total)
        list.insert(j, at: 0)
        // v1.10.206 必修④: 只驱逐 finished 且从最旧下手——旧版不分在跑驱逐最旧, runningCount 失明, keepAlive 被提前掐
        while list.count > 12, let idx = list.lastIndex(where: { $0.finished }) {
            list.remove(at: idx)
        }
        return j.id
    }
    func progress(_ id: UUID, _ done: Int, _ failed: Int) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].done = done; list[i].failed = failed
    }
    func finish(_ id: UUID) {
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        list[i].finished = true
    }
    func clearFinished() { list.removeAll { $0.finished } }
}

struct TuoleiJobsPanel: View {
    @ObservedObject var hub = TuoleiJobs.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(hub.list) { j in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(j.name).font(.subheadline).lineLimit(1)
                            Spacer()
                            Text(j.finished
                                 ? "完成 \(j.done)\(j.failed > 0 ? " 败\(j.failed)" : "")"
                                 : "\(j.done)/\(j.total)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(j.finished ? Color.secondary : Color.accentColor)
                        }
                        ProgressView(value: Double(min(j.done + j.failed, max(j.total, 1))),
                                     total: Double(max(j.total, 1)))
                            .progressViewStyle(.linear)
                    }.padding(.vertical, 2)
                }
            }
            .overlay {
                if hub.list.isEmpty {
                    EmptyArt("arrow.down.circle", "暂无下载任务", "浏览器点✨聚图开下载后，这里看进度")   // v174
                }
            }
            .navigationTitle("图叻下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                if hub.list.contains(where: { $0.finished }) {
                    ToolbarItem(placement: .topBarTrailing) { Button("清完成") { hub.clearFinished() } }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 图叻：网页聚图引擎 v1（通吃模式：懒加载滚动 → DOM 全量聚图 → 预览勾选 → 批量入库）

struct TuoleiHit: Identifiable {
    let id = UUID()
    let title: String
    let urls: [String]
    let ws: [Int]
    let hs: [Int]
    let page: String
    var pages: Int = 1   // v1.10.209 二轮: 连聚页数(1=单页)。必须 var——let+初值不进 memberwise init, 传 pages: 报 extra argument
}

enum TuoleiJS {
    // v5 (v1.10.209)：mode 参数 "single"/"multi"——multi=整段连聚(跟分页链接 fetch+DOMParser 至多 8 页, 全局去重封顶 800);
    // single=v4 增量收集(封顶 400); 溯源阶梯/广告过滤同系
    static let collect = """
    ((mode) => {
      (async () => {
        const MULTI = mode === 'multi';
        const CAP = MULTI ? 800 : 400;
        const MAXP = MULTI ? 8 : 1;
        const seen = new Set(); const urls = [], ws = [], hs = [];
        let pages = 1;
        const push = (s, w, h, base) => {
          if (urls.length >= CAP) return;
          let abs;
          try { abs = new URL(s, base || location.href).href.split('#')[0]; } catch (e) { return; }
          if (!/^https?:/i.test(abs) || abs.startsWith('data:') || seen.has(abs)) return;
          seen.add(abs); urls.push(abs); ws.push(w | 0); hs.push(h | 0);
        };
        const pick = im => {
          const d = im.dataset || {};
          for (const k of ['src','original','lazySrc','lazy-src','actualsrc','actual-src','origin','big','full','zoom','imgurl','img']) {
            const v = d[k];
            if (v && /^https?:\\/\\//.test(v)) return v;
          }
          const ss = im.getAttribute('srcset');
          let best = 0, cand = null;
          if (ss) for (const p of ss.split(',')) {
            const t = p.trim().split(/\\s+/);
            const n = parseInt(t[1]) || 0;
            if (n > best) { best = n; cand = t[0]; }
          }
          if (cand && /^https?:|^\\//.test(cand)) return cand;
          const a = im.closest && im.closest('a[href]');
          if (a && /\\.(jpe?g|png|webp)([?#]|$)/i.test(a.getAttribute('href') || '')) return a.href;
          return im.currentSrc || im.src || '';
        };
        const adish = im => {
          let e = im, up = 0;
          while (e && up < 4) {
            const c = ((e.className || '') + ' ' + (e.id || '')).trim();
            if (/(^|[\\s_.-])(ad|ads|advert|sponsor|banner|pop)([\\s_.-]|$)/i.test(c)) return true;
            e = e.parentElement; up++;
          }
          return false;
        };
        const collectNow = () => {
          for (const im of document.images) {
            if (urls.length >= CAP) break;
            if (adish(im)) continue;
            const s = pick(im);
            if (!s || String(s).startsWith('data:')) continue;
            push(s, im.naturalWidth || im.width || 0, im.naturalHeight || im.height || 0);
          }
        };
        var idle = 0;
        for (let i = 0; i < 40; i++) {
          const before = urls.length;
          collectNow();
          window.scrollBy(0, innerHeight * 0.9);
          await new Promise(r => setTimeout(r, 350));
          if ((window.innerHeight + window.scrollY) >= document.body.scrollHeight - 12) {
            await new Promise(r => setTimeout(r, 400));
            collectNow();
            break;
          }
          if (urls.length >= CAP) break;
          if (urls.length === before) { idle += 1; if (idle >= 3) break; } else { idle = 0; }
        }
        window.scrollTo(0, 0);
        await new Promise(r => setTimeout(r, 250));
        collectNow();
        for (const a of document.links) {
          const h0 = (a.href || '').split('#')[0];
          if (/\\.(jpe?g|png|webp|gif)(\\?|$)/i.test(h0)) push(h0, 0, 0);
        }
        const og = document.querySelector('meta[property="og:image"], meta[name="og:image"]');
        if (og && og.content) push(og.content, 0, 0);
        // 阶段二(multi)：整段连聚——findNext 三级(rel=next → 文本 下一页/next/›/» → href 页码模式+1), fetch 同源页 DOMParser 解析,
        // 走原始属性路径收集(解析文档的 img.src 不可靠), 尺寸记 0(尺寸筛放行), 链式翻到无下一页/8 页/连续两空页为止
        if (MULTI) {
          const findNext = (doc, base) => {
            const n = doc.querySelector('a[rel~="next"]');
            if (n) {
              const h = n.getAttribute('href');
              if (h) { try { return new URL(h, base).href; } catch (e) {} }
            }
            const as = doc.querySelectorAll('a[href]');
            for (const a of as) {
              const t = (a.textContent || '').replace(/\\s+/g, '').toLowerCase();
              if (t === '下一页' || t === '下页' || t === 'next' || t === '›' || t === '»') {
                const h = a.getAttribute('href');
                if (h) { try { return new URL(h, base).href; } catch (e) {} }
              }
            }
            const curM = base.match(/[?&](?:page|p|pg)=(\\d+)/i) || base.match(/\\/page\\/(\\d+)/i) || base.match(/-(\\d+)\\.html?$/i);
            const curN = curM ? parseInt(curM[1]) : 1;
            for (const a of as) {
              const h = a.getAttribute('href') || '';
              const m = h.match(/[?&](?:page|p|pg)=(\\d+)/i) || h.match(/\\/page\\/(\\d+)/i) || h.match(/-(\\d+)\\.html?$/i);
              if (m) {
                const nn = parseInt(m[1]);
                if (nn === curN + 1) { try { return new URL(h, base).href; } catch (e) {} }
              }
            }
            return null;
          };
          const pickFetched = im => {
            const d = im.dataset || {};
            for (const k of ['src','original','lazySrc','actualSrc','actualsrc','origin','big','full','zoom','imgurl','img']) {
              const v = d[k];
              if (v && !/^(data:|blob:)/i.test(v)) return v;
            }
            const ss = im.getAttribute('srcset');
            if (ss) {
              let best = 0, cand = null;
              for (const p of ss.split(',')) {
                const t = p.trim().split(/\\s+/);
                const n = parseInt(t[1]) || 0;
                if (n > best) { best = n; cand = t[0]; }
              }
              if (cand) return cand;
            }
            const raw = im.getAttribute('src');
            if (raw && !/^(data:|blob:)/i.test(raw)) return raw;
            return null;
          };
          const collectFetched = (doc, base) => {
            for (const im of doc.images) {
              if (urls.length >= CAP) break;
              if (adish(im)) continue;
              let s = pickFetched(im);
              if (!s) {
                const a = im.closest && im.closest('a[href]');
                const ah = a && a.getAttribute('href');
                if (ah && /\\.(jpe?g|png|webp|gif)([?#]|$)/i.test(ah)) s = ah;
              }
              if (s) push(s, 0, 0, base);
            }
            for (const a of doc.links) {
              if (urls.length >= CAP) break;
              const h0 = (a.getAttribute('href') || '').split('#')[0];
              if (/\\.(jpe?g|png|webp|gif)(\\?|$)/i.test(h0)) push(h0, 0, 0, base);
            }
            const og2 = doc.querySelector('meta[property="og:image"], meta[name="og:image"]');
            if (og2 && og2.content) push(og2.content, 0, 0, base);
          };
          let doc = document, base = location.href;
          let empty = 0;
          for (let p = 1; p < MAXP; p++) {
            const n0 = urls.length;
            const nextUrl = findNext(doc, base);
            if (!nextUrl || nextUrl === base) break;
            let html = null;
            try {
              const r = await fetch(nextUrl, { credentials: 'same-origin', signal: AbortSignal.timeout(9000) });
              if (r.ok) html = await r.text();
            } catch (e) { break; }
            if (!html) break;
            let d2 = null;
            try { d2 = new DOMParser().parseFromString(html, 'text/html'); } catch (e) { break; }
            if (!d2) break;
            collectFetched(d2, nextUrl);
            doc = d2; base = nextUrl; pages += 1;
            if (urls.length >= CAP) break;
            if (urls.length === n0) { empty += 1; if (empty >= 2) break; } else { empty = 0; }
          }
        }
        window.webkit.messageHandlers.boxtuolei.postMessage(JSON.stringify({
          t: (document.title || location.hostname).trim(), u: urls, w: ws, h: hs, page: location.href, pg: pages
        }));
      })();
      return 'go';
    })
    """
}

// MARK: - 预览勾选面板

struct TuoleiSheet: View {
    let hit: TuoleiHit
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var sel: Set<Int>
    @State private var dest = 0            // 0=画廊 1=系统相册
    @State private var minSide = 300      // 尺寸筛选（长边像素下限，未知尺寸放行）
    @State private var running = false
    @State private var done = 0
    @State private var failed = 0

    private var rows: [Int] {
        hit.urls.indices.filter { i in
            minSide == 0 || hit.ws[i] == 0 || max(hit.ws[i], hit.hs[i]) >= minSide
        }
    }

    private let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)

    init(hit: TuoleiHit) {
        self.hit = hit
        _name = State(initialValue: String(hit.title.prefix(40)))
        _sel = State(initialValue: Set(0..<hit.urls.count))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    TextField("图集名称", text: $name)
                        .textFieldStyle(.roundedBorder)
                    Text("\(sel.count)/\(rows.count)")
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }.padding([.horizontal, .top], 14)

                HStack(spacing: 10) {
                    Picker("", selection: $dest) {
                        Text("存画廊").tag(0)
                        Text("存系统相册").tag(1)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    Picker("", selection: $minSide) {
                        Text("不限").tag(0)
                        Text("≥300").tag(300)
                        Text("≥600").tag(600)
                        Text("≥900").tag(900)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .frame(maxWidth: 190)
                }
                .padding(.horizontal, 14).padding(.top, 12)

                ScrollView {
                    LazyVGrid(columns: cols, spacing: 6) {
                        ForEach(rows, id: \.self) { i in
                            VStack(spacing: 3) {
                                HStack(spacing: 4) {
                                    Text("\(i + 1)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(sel.contains(i) ? Color.accentColor : Color.secondary)
                                    Spacer()
                                    Image(systemName: sel.contains(i) ? "checkmark.circle.fill" : "circle")
                                        .font(.body)
                                        .foregroundStyle(sel.contains(i) ? Color.accentColor : Color.secondary)
                                }
                                .padding(.horizontal, 3)
                                AsyncImage(url: URL(string: hit.urls[i])) { ph in
                                    switch ph {
                                    case .success(let img): img.resizable().scaledToFill()
                                    case .failure: Color.gray.opacity(0.15)
                                    default: Color.gray.opacity(0.08)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 132)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(sel.contains(i) ? Color.accentColor.opacity(0.20) : Color.clear)
                                .overlay(RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(sel.contains(i) ? Color.accentColor : Color.black.opacity(0.22),
                                                  lineWidth: sel.contains(i) ? 3 : 1))
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                if sel.contains(i) { sel.remove(i) } else { sel.insert(i) }
                            }
                        }
                    }.padding(.horizontal, 10)
                }

                HStack(spacing: 14) {
                    Button("全选") { sel = Set(rows) }
                    Button("全不选") { sel = [] }
                    Button("反选") {
                        var s = Set<Int>()
                        for i in rows where !sel.contains(i) { s.insert(i) }
                        sel = s
                    }
                    Spacer()
                    if running {
                        ProgressView("\(done)/\(sel.count)").controlSize(.small)
                        if failed > 0 { Text("失败 \(failed)").font(.caption).foregroundStyle(.secondary) }
                    } else {
                        Button {
                            run()
                        } label: {
                            Text("下载 \(sel.count) 张")
                                .font(.headline)
                                .padding(.horizontal, 18).padding(.vertical, 9)
                                .background(Capsule().fill(.tint))
                                .foregroundStyle(.white)
                        }
                        .disabled(sel.isEmpty)
                    }
                }
                .buttonStyle(.borderless).font(.callout)
                .padding(16)
            }
            .navigationTitle(hit.pages > 1 ? "图叻 · \(rows.count) 张 / \(hit.pages) 页" : "图叻 · 聚到 \(rows.count) 张")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { sel = Set(rows) }
            .onChange(of: minSide) { _, _ in sel = Set(rows) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(running ? "后台下载" : "取消") { dismiss() }
                }
            }
        }
    }

    private func run() {
        running = true
        app.keepAlive.start()      // 退出选图页/切后台也不掐下载
        let picked = Array(sel).sorted()
        // v1.10.206 必修⑤: 空名 → sanitize 成空串 → seriesDir 落回"图集"根目录, 图成永久孤儿(书架只认子目录), 兜底"未命名图集"
        let album = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名图集" : name
        let jid = TuoleiJobs.shared.add(String(album.prefix(30)), total: picked.count)
        Task { @MainActor in
            defer {
                TuoleiJobs.shared.finish(jid)
                if TuoleiJobs.shared.runningCount == 0 { app.keepAlive.stop() }
            }
            // v1.10.206 必修②: 相册权限循环前问一次(旧版每图问一次; 未授权时全静默跳过但横幅照报"已存N张")
            var albumOK = true
            if dest == 1 {
                let st = await withCheckedContinuation { (c: CheckedContinuation<PHAuthorizationStatus, Never>) in
                    PHPhotoLibrary.requestAuthorization(for: .addOnly) { c.resume(returning: $0) }
                }
                albumOK = (st == .authorized || st == .limited)
            }
            let dir: URL? = dest == 0 ? SavePaths.seriesDir(base: "图集", name: album) : nil   // v189 画廊并入图集柜
            // v1.10.208: cookie 防盗链——浏览器 cookie 全量取一次, 按域附进请求(CF 清场站/需登录站从 403 变能下)
            let cookies = await BrowserModel.cookieList()
            var savedCount = 0   // v1.10.206 必修③: 只数真落盘成功的(旧版 done=处理数、进度条双计失败、画廊写失败被 try? 吞)
            // v1.10.208: 3 路并发 + 失败自动重试一次(旧版串行单发, 大批量慢且一抖就败)
            await withTaskGroup(of: (Int, Bool).self) { group in
                var next = 0
                func spawn() {
                    guard next < picked.count else { return }
                    let n = next; next += 1
                    let i = picked[n]
                    group.addTask {
                        var ok = false
                        for attempt in 0..<2 {
                            if attempt > 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
                            ok = await TuoleiSheet.fetchOne(hit: hit, i: i, n: n, cookies: cookies, dir: dir, dest: dest, albumOK: albumOK)
                            if ok { break }
                        }
                        return (n, ok)
                    }
                }
                spawn(); spawn(); spawn()
                for await (_, ok) in group {
                    if ok { savedCount += 1 } else { failed += 1 }
                    done = savedCount
                    TuoleiJobs.shared.progress(jid, done, failed)
                    spawn()
                }
            }
            running = false
            BoxIsland.banner("勾栏 · 图叻", savedCount == 0
                             ? "一张都没存下（可能被防盗链拦了）" + (dest == 1 && !albumOK ? "；相册权限没给" : "")
                             : "「\(String(album.prefix(20)))」已存 \(savedCount) 张" + (failed > 0 ? "，失败 \(failed)" : ""))
            dismiss()
        }
    }

    // v1.10.208: 单张下载+落盘(3 路并发子任务本体; nonisolated 离主线程跑; 2xx+可解码双验, 防盗链 200+HTML 错误页不再存成垃圾)
    private nonisolated static func fetchOne(hit: TuoleiHit, i: Int, n: Int, cookies: [HTTPCookie], dir: URL?, dest: Int, albumOK: Bool) async -> Bool {
        if dest == 1, !albumOK { return false }   // v1.10.208: 权限没给直接判败, 别白下 400 张
        let u = hit.urls[i]
        guard let url = URL(string: u) else { return false }
        let p = u.split(separator: "?")[0]
        var ext = ".jpg"
        for e in ["png", "webp", "gif"] where p.hasSuffix(e) { ext = "." + e; break }
        let fn = String(format: "%03d", n + 1) + ext
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue(hit.page, forHTTPHeaderField: "Referer")
        if let ch = BrowserModel.cookieHeader(cookies, for: url) { req.setValue(ch, forHTTPHeaderField: "Cookie") }
        guard let pair = try? await URLSession.shared.data(for: req) else { return false }
        let (data, resp) = pair
        guard let hr = resp as? HTTPURLResponse, (200 ..< 300 ~= hr.statusCode),
              data.count > 3_000, UIImage(data: data) != nil else { return false }
        if dest == 1 {
            guard albumOK else { return false }
            let tmp = URL(fileURLWithPath: NSTemporaryDirectory() + "tl_\(UUID().uuidString.prefix(8))_\(fn)")   // 随机前缀: 重跑不再覆盖在飞写入
            guard (try? data.write(to: tmp)) != nil else { return false }
            return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: tmp)
                }, completionHandler: { success, _ in
                    try? FileManager.default.removeItem(at: tmp)
                    c.resume(returning: success)
                })
            }
        } else if let d = dir {
            return ((try? data.write(to: d.appendingPathComponent(fn))) != nil)   // v1.10.206 必修①: 边下边写盘, 内存恒一张
        }
        return false
    }
}

// MARK: - 藏·画廊：图集书架

struct GalleryHomeView: View {
    struct GAlbum: Identifiable {
        let id = UUID()
        let name: String
        let cover: URL?
        let files: [URL]
    }
    @State private var albums: [GAlbum] = []
    @EnvironmentObject private var app: AppState
    @Environment(\.scenePhase) private var scenePhase   // v188 回前台补验

    var body: some View {
        Group {
            if !app.galleryUnlocked {
                galleryLock
            } else if albums.isEmpty && app.albums.isEmpty {
                EmptyArt("photo.stack", "画廊还空着",
                           "去 拾 › 齿轮 › 工具 › 内置浏览器，看到好图集\n点工具条上的 ✨ 一键聚图入库") {
                    NavigationLink("了解图叻计划") { GalleryAboutView() }
                }   // v174
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        // v1.10.94 方案A第二刀: 旧"图集_"系统(解析抖音图文作品 era 存根目录)
                        // 从视频库的分段里搬来画廊同居一室, 藏页不再两层切换器
                        if !app.albums.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("抖音图集 · 旧档").font(.subheadline.weight(.semibold))
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                                     GridItem(.flexible(), spacing: 10)],
                                          alignment: .leading, spacing: 12) {
                                    ForEach(app.albums) { a in
                                        // v1.10.191 旧档看图改与图叻同款: 网格 → 点单图大图翻页
                                        NavigationLink {
                                            GalleryAlbumView(name: a.title, files: Library.imageFiles(in: a.url))
                                        } label: {
                                            VStack(alignment: .leading, spacing: 5) {
                                                Color.clear
                                                    .frame(maxWidth: .infinity)
                                                    .frame(height: 160)
                                                    .background(Color.gray.opacity(0.12))
                                                    .overlay { AlbumThumb(url: a.cover).clipped() }
                                                    .overlay(alignment: .bottomTrailing) {
                                                        Text("\(a.count) 图")
                                                            .font(.caption2).foregroundStyle(.white)
                                                            .padding(4).background(.black.opacity(0.5), in: Capsule())
                                                            .padding(4)
                                                    }
                                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                                Text(a.title).font(.subheadline).lineLimit(1)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button("删除整本", role: .destructive) {
                                                try? FileManager.default.removeItem(at: a.url)
                                                app.refresh()
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 12)
                        }
                        if !albums.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("图叻收藏").font(.subheadline.weight(.semibold))
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10),
                                                     GridItem(.flexible(), spacing: 10)],
                                          alignment: .leading, spacing: 12) {
                                    ForEach(albums) { a in
                                        NavigationLink {
                                            GalleryAlbumView(name: a.name, files: a.files)
                                        } label: {
                                            VStack(alignment: .leading, spacing: 5) {
                                                AsyncImage(url: a.cover) { ph in
                                                    switch ph {
                                                    case .success(let img): img.resizable().scaledToFill()
                                                    default: Color.gray.opacity(0.1)
                                                    }
                                                }
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 160).clipped()
                                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                                Text(a.name).font(.subheadline).lineLimit(1)
                                                Text("\(a.files.count) 张").font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button("删除图集", role: .destructive) {
                                                if let first = a.files.first {
                                                    try? FileManager.default.removeItem(
                                                        at: first.deletingLastPathComponent())
                                                }
                                                load()
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
        }
        .navigationTitle(app.galleryUnlocked ? "画廊 · \(albums.count + app.albums.count)" : "画廊")
        .onAppear {
            load()
            if !app.galleryUnlocked && !FaceAuth.authing { faceOn() }   // v188 进段即验
        }
        .onChange(of: scenePhase) { p in
            // v1.10.188 离开即锁后, 回本页前台自动再验
            if p == .active && !app.galleryUnlocked && !FaceAuth.authing { faceOn() }
        }
        .refreshable { load(); app.refresh() }
    }

    // v1.10.188 画廊面容闸(与私密同款锁面)
    private var galleryLock: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield").font(.system(size: 54)).foregroundStyle(.secondary)
            Text("画廊内容需要面容验证").font(.headline)
            Button { faceOn() } label: {
                Text("验证面容").padding(.horizontal, 22).padding(.vertical, 11)
                    .background(Capsule().fill(Color.accentColor)).foregroundStyle(.white)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private func faceOn() {
        FaceAuth.verify("查看画廊") { app.galleryUnlocked = $0 }
    }

    private func load() {
        let fm = FileManager.default
        let root = SavePaths.root("图集")   // v189 图集柜(内含抖音图集老档, 下面分区跳开)
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var out: [GAlbum] = []
        for d in dirs.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: d.path, isDirectory: &isDir), isDir.boolValue else { continue }
            if d.lastPathComponent.hasPrefix("图集_") { continue }   // v189 图集_老档归"抖音图集·旧档"分区, 此列表跳开
            let files = ((try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [])
                .filter { ["jpg", "jpeg", "png", "webp", "gif"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard !files.isEmpty else { continue }
            out.append(GAlbum(name: d.lastPathComponent, cover: files.first, files: files))
        }
        albums = out
    }
}

// 图集内所有图的网格（点某张 → 大图；右上▶ 全图集幻灯片）
struct GalleryAlbumView: View {
    let name: String
    let files: [URL]
    @AppStorage("slideshowInterval") private var slideSec = 3
    @State private var playStart: Int?

    private let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    var body: some View {
        ScrollView {
            LazyVGrid(columns: cols, spacing: 6) {
                ForEach(0..<files.count, id: \.self) { i in
                    NavigationLink {
                        GalleryPagerView(name: name, files: files, start: i)
                    } label: {
                        AsyncImage(url: files[i]) { ph in
                            switch ph {
                            case .success(let img): img.resizable().scaledToFill()
                            case .failure: Color.gray.opacity(0.15)
                            default: Color.gray.opacity(0.08)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 130)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .bottomTrailing) {
                            Text("\(i + 1)")
                                .font(.caption2.monospacedDigit()).foregroundStyle(.white)
                                .padding(4)
                                .background(Capsule().fill(.black.opacity(0.45)))
                                .padding(5)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }.padding(10)
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if slideSec == 0 { slideSec = 3 }
                    playStart = 0
                } label: { Image(systemName: "play.rectangle") }
            }
        }
        .navigationDestination(item: $playStart) { s in
            GalleryPagerView(name: name, files: files, start: s)
        }
    }
}

// 大图 + 幻灯片（速度菜单：手动/1/2/3/4 秒，选择记忆）
struct GalleryPagerView: View {
    let name: String
    let files: [URL]
    @AppStorage("slideshowInterval") private var slideSec = 3
    @State private var idx: Int

    init(name: String, files: [URL], start: Int = 0) {
        self.name = name
        self.files = files
        _idx = State(initialValue: max(0, min(start, max(0, files.count - 1))))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            TabView(selection: $idx) {
                ForEach(0..<files.count, id: \.self) { i in
                    ZoomableFileImage(url: files[i])   // v188b 双击2.5x/捏合4x/放大平移(本地文件自解 UIImage)
                        .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    Text("\(idx + 1) / \(files.count)")
                        .font(.caption.monospacedDigit())
                    if slideSec > 0 {
                        Label("\(slideSec)s", systemImage: "play.circle")
                            .font(.caption2)
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 5)
                .background(Capsule().fill(.black.opacity(0.55)))
                .padding(.bottom, 12)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)     // 大图/幻灯片真全屏：tab 栏让位
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("手动翻页") { slideSec = 0 }
                    Divider()
                    ForEach([1, 2, 3, 4], id: \.self) { s in
                        Button {
                            slideSec = s
                        } label: {
                            HStack { Text("\(s) 秒/张"); if slideSec == s { Image(systemName: "checkmark") } }
                        }
                    }
                } label: { Image(systemName: "slider.horizontal.below.rectangle") }
            }
        }
        .task(id: slideSec) {
            guard slideSec > 0, files.count > 1 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(slideSec) * 1_000_000_000)
                if Task.isCancelled { break }
                withAnimation { idx = (idx + 1) % files.count }
            }
        }
    }
}
