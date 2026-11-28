import SwiftUI

struct DramaView: View {
    @EnvironmentObject var app: AppState
    @State private var search = ""   // v1.10.160 排序迁墙头 chips(名称|集数|更新), 此处只管搜索
    @State private var showSubs = false

    private var shown: [Series] {
        var list = app.dramaSeries
        if !search.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        return list   // 排序交给 ShelfGrid 墙头
    }

    var body: some View {
        Group {
            Group {
                if app.dramaSeries.isEmpty {
                    ContentUnavailableView("短剧为空",
                                           systemImage: "film",
                                           description: Text("在 文件 › DouyinBox › 短剧 下，\n每部短剧建一个文件夹，里面放各集"))
                } else if shown.isEmpty {
                    ContentUnavailableView("没有匹配", systemImage: "magnifyingglass", description: Text("换个关键词"))
                } else {
                    ShelfGrid(source: shown, withHeader: true) { s in DramaEpisodes(series: s) }
                }
            }
            .navigationTitle("短剧 · \(app.dramaSeries.count)")
            .searchable(text: $search, prompt: "搜索短剧")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSubs = true } label: {
                        Image(systemName: app.subsBadge > 0 ? "bell.badge.fill" : "bell")
                    }
                }
            }
            .navigationDestination(for: Series.self) { s in DramaEpisodes(series: s) }
            .refreshable { await app.refreshSeriesAsync() }
            .sheet(isPresented: $showSubs) { SubsView().environmentObject(app) }
        }
    }
}



// v1.10.161 本地详情小工具箱: 剧名归一(同系列判定)/文件夹时间/分类词拆分
enum LocalDramaKit {
    nonisolated static func normKey(_ name: String) -> String {
        var s = name
        let rng = NSRange(s.startIndex..., in: s)
        if let r = try? NSRegularExpression(pattern: #"第\s*[0-9一二三四五六七八九十]+\s*[季部]|season\s*\d+"#, options: [.caseInsensitive]) {
            s = r.stringByReplacingMatches(in: s, options: [], range: rng, withTemplate: "")
        }
        if let r2 = try? NSRegularExpression(pattern: #"[\s\-_·]+[0-9]{1,3}$"#) {
            let r2rng = NSRange(s.startIndex..., in: s)
            s = r2.stringByReplacingMatches(in: s, options: [], range: r2rng, withTemplate: "")
        }
        return String(String.UnicodeScalarView(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })).lowercased()
    }
    nonisolated static func fdate(_ u: URL) -> Date {
        (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date.distantPast
    }
    nonisolated static func tagWords(_ row: String) -> [String] {
        row.split(separator: " ").filter { !$0.isEmpty }.prefix(6).map(String.init)
    }
}

struct DramaEpisodes: View {
    let series: Series
    @EnvironmentObject var app: AppState
    @State private var eps: [VideoItem] = []
    @State private var showEp = false
    @State private var epStart = 0
    // v1.10.161 头图三件状态: 档案 / 体积 / 已看进度 / 简介展开
    @State private var meta: SeriesMeta?
    @State private var sizeGB = 0.0
    @State private var watchedDone = 0
    @State private var watchedPart = 0
    @State private var descMore = false

    private var coverURL: URL? { series.cover }

