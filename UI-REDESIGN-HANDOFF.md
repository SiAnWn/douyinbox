# 勾栏 UI 换皮交接书 · dir-1 民国戏单（定稿 2026-12-10）

> 给接手写 SwiftUI 的会话：本文件自包含。读完即可开工；视觉真目在原型 html 与截图（见 §9）。
> 用户原话边界：「根据这个app功能重新设计UI，不要动代码，只是重新设计ui」→ 设计已定稿（用户三向选择题选「dir-1 民国戏单」）；
> 你现在拿到的任务＝**照本设计改 App 的皮**：只改外观组件与 token，不改行为／IA／手势／下载管线。

## 0 · 仓库与现状
- 仓库：`D:\AI\projects\douyinbox`（SwiftUI，xcodegen + xcodebuild，CI iOS **17 SDK 天花板**：新 API 先想可用性）。
- 五 tab IA（不动）：拾｜坊｜映｜藏｜场 ＝ `ParseView.swift` / `TheaterFeed.swift` / `PlayerView.swift` / `LibraryView.swift` / `TheaterHub.swift`；剧详情在 TheaterHub 内；设置＝`Settings.swift`（从拾齿轮 sheet 进）；主题色现居 `HgTheme.swift` 的 `HgAcc` 三件套（v1.10.195 绛红系，**本设计替换它**）。
- 图标、岛、Widget 资产不动。
- 仓库铁律（照旧遵守）：版本升号＝project.yml 的 MARKETING/CURRENT ＋ 主 App info.properties 两键 ＋ Share/Island properties 两处，共 5 行一起改；commit 消息含中文写文件走 `git commit -F`；一小步一版本、真机验一版。

## 1 · 色 token（替换 HgAcc）
| token | 值 | 用途 |
|---|---|---|
| paper | #EFE6D0 | 宣纸奶白，全 App 底 |
| paper2 | #F5EEDC | 卡片底（描边盒／数据格） |
| ink | #1E3A34 | 深墨绿：主文字、tab 栏底、块面、选中段签底 |
| ink55 / ink15 | ink 55% / 15% | 次级文字／进度轨与发丝线 |
| cin | #A6323C | 朱砂：选中态、进度填充、今日演码格、主按钮、解析钮 |
| gold | #C9A25C | 描金：策展位边框、tab 栏顶线、「更新」角标底、≥90% 进度 |
旧映射：`HgAcc.c→cin`、`HgAcc.deep→ink`、`HgAcc.dark→#14221C`。排行榜金银铜奖牌语义保留、不入库。
语法铁律：**朱砂只答「今日演码／选中／追看」；描金只给策展位与线脚**；其余全纸墨。

## 2 · 字与形
- 标题／剧名／印章：宋体重（Songti SC → STSong → serif），板头与剧名带墨绿错影 2px。
- 数字（集号／热度／百分比／大小）：等宽（Menlo → SF Mono → monospace）。正文 PingFang。
- 卡片／按钮／输入框＝**直角** + 1.5px ink 描边 + paper2 底；圆角只留给胶囊标签与屏幕角。
- 进度＝3px 轨 ink15 + cin 填充；≥90% 改 gold（看完语义）。
- tab 栏＝ink 底 + 2px gold 顶线；选中格＝cin 底 + 纸色字 + gold 菱形点；坊沉浸态 float 版（ink 72% + gold 1px 边 + blur）。
- 段签（影|音|藏|画|私）＝ink 描边直角盒；选中＝ink 底 + paper 字 + 1px gold 内边。
- 装饰母题只上：菱形点（栏标题前 7px 旋转 45°）、描边、阶梯角；放射线不上 App 内。

## 3 · 签名组件（四处，值得做成公共 View）
1. **月历选集格** `EpisodeCalendar`：6 列数字格；格 30h paper2 底 ink 描边；追看格＝cin 填实 + 纸色数字 + 底部 gold 菱形；「更新」格＝gold 描边 + gold 底角标；卷切换在格阵右上。详情选集与 BatchSheet 选集共用。
2. **朱砂方印** `SealSquare`：42pt cin 方印 + 白宋体姓氏 + ink 描边 + gold 1px 外环；详情演员头像用它（替代圆照片）；「整剧下载 · N 集」主按钮＝cin 直角块纸色字同谱。
3. **戏单报头**：题签 cartouche + 日期条（ink 底 gold 宋体，如「民国廿五年 · 孟冬印」式样，App 内可换当日干支）+ 斜 -4° 朱砂印；用于拾/场页头。
4. **空区印 watermark**：列表页空区淡朱砂「勾」方印（12% 不透明度、-4°）——留白即构图。

