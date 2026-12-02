import SwiftUI

// v1.10.195 全盒 accent 换装: 橙语言 → 绛红（用户钦点绛红绒幕同系）。
// 主 accent 取绒幕光晕色 C22A3F（深底可读）；大卡渐变沿用投币口 A32436→4A0D18 同谱。
// 排行榜金银铜 numeralColor 是奖牌语义，独立保留不入库。
enum HgAcc {
    static let c = Color(red: 194.0 / 255.0, green: 42.0 / 255.0, blue: 63.0 / 255.0)      // 主 accent: 文本/徽标/按钮/选中态
    static let deep = Color(red: 163.0 / 255.0, green: 36.0 / 255.0, blue: 54.0 / 255.0)   // 绛红: 渐变顶色/实心胶囊
    static let dark = Color(red: 74.0 / 255.0, green: 13.0 / 255.0, blue: 24.0 / 255.0)    // 最暗绛红: 渐变底色
}
