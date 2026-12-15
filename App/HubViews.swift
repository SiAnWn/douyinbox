import SwiftUI

// MARK: - 藏（本地仓库）：影｜剧｜音｜★｜私 (v1.10.104 IA 终局: 藏退 tab 收进场书架入口,
// 画段让位 QuickPic 外部项目(图仍在 Documents/画廊/ 一张不丢); 剧段=原场·书架 DramaView 并入)

struct StashHubView: View {
    @EnvironmentObject var app: AppState
    @State private var seg = 0
    // v1.10.180 五段页签字面
    // v1.10.187 用户点单: 画廊回銮(图一直在Documents/画廊/一张没丢), 音频段谢幕
    // (提取音频功能保留, m4a 照生成存视频同目录, 只是 app 内不再列表展示, 文件App可见)
    private let segNames = ["影", "剧", "画", "藏", "私", "网"]   // v1.10.226 「网」段=局域网直播入口

    var body: some View {
        // v1.10.104 摘掉自带 NavigationStack: 现在挂在场栈里(push 目的地), 防双层套娃
        VStack(spacing: 0) {
            // v1.10.214 dir-1 段签: ink 描边直角盒一排; 选中 = ink 底 + 纸色宋体字 + 1px gold 内边
            HStack(spacing: 6) {
                ForEach(0..<6, id: \.self) { i in
                    Button {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { seg = i }
                    } label: {
                        Text(segNames[i])
                            .font(HgFont.song(14)).bold()
                            .foregroundStyle(seg == i ? HgTok.paper : HgTok.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(seg == i ? HgTok.ink : HgTok.paper2)
                            .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1.5))
                            .overlay {
                                if seg == i {
                                    Rectangle().strokeBorder(HgTok.gold, lineWidth: 1).padding(2)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 8)

            Group {
                switch seg {
                case 0: LibraryView(kind: 0)
                case 1: DramaView()
                case 2: GalleryHomeView()   // v1.10.187 画廊段回銮(图叻所存图集在此见)
                case 3: LibraryView(kind: 3)
                case 4: PrivateView()
                case 5: LanView()   // v1.10.226 局域网直播(PC 端 lan_server.py 配套)
                default: LibraryView(kind: 0)
                }
            }
        }
        .background(HgTok.paper)   // v1.10.214 dir-1: 宣纸底
        // v1.10.189 段切走即落锁: 画廊/私密切走再回来必须重新面容(与"离开即锁"同纪律)
        .onChange(of: seg) { s in
            if s != 2 { app.galleryUnlocked = false }
            if s != 4 { app.privateUnlocked = false }
        }
        .navigationTitle("藏")
        .navigationBarTitleDisplayMode(.inline)
    }

    // v1.10.180 bigTab/menuRow/backSegName 退役: 五段胶囊滑条接管
}


struct GalleryAboutView: View {
    var body: some View {
        List {
            Section("图叻 · 网页图集引擎（P1/P2）") {
                Label("粘贴任意图集页链接 → 自动聚集全部分页大图 → 批量入库", systemImage: "wand.and.stars")
                Label("规则库驱动：770+ 站点选择器开箱即用（MIT 授权）", systemImage: "list.bullet.rectangle")
                Label("未收录站点走通用聚图兜底，WordPress 系通吃", systemImage: "square.stack.3d.up")
                Label("规则文件独立更新，不随 app 发版", systemImage: "arrow.triangle.2.circlepath")
            }
            Section("画廊分区") {
                Label("写真/图集统一存放，滑动看图", systemImage: "photo.on.rectangle")
                Label("敏感内容可直存私密区（FaceID）", systemImage: "lock.circle")
            }
        }
        .navigationTitle("图叻计划")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 匣（百宝匣）：内置浏览器柜（占位橱窗已清空）