## 4 · 逐屏改皮清单（功能名与行为全不动）
- **拾 ParseView**：linkrow＝描边盒输入 + cin「解析」钮；statusline＝ink 底 label（已解析/待接）+ 纸色字；quota＝ink chip + gold 等宽数字；接着看卡＝缩略图 1.5px ink 边 + 剧名 + 集/百分比等宽 + 进度 hair（≥90% gold + 「全24集存✓」ink 底 gold 字 chip）；容器占用/齿轮收一行 footline；空区 watermark。
- **坊 TheaterFeed**：满幅 + ink 渐变 scrim（顶 .42 → 底 .78）；feedbar＝剧名宋体纸色 + 「第 X 集 · 全 N 集」等宽 + 右 gold「观看全集 ›」+ cin 进度 hair；弹幕＝纸色字 + ink 描影飘屏（沿用 DanmakuView 层）；双击暂停徽标＝ink55 圆 + 白细环。手势定律照旧（边缘横滑显隐、双击暂停、simultaneous 不碰）。
- **映 PlayerView**：续播大卡＝描边盒 + 缩略 + 剧名 + 「看到 EP12 · 68% · 昨天十一点」等宽；最近两行＝剧名 + hair + 右等宽 EP/百分比；分率细线。
- **藏 LibraryView**：段签行 + 双列竖卡（1.5px ink 边海报 + 右下 ink85 底纸色等宽「594 MB · 1080P」小标 + 左上「在追」cin 小标）；多选＝22px cin 勾角标（纸色勾 + 1.5px 纸环）+ selbar（ink 底 gold 顶线）。卡面从 3 列改 **2 列**（戏单版式要更大封面）。
- **场 TheaterHub**：hero＝满幅 + 渐变 + 宋体纸色剧名 + cin「今夜开演」胶囊；rail 标题＝菱形点 + 宋体粗 + gold 渐隐发丝 + 右灰小字口径；卡同上；搜索＝描边盒 + 墨绿圈朱砂柄放大镜。导航铁律照旧（Route 值跳转、就近注册 destination）。
- **详情**：头图满幅渐隐入 paper + 左上 kind 胶囊（ink72 底 gold 字）；剧名宋体错影；三格数据（评分/热度/集全）ink 边 paper2 底等宽（热度 cin）；标签胶囊 ink 边；简介 ink 两行折叠；选集＝月历格；演员＝方印；主按钮 cin。
- **设置 Settings**：铭牌 PlateIcon 改 ink 底描边方印谱系（色板保留功能色），其余结构不动。

## 5 · 嗓音（文案口气，戏单腔）
「牌毕 · 按牌期赴约」「今夜演码 · EP23」「待接 · 链接已候剪贴板」「藏 · 八十二部」「观看全集 ›」。空态不卖萌：一句口径小字即可（例「今晚不催更，队列安静」）。

## 6 · 动效
弹幕 linear 横穿 9–12s/条（负 delay 开场即在屏）；暂停徽标 fade；卡片 press 位移 1px；sheet 自底上滑 + gold 顶线；月历格选中 120ms ease 填色。不新增全局动画。

## 7 · 验收真机重点
岛一键流回归（拾当默认页后 ParseView onAppear 兜剪贴板）、坊四件套（竖滑/唤回 tab/连播/单响 registry）、藏多选与标签、详情发车回拾。换皮不碰 AVPlayerRegistry / KeepAlive / Ledger。

## 8 · 建议顺序
① HgTheme token 换装 → ② 公共件（描边盒/hair/tabbar/段签/菱形点/方印/月历格）→ ③ 拾+藏 → ④ 场+详情 → ⑤ 坊+映打磨。每步一版本。

## 9 · 参考索引（绝对路径，同机）
- 可交互原型（双击开，六台手机可点）：`D:\AI\projects\douyinbox\design-demos\dir-1-final.html`（可编辑源 `dir-1.html`）
- 全板截图 1560×2340：`D:\AI\projects\douyinbox\design-demos\shots\dir-1.png`；局部件裁切 `shots\c1-pick.png` / `c1-fang.png` / `c1-detail.png`
- 设计细节稿：`D:\AI\projects\douyinbox\design-demos\design-spec-dir1.md`（本文件的扩展版，含更多逐屏细节）
- 过程档案：`design-demos\` 下 `directions.md`（六方向卡）/ `direction-approved.md`（用户选择）/ `polish-log.md`（打磨记录）/ `product-facts.md`（app 功能事实）
- 海报真图源（卡面素材链路参考）：`design-demos\img\`（cover01/02 + `_staging\` 开放许可照片）