    private func load() {
        eps = Library.videos(in: series.url, numeric: true)
        meta = SeriesMetaStore.load(series.url)
        var total: Int64 = 0
        var done = 0, part = 0
        for v in eps {
            total += Int64((try? v.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if ProgressStore.has(v.id) {
                if ProgressStore.get(v.id) > 2 { part += 1 } else { done += 1 }
            }
        }
        sizeGB = Double(total) / 1_073_741_824.0
        watchedDone = done
        watchedPart = part
    }

    var body: some View {
        Group {
            if eps.isEmpty {
                ContentUnavailableView("没有视频", systemImage: "film", description: Text("该文件夹为空"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        heroBand
                        infoBlock
                            .padding(.top, 14)
                        epBlock
                            .padding(.top, 18)
                        relatedBlock
                            .padding(.top, 18)
                    }
                }
                // v1.10.162 出血双保险(在线详情 v78 同款): 清顶垫 + 通顶吃到状态栏下
                .contentMargins(.top, 0, for: .automatic)
                .ignoresSafeArea(.container, edges: .top)
                // v1.10.155 血统: 悬浮玻璃 TabBar 底垫
                .contentMargins(.bottom, 96, for: .scrollContent)
            }
        }
        .navigationTitle("")   // v162 剧名进头图, bar 从此不占字
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)   // v162 透明栏让位氛围图
        .toolbarColorScheme(.dark, for: .navigationBar)    // 返回箭头染白, 深色帽檐吃得住
        .onAppear { load() }
        .refreshable { load() }
        .toolbar(.hidden, for: .tabBar)
        .navigationDestination(for: Series.self) { s in DramaEpisodes(series: s) }
        .fullScreenCover(isPresented: $showEp) {
            EpisodePlayer(items: eps, start: epStart).environmentObject(app)
        }
    }

    // ---- v1.10.162 氛围头(在线详情 v75/78 全套血统): 通顶出血 + 深色帽檐 + 腰部化进页面白 ----
    private var heroBand: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: 300)
                    .overlay { Group { if let c = coverURL { Thumb(url: c) } else { Color.gray.opacity(0.25) } } }
                    .blur(radius: 30).saturation(1.1).brightness(-0.18).contrast(1.06)
                    .clipped()
                // 深色帽檐: 状态栏+导航区稳稳压黑, 白字白箭头吃得住
                LinearGradient(gradient: Gradient(stops: [
                    .init(color: Color.black.opacity(0.68), location: 0.0),
                    .init(color: Color.black.opacity(0.28), location: 0.20),
                    .init(color: Color.clear, location: 0.38),
                ]), startPoint: .top, endPoint: .bottom)
                // 深色腰段 + 尾部一路化进页面白(柔和过渡不当广告贴)
                LinearGradient(gradient: Gradient(stops: [
                    .init(color: Color.clear, location: 0.22),
                    .init(color: Color.black.opacity(0.45), location: 0.55),
                    .init(color: Color.black.opacity(0.12), location: 0.70),
                    .init(color: Color(UIColor.systemBackground), location: 1.0),
                ]), startPoint: .top, endPoint: .bottom)
            }
            .frame(height: 300)
            .clipped()
            // 海报+标题组上提 80 横跨渐变带: 上半坐灰雾下半坐白, 黑字不悬空
            HStack(alignment: .top, spacing: 14) {
                Color.clear
                    .frame(width: 116, height: 155)
                    .overlay { Group { if let c = coverURL { Thumb(url: c) } else { Color.gray.opacity(0.3) } } }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(alignment: .bottomTrailing) {
                        Text("全\(eps.count)集")
                            .font(.system(size: 10, weight: .semibold)).monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(Capsule().fill(Color.black.opacity(0.55)))
                            .padding(6)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 10)
                VStack(alignment: .leading, spacing: 8) {
                    Text("本地仓库")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange))
                    Text(series.name)
                        .font(.system(size: 22, weight: .heavy))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(heroMetaLine)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(.top, 26)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 155, alignment: .top)
            .padding(.top, -80)
        }
    }
    private var heroMetaLine: String {
        var out = "全 \(eps.count) 集"
        if watchedDone + watchedPart > 0 {
            out += " · 已看 \(watchedDone) 集" + (watchedPart > 0 ? "（在看 \(watchedPart)）" : "")
        }
        if sizeGB > 0.05 { out += " · " + String(format: "%.1f GB", sizeGB) }
        return out
    }

    // ---- 标签胶囊 + 评分 + 简介折叠 ----
    private var infoBlock: some View {
        let tags = meta.map { LocalDramaKit.tagWords($0.catRow) } ?? []
        let score = meta?.scoreRow ?? ""
        let desc = meta?.desc ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            if !tags.isEmpty || !score.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(tags.prefix(4).enumerated()), id: \.offset) { _, w in
                        Text(w).font(.caption2)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.gray.opacity(0.14)))
                            .foregroundStyle(.secondary)
                    }
                    if !score.isEmpty {
                        Text(score).font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
            }
            if !desc.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(desc).font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(descMore ? 0 : 2)
                    Button { descMore.toggle() } label: {
                        Text(descMore ? "收起" : "展开").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
    }

    // ---- 选集: 六列数字格(在看橙点橙字/已看绿勾) + 从头观看 ----
    private var epCols: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 8), count: 6) }
    private func epNo(_ v: VideoItem, _ i: Int) -> Int {
        let t = v.title
        let rng = NSRange(t.startIndex..., in: t)
        if let r = try? NSRegularExpression(pattern: #"第\s*(\d+)\s*集"#),
           let m = r.firstMatch(in: t, options: [], range: rng),
           let g = Range(m.range(at: 1), in: t), let n = Int(t[g]) { return n }
        if let r = try? NSRegularExpression(pattern: #"\d{1,4}"#),
           let m = r.firstMatch(in: t, options: [], range: rng),
           let g = Range(m.range(at: 0), in: t), let n = Int(t[g]) { return n }
        return i + 1
    }
    private var epBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("选集 · 全 \(eps.count) 集").font(.subheadline.weight(.semibold))
                Spacer()
                Button { epStart = 0; showEp = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill").font(.system(size: 10))
                        Text("从头观看").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().fill(Color.orange.opacity(0.14)))
                }
            }
            .padding(.horizontal, 14)
            LazyVGrid(columns: epCols, spacing: 8) {
                ForEach(Array(eps.enumerated()), id: \.element.id) { i, v in
                    Button { epStart = i; showEp = true } label: {
                        let played = ProgressStore.has(v.id)
                        let part = played && ProgressStore.get(v.id) > 2
                        return ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                            Text("\(epNo(v, i))").font(.system(size: 15, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(part ? Color.orange : Color.primary)
                        }
                        .frame(height: 42)
                        .overlay(alignment: .topTrailing) {
                            if part {
                                Circle().fill(Color.orange).frame(width: 6, height: 6).padding(4)
                            } else if played {
                                Image(systemName: "checkmark").font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(Color.green).padding(4)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(part ? Color.orange.opacity(0.55) : Color.primary.opacity(0.05),
                                          lineWidth: part ? 1 : 0.5))
                    }.buttonStyle(.plain)
                    .contextMenu {
                        Button { app.beginRename(v) } label: { Label("改名", systemImage: "pencil") }
                        Button(role: .destructive) { app.deleteVideo(v) } label: { Label("删除", systemImage: "trash") }
                    }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    // ---- 底部同系列横卡: 剥季号同源即同系列; 没有则"最近在追"接住 ----
    private var relatedSame: Bool {
        let key = LocalDramaKit.normKey(series.name)
        return app.dramaSeries.contains { $0.id != series.id && LocalDramaKit.normKey($0.name) == key }
    }
    private var related: [Series] {
        if relatedSame {
            let key = LocalDramaKit.normKey(series.name)
            return Array(app.dramaSeries.filter { $0.id != series.id && LocalDramaKit.normKey($0.name) == key }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(10))
        }
        return Array(app.dramaSeries.filter { $0.id != series.id }
            .sorted { LocalDramaKit.fdate($0.url) > LocalDramaKit.fdate($1.url) }.prefix(10))
    }
    private var relatedBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !related.isEmpty {
                Text(relatedSame ? "同系列" : "最近在追").font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(related) { s in
                            NavigationLink(value: s) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Color.clear
                                        .frame(width: 92, height: 130)
                                        .overlay { Group { if let c = s.cover { Thumb(url: c) } else { Color(white: 0.16) } }.scaledToFill() }
                                        .clipped()
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                                    Text(s.name).font(.system(size: 11, weight: .semibold))
                                        .lineLimit(1).frame(width: 92)
                                    Text("\(s.count) 集").font(.system(size: 9))
                                        .foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
    }
}
