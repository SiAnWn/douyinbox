# 勾栏 · dir-1 民国戏单 —— 定稿设计说明（SwiftUI 照做参考）

定稿依据：direction-approved.md（用户原话「dir-1 民国戏单」）。
原型：design-demos/dir-1-final.html（单文件可交互）；截图 shots/dir-1.png。
本说明只描述设计 token 与组件语法；**不动代码**——照做进 SwiftUI 是下一步的事。

## 1 · 色 token（替换 HgTheme.swift 的 HgAcc 三件套）
| token | 值 | 用途 |
|---|---|---|
| paper | #EFE6D0 | 宣纸奶白：全 App 底 |
| paper2 | #F5EEDC | 卡片底（deco-box / 数据格） |
| ink | #1E3A34 | 深墨绿：文字主色、tab 栏底、块面、已选段签底 |
| ink55 / ink15 | ink 55% / 15% | 次级文字 / 进度轨与发丝线 |
| cin | #A6323C | 朱砂：选中态、进度填充、今日演码格、主按钮、解析钮 |
| gold | #C9A25C | 描金：策展位边框、tab 栏顶线、「更新」角标底、≥90% 进度 |
| 旧映射 | HgAcc.c→cin · HgAcc.deep→ink · HgAcc.dark→#14221C | 排行榜金银铜奖牌语义保留不入库 |
语法铁律：朱砂只答「今日演码 / 选中 / 追看」；描金只给策展位与线脚；其余全纸墨。

## 2 · 字
- display／标题／印章：宋体重（Songti SC → STSong → serif fallback），板头与剧名带 **墨绿错影 2px**（text shadow）。
- 数字（集号/热度/百分比/大小）：等宽（Menlo → SF Mono → monospace）。
- 正文：PingFang SC；标签 10–12px、正文 ≥12px（手机内），板面标签 ≥14px。
- 竖排仅用于剧名签与印文签类场景（writing-mode 等价：SwiftUI 里用 rotated Text 或竖排 frame）。

## 3 · 形与线
- 卡片/按钮/输入框＝**直角** + 1.5px ink 描边 + paper2 底（deco-box）；圆角只留给胶囊标签（dtags）与屏幕角。
- 进度＝3px 轨 ink15 + 填充 cin；≥90% 改 gold（「看完」语义）。
- tab 栏＝ink 底 + 2px gold 顶线；选中格＝cin 底 + 纸色字 + gold 菱形点；坊沉浸态用 float 版（ink 72% + gold 1px 边 + blur）。
- 段签（影|音|藏|画|私）＝ink 描边直角盒；选中＝ink 底 + paper 字 + 1px gold 内边。
- 装饰母题：菱形点（sec 标题前 7px 旋转 45°）、阶梯角、细放射线（板面氛围 ≤7%）；App 内只用菱形点与描边，不上放射线。

## 4 · 签名组件（值得照做的四处）
1. **月历选集格** EpisodeCalendar：6 列数字格；格＝30h paper2 底 ink 描边；追看格＝cin 填实 + 纸色数字 + 底部 gold 菱形；「更新」格＝gold 描边 + gold 底角标；卷切换（卷一/卷二）在格阵右上。
2. **朱砂方印**：演员头像＝42pt cin 方印 + 白宋体姓氏 + ink 描边 + gold 1px 外环（替代圆照片头像——戏单语汇里人是名号不是脸）；主按钮「整剧下载 · 96 集」＝cin 直角块纸色字。
3. **戏单报头**（拾/场页头与板头）：题签 cartouche + 日期条（ink 底 gold 宋体「民国廿五年 · 孟冬印」式样，App 内可换当日干支）+ 斜 -4° 朱砂印。
4. **空区印 watermark**：列表页空区放淡朱砂「勾」方印水印（12% 不透明度、-4°）——留白即构图，不让页面显得没渲染完。

## 5 · 逐屏映射（功能不变、只换皮）
- **拾 ParseView**：linkrow＝deco-box 输入 + cin「解析」；statusline＝ink 底 label（已解析/待接）+ 纸色字；quota＝ink chip + gold 等宽数字；接着看卡＝tcard（缩略图 1.5px ink 边 + 剧名 + 集/百分比等宽 + 进度 hair；≥90% 挂 gold + 「全24集存✓」ink 底 gold 字 chip）；容器占用/齿轮收 footline 一行。
- **坊 TheaterFeed**：满幅 bleed + ink 渐变 scrim（顶 .42 → 底 .78）；feedbar＝剧名宋体纸色 + 「第 X 集 · 全 N 集」等宽 + 右 gold「观看全集 ›」+ 34% 式 cin 进度 hair；弹幕＝纸色字 + ink 描影 linear 飘屏；双击暂停徽标＝ink55 圆 + 白细环。
- **映 PlayerView**：续播大卡＝deco-box + 缩略 + 剧名 + 「看到 EP12 · 68% · 昨天十一点」等宽；最近两行＝剧名 + hair + 右等宽 EP/百分比；「看一半」分率＝细线百分比。
- **藏 LibraryView**：段签行 + 双列 pcard（1.5px ink 边海报 + 右下 ink85 底纸色等宽「594 MB · 1080P」小标 + 左上「在追」cin 小标）；多选＝22px cin 勾角标（纸色勾 + 1.5px 纸环）+ selbar（ink 底 gold 顶线 + 「已选 N · 存匣/删除/取消」）。
- **场 TheaterHub**：hero＝满幅 + 渐变 + 宋体纸色剧名 + cin「今夜开演」胶囊；rail 标题＝菱形点 + 宋体粗 + gold 渐隐发丝 + 右灰小字口径；卡＝pcard；搜索＝deco-box + 墨绿圈朱砂柄放大镜。
- **详情**：dhead 满幅渐隐入 paper + 左上 kind 胶囊（ink72 底 gold 字「古装 · 复仇 · 权谋」）；剧名宋体错影；dmeta 三格（评分/热度/集全）ink 边 paper2 底等宽数字（热度 cin）；dtags 胶囊；简介 ink 两行折叠；选集＝月历格；演员＝方印；主按钮 cin。

## 6 · 动效
弹幕 linear translateX 横穿（9–12s/条，负 delay 开场即在屏）；暂停徽标 fade；卡片 hover/press 位移 1px；sheet 自底上滑 + gold 顶线；月历格选中态 120ms ease 填色。坊双击与连播逻辑沿用现行（不动行为）。

## 7 · 素材与资产
App icon 不动；展示板头用 icon 圆角小方做品牌点。海报一律真图（CoverBank 现有链路），卡面 3 列改 2 列竖卡（戏单版式需要更大封面）。

## 8 · 照做顺序建议
① HgTheme token 换装 → ② 公共件（deco-box / hair / tabbar / 段签 / 菱形点）→ ③ 拾+藏 → ④ 场+详情（含月历格与方印）→ ⑤ 坊+映打磨。每步一版本、真机验一版（沿用现行「一小步一版本」纪律）。

## 9 · 交付物清单
- dir-1.html（可编辑源）/ dir-1-final.html（base64 单文件，双击可开）
- shots/dir-1.png（1560×2340 全板）+ 局部件裁切 c1-*.png
- directions.md（六卡）/ spec.md / product-facts.md / polish-log.md / direction-approved.md
- 备选未做完整版：绒幕镜框台 / Infuse 环境幕布墙 / 茶馆 bento（要补做说一声）
- 注：本机无 python playwright，design_lint check/compare 与 ledger add 跳过，
  打磨环以 Edge headless 全板截图肉眼替代（已记 polish-log.md）。