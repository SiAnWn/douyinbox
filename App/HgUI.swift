import SwiftUI

// v1.10.211 UI 换皮第二步(dir-1 民国戏单 · 交接书 §2/§3): 公共件一套 + 自定义 tab 栏。
// 语法铁律: 朱砂只答「今日演码/选中/追看」; 描金只给策展位与线脚; 其余全纸墨。
// 直角 + 1.5px ink 描边 + paper2 底 = 卡片/按钮/输入框统一语汇; 圆角只留给胶囊与屏幕角。

// 描边盒: 直角 ink 描边 + paper2 底
struct HgDecoBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(HgTok.paper2)
            .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1.5))
    }
}
extension View {
    func decoBox() -> some View { modifier(HgDecoBox()) }
}

// 发丝进度: 3px 轨 ink15 + cin 填充; ≥90% 改 gold(看完语义)
struct HgHair: View {
    let frac: Double
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(HgTok.ink15)
                Rectangle().fill(frac >= 0.9 ? HgTok.gold : HgTok.cin)
                    .frame(width: max(0, min(frac, 1)) * geo.size.width)
            }
        }
        .frame(height: 3)
    }
}

// 菱形点: 栏标题前 7px 旋转 45°
struct HgDiamond: View {
    var size: CGFloat = 7
    var color: Color = HgTok.cin
    var body: some View {
        Rectangle().fill(color).frame(width: size, height: size).rotationEffect(.degrees(45))
    }
}

// 栏标题行: 菱形点 + 宋体粗 + gold 渐隐发丝 + 右灰小字口径
struct HgRailHead: View {
    let title: String
    var right: String = ""
    var body: some View {
        HStack(spacing: 6) {
            HgDiamond(size: 6)
            Text(title).font(HgFont.song(15)).bold().foregroundStyle(HgTok.ink)
            Rectangle()
                .fill(LinearGradient(colors: [HgTok.gold.opacity(0.55), HgTok.gold.opacity(0.0)],
                                     startPoint: .leading, endPoint: .trailing))
                .frame(height: 1)
            Spacer(minLength: 8)
            if !right.isEmpty {
                Text(right).font(.system(size: 10)).foregroundStyle(HgTok.ink55)
            }
        }
    }
}

// 朱砂方印: cin 方印 + 白宋体字 + ink 描边 + gold 1px 外环(演员头像/品牌点)
struct HgSeal: View {
    let text: String
    var size: CGFloat = 42
    var body: some View {
        ZStack {
            Rectangle().fill(HgTok.cin)
            Text(text).font(HgFont.song(size * 0.5)).bold().foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(Rectangle().strokeBorder(HgTok.ink, lineWidth: 1.5))
        .overlay(Rectangle().strokeBorder(HgTok.gold, lineWidth: 1).padding(-2.5))
    }
}

// 空区 watermark: 淡朱砂「勾」方印(12% 不透明度、-4°)——留白即构图
struct HgWatermark: View {
    var char: String = "勾"
    var body: some View {
        ZStack {
            Rectangle().strokeBorder(HgTok.cin, lineWidth: 3)
            Text(char).font(HgFont.song(96)).bold().foregroundStyle(HgTok.cin)
        }
        .frame(width: 140, height: 140)
        .rotationEffect(.degrees(-4))
        .opacity(0.12)
        .allowsHitTesting(false)
    }
}

// 戏单报头: 题签(宋体朱砂+墨绿错影 2px) + 副口径 + ink 底 gold 宋体日期条 + 斜 -4° 朱砂印
struct HgMasthead: View {
    let title: String
    let sub: String
    var onGear: (() -> Void)? = nil   // v1.10.212: 导航栏退休, 设置齿轮搬报头行
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(HgFont.song(24)).bold()
                        .foregroundStyle(HgTok.cin)
                        .shadow(color: HgTok.ink.opacity(0.45), radius: 0, x: 2, y: 2)
                    Text(sub).font(.system(size: 11)).foregroundStyle(HgTok.ink55)
                }
                Spacer(minLength: 8)
                ZStack {
                    Rectangle().fill(HgTok.cin)
                    Text("勾").font(HgFont.song(15)).bold().foregroundStyle(.white)
                }
                .frame(width: 30, height: 30)
                .rotationEffect(.degrees(-4))
                if let onGear {
                    Button(action: onGear) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16)).foregroundStyle(HgTok.ink55)
                    }
                }
            }
            HStack(spacing: 0) {
                Text(Self.dateLine)
                    .font(HgFont.song(11)).bold()
                    .foregroundStyle(HgTok.gold)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(HgTok.ink)
        }
    }
    // 民国纪年 + 当月份牌别名(正月…腊月); 数字逐位转中文
    static var dateLine: String {
        let cal = Calendar.current
        let y = cal.component(.year, from: Date()) - 1911
        let m = min(12, max(1, cal.component(.month, from: Date())))
        let map: [Character: Character] = ["0": "〇", "1": "一", "2": "二", "3": "三", "4": "四",
                                          "5": "五", "6": "六", "7": "七", "8": "八", "9": "九"]
        let cn = String(String(y).compactMap { map[$0] })
        let alias = ["正月", "二月", "三月", "四月", "五月", "六月",
                     "七月", "八月", "九月", "十月", "冬月", "腊月"]
        return "民国\(cn)年 · \(alias[m - 1])印"
    }
}

