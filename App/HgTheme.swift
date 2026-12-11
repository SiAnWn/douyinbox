import SwiftUI

// v1.10.210 UI 换皮第一步(dir-1 民国戏单定稿 · UI-REDESIGN-HANDOFF.md §1/§2): 色 token 全量换装。
// 语法铁律: 朱砂只答「今日演码/选中/追看」; 描金只给策展位与线脚; 其余全纸墨。
// 旧映射零改动自动换谱: HgAcc.c→cin · HgAcc.deep→ink · HgAcc.dark→#14221C。
// 排行榜金银铜奖牌语义独立保留不入库。
enum HgTok {
    static let paper  = Color(red: 0xEF / 255.0, green: 0xE6 / 255.0, blue: 0xD0 / 255.0)   // 宣纸奶白: 全 App 底
    static let paper2 = Color(red: 0xF5 / 255.0, green: 0xEE / 255.0, blue: 0xDC / 255.0)   // 卡片底(描边盒/数据格)
    static let ink    = Color(red: 0x1E / 255.0, green: 0x3A / 255.0, blue: 0x34 / 255.0)   // 深墨绿: 主文字/tab 栏底/块面/选中段签底
    static let ink55  = ink.opacity(0.55)   // 次级文字
    static let ink15  = ink.opacity(0.15)   // 进度轨与发丝线
    static let cin    = Color(red: 0xA6 / 255.0, green: 0x32 / 255.0, blue: 0x3C / 255.0)   // 朱砂: 选中/进度填充/今日演码格/主按钮/解析钮
    static let gold   = Color(red: 0xC9 / 255.0, green: 0xA2 / 255.0, blue: 0x5C / 255.0)   // 描金: 策展位边框/tab 栏顶线/「更新」角标底/≥90% 进度
}

enum HgAcc {
    static let c = HgTok.cin        // 主 accent: 文本/徽标/按钮/选中态
    static let deep = HgTok.ink     // 渐变顶色/实心胶囊
}

// 字体 token(交接书 §2): 标题/剧名/印章＝宋体重; 数字＝等宽; 正文 PingFang 系统默认。
// 宋体: iOS 自带 Songti SC 恒在; 重字重由调用点 .bold()/.fontWeight 加(家族含 Bold 面)。
// 等宽: SF Mono(design .monospaced), 集号/热度/百分比/大小一律走它。
enum HgFont {
    static func song(_ size: CGFloat) -> Font { .custom("Songti SC", size: size) }
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// v1.10.220 dir-1: 水印印搬进 HgTheme——Models.swift 双 target 共编(主 App+扩展),
// HgUI.swift 不在扩展 target 源表, EmptyArt 引用 HgWatermark 必须住双 target 共享件。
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
