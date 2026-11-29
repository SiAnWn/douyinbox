import SwiftUI

// MARK: - 藏（本地仓库）：影｜剧｜音｜★｜私 (v1.10.104 IA 终局: 藏退 tab 收进场书架入口,
// 画段让位 QuickPic 外部项目(图仍在 Documents/画廊/ 一张不丢); 剧段=原场·书架 DramaView 并入)

struct StashHubView: View {
    @EnvironmentObject var app: AppState
    @State private var seg = 0

    var body: some View {
        // v1.10.104 摘掉自带 NavigationStack: 现在挂在场栈里(push 目的地), 防双层套娃
        VStack(spacing: 0) {
            // v1.10.165 分栏大字化(用户"164 两格挤左边不够大气"): 影/剧各占半屏 18 大字
            // + 橙下划线; 更多缩成右端小圆钮, 配角段激活时圆钮变橙底白字段名一点即切
            HStack(spacing: 0) {
                bigTab("影", 0)
                bigTab("剧", 1)
                Menu {
                    Button { seg = 0 } label: { menuRow("影片", seg == 0) }
                    Button { seg = 1 } label: { menuRow("短剧", seg == 1) }
                    Divider()
                    Button { seg = 2 } label: { menuRow("音频", seg == 2) }
                    Button { seg = 3 } label: { menuRow("收藏", seg == 3) }
                    Button { seg = 4 } label: { menuRow("私密", seg == 4) }
                } label: {
                    ZStack {
                        Circle()
                            .fill(seg >= 2 ? Color.orange : Color.gray.opacity(0.14))
                            .frame(width: 34, height: 34)
                        if seg >= 2 {
                            Text(backSegName).font(.system(size: 14, weight: .heavy))
                                .foregroundStyle(.white)
                        } else {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.trailing, 14)
            }
            .padding(.top, 6)
            .padding(.bottom, 2)

            Group {
                switch seg {
                case 0: LibraryView(kind: 0)
                case 1: DramaView()
                case 2: LibraryView(kind: 2)
                case 3: LibraryView(kind: 3)
                case 4: PrivateView()
                default: LibraryView(kind: 0)
                }
            }
        }
        .navigationTitle("藏")
        .navigationBarTitleDisplayMode(.inline)
    }

    // 半屏大字档: 选中=黑体大字+橙下划线, 未选=灰字无杠(小红书/红果大分栏语系)
    private func bigTab(_ name: String, _ tag: Int) -> some View {
        Button { seg = tag } label: {
            VStack(spacing: 7) {
                Text(name).font(.system(size: 18, weight: seg == tag ? .bold : .medium))
                    .foregroundStyle(seg == tag ? Color.primary : Color.secondary)
                Capsule()
                    .fill(seg == tag ? Color.orange : Color.clear)
                    .frame(width: 22, height: 3)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func menuRow(_ name: String, _ on: Bool) -> some View {
        HStack { Text(name); if on { Image(systemName: "checkmark") } }
    }
    private var backSegName: String {
        switch seg { case 2: return "音"; case 3: return "★"; case 4: return "私"; default: return "更多" }
    }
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