// ink 底纸色字小签(状态/待接类口径)
struct HgInkChip: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(HgTok.paper)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(HgTok.ink)
    }
}

// 月历选集格(交接书 §3.1): 30h 纸2 底 ink 描边; 选中=cin 填实+纸色数字+底部 gold 菱形;
// 已存=gold 描边+gold 底角标「存」。详情选集与 BatchSheet 选集共用(v216 接 BatchSheet)。
enum HgEpState { case normal, picked, saved }
struct HgEpisodeCell: View {
    let num: Int
    let state: HgEpState
    var body: some View {
        VStack(spacing: 2) {
            Spacer(minLength: 0)
            Text("\(num)")
                .font(HgFont.mono(13, weight: .semibold))
                .foregroundStyle(state == .picked ? HgTok.paper : HgTok.ink)
            if state == .picked {
                HgDiamond(size: 4, color: HgTok.gold)
            } else {
                Rectangle().fill(.clear).frame(width: 4, height: 4)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 30)
        .background(state == .picked ? HgTok.cin : HgTok.paper2)
        .overlay(Rectangle().strokeBorder(state == .saved ? HgTok.gold : HgTok.ink,
                                          lineWidth: state == .saved ? 1.5 : 1))
        .overlay(alignment: .topTrailing) {
            if state == .saved {
                Text("存")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(HgTok.paper)
                    .padding(.horizontal, 2).padding(.vertical, 1)
                    .background(HgTok.gold)
            }
        }
    }
}

// 自定义底栏: ink 底 + 2px gold 顶线; 选中格 = cin 底 + 纸色宋体字 + gold 菱形点。
// 跟现行 IA 四格走(藏在场·书架段); 沉浸态由 RootView safeAreaInset 条件隐藏。
struct HgTabBar: View {
    @EnvironmentObject var app: AppState
    private let cells: [(Tab, String)] = [(.pick, "拾"), (.feed, "坊"), (.play, "映"), (.theater, "场")]
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(HgTok.gold).frame(height: 2)
            HStack(spacing: 0) {
                ForEach(cells, id: \.0) { tab, label in
                    Button { app.selection = tab } label: {
                        VStack(spacing: 3) {
                            Text(label).font(HgFont.song(15)).bold().foregroundStyle(HgTok.paper)
                            if app.selection == tab {
                                HgDiamond(size: 5, color: HgTok.gold)
                            } else {
                                Rectangle().fill(.clear).frame(width: 5, height: 5)
                                    .rotationEffect(.degrees(45))
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(app.selection == tab ? HgTok.cin : Color.clear)
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topTrailing) {
                        if tab == .theater, app.subsBadge > 0 {
                            Text("\(app.subsBadge)")
                                .font(.system(size: 9, weight: .bold)).foregroundStyle(HgTok.paper)
                                .padding(3).background(HgTok.gold, in: Capsule())
                                .offset(x: -6, y: 4)
                        }
                    }
                }
            }
        }
        .background(HgTok.ink)
    }
}
