import SwiftUI
import UserNotifications

// Key 存本机（Engines.swift 的 KeyStore 读写），不写进代码/仓库
// ——别人拉仓库构建不会消耗你的额度
// Quota / CallStats 已移至 Engines.swift（灵动岛扩展也需要链接）

// v1.10.177 设置页体检重写:
// ① 红果两钮合并(重置匿名设备 与 线路急救包 本就一件事, 合一)
// ② 工具列改系统设置铭牌风(色板图标+两行说明), 尾巴三段长说明文字收进副行
// ③ 红果文案与时俱进(旧"出口被风控换节点即可"已实战证伪: 鲜号十分钟寿命才是真相)

private struct PlateIcon: View {
    let sys: String
    let color: Color
    var body: some View {
        // v1.10.217 dir-1: 铭牌改 ink 底描边方印谱系(直角), 功能色留作描边色
        Image(systemName: sys)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(HgTok.paper)
            .frame(width: 29, height: 29)
            .background(HgTok.ink)
            .overlay(Rectangle().strokeBorder(color, lineWidth: 1.5))
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppState
    @State private var engine = EngineStore.current
    @State private var dyjxInput = ""
    @State private var dlLanes = UserDefaults.standard.integer(forKey: "dlLanes") == 0 ? 2 : UserDefaults.standard.integer(forKey: "dlLanes")
    @State private var svInput = ""
    @State private var hgBusy = false
    @State private var hgMsg = ""
    @State private var metaMsg = ""
    @State private var metaBusy = false

    var body: some View {
        NavigationStack {
            Form {
                Section("解析引擎") {
                    Picker("引擎", selection: $engine) {
                        ForEach(Engine.allCases, id: \.self) { e in
                            Text(e.label).tag(e)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    Text("合集列表始终免费（公开接口）；批量原画仅 API 引擎支持。")
                        .font(.caption).foregroundStyle(.secondary)
                    // v1.10.159 拾页引擎卡迁居于此: 配额账本随引擎现身
                    if engine.isIfphp {
                        Text("用量：今日 \(CallStats.current().day)/\(CallStats.limits.day) · 本月 \(CallStats.current().month)/\(CallStats.limits.month)")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("当前引擎免费无配额，单条约 5~25 秒，仅支持抖音")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                // v1.10.186 盒账本体检: 大小/类数/上次落盘, 账本异动一眼见
                Section("盒账本") {
                    Text("进度/收藏/标签/最近观看都记在/Documents/box_ledger.json(与视频同领地, 版本更新不丢) · \(Ledger.diag)")
                        .font(.caption).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let dbg = UserDefaults.standard.string(forKey: "boxIslandDiag") {
                    Section("岛诊断") {
                        Text(dbg).font(.caption2).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                // v1.10.177 红果: 双钮合一 + 世界观更新
                Section("红果短剧") {
                    Button {
                        hgBusy = true
                        Task {
                            if let c = Hongguo.client { try? await c.resetDevice() }
                            HGCurrent.clearSoftBlock()
                            UserDefaults.standard.removeObject(forKey: "hgLiftDevice")
                            UserDefaults.standard.removeObject(forKey: "hgTtwid")
                            hgMsg = "鲜号已丢 · 熔断已解 · 门票已清；重试红果链接会自动注册新号（飞行模式开关一次换出口更稳）"
                            hgBusy = false
                        }
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("红果线路急救包")
                                Text("解除熔断 · 丢注册鲜号 · 清门票，一键重启红果身份")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { PlateIcon(sys: "cross.case.fill", color: .red) }
                    }
                    .disabled(hgBusy)
                    if !hgMsg.isEmpty { Text(hgMsg).font(.caption).foregroundStyle(.secondary) }
                    Text("红果走官方签名引擎，匿名即用：注册号只有约 10 分钟寿命，长剧批量中途会自动换号属正常；整批都空多半是该出口被分了风控桶，点上方急救包再试。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("工具") {
                    Picker("下载队列泳道(并发)", selection: $dlLanes) {   // v1.10.228 网速好开大点
                        Text("1 道").tag(1)
                        Text("2 道").tag(2)
                        Text("3 道").tag(3)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: dlLanes) { UserDefaults.standard.set($0, forKey: "dlLanes") }
                    NavigationLink {
                        BoxBrowserView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("内置浏览器")
                                Text("书签速达 · 长按存图 · 记住登录 · ✨ 图叻聚图")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { PlateIcon(sys: "globe", color: .blue) }
                    }
                    NavigationLink {
                        SniffView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("网页嗅探器")
                                Text("抖音短剧 1080p · 任意网页 m3u8/mp4 抓取入库")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { PlateIcon(sys: "dot.radiowaves.right", color: .purple) }
                    }
                    Button {
                        metaBusy = true
                        Task {
                            await SeriesMetaStore.backfill(app) { s in
                                Task { @MainActor in
                                    metaMsg = s
                                    if s.hasPrefix("补齐完成") { metaBusy = false }
                                }
                            }
                        }
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("补齐旧剧档案")
                                Text("演员 · 评分 · 分类 · 简介 · 官方封面，一部一次查询，匿名零配额")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { PlateIcon(sys: "person.2.badge.plus", color: HgAcc.c) }
                    }
                    .disabled(metaBusy)
                    NavigationLink {
                        DanmakuHelpView()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("弹幕工具箱")
                                Text("给旧剧补拉 / 换马甲重采加餐，全程离线，完成自动上屏")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { PlateIcon(sys: "text.bubble", color: .teal) }
                    }
                    if !metaMsg.isEmpty { Text(metaMsg).font(.caption).foregroundStyle(.secondary) }
                }
                Section("灵动岛") {
                    Toggle("切到后台时常驻待命", isOn: $app.islandOn)
                    Toggle("下载完工自动跳回抖音（单条/合集批量都算完工）", isOn: $app.autoReturn)
                    Toggle("下载完成发横幅通知", isOn: Binding(
                        get: { UserDefaults.standard.object(forKey: "doneNotify") as? Bool ?? true },
                        set: { v in
                            UserDefaults.standard.set(v, forKey: "doneNotify")
                            if v { UNUserNotificationCenter.current()
                                    .requestAuthorization(options: [.alert, .sound]) { _, _ in } }
                        }))
                    Text("岛状态词由系统择机刷新；横幅通知则当下即达。复制链接→点一下岛→勾栏自动解析、自动下最高画质、1.5秒后把你送回抖音，下载在后台继续。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("接口 Key（各产品独立，只存本机）") {
                    SecureField("抖音原画引擎 Key（dyjx）", text: $dyjxInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("保存 抖音 Key") { KeyStore.set(dyjxInput, for: .dyjx) }
                    SecureField("多平台引擎 Key（svparse）", text: $svInput)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("保存 多平台 Key") { KeyStore.set(svInput, for: .svparse) }
                    Text("当前：\(engine.label)")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                // v1.10.159 版本号从拾页脚缝迁来, 主屏从此干净
                Section("关于") {
                    LabeledContent("百宝箱", value: "v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") · build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")")
                        .font(.footnote)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .scrollContentBackground(.hidden)   // v1.10.218 dir-1: Form 系统灰底藏起
            .background(HgTok.paper)            // 宣纸底(行卡自带着色, 结构不动)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .onAppear {
                dyjxInput = KeyStore.value(for: .dyjx)
                svInput = KeyStore.value(for: .svparse)
            }
            .onChange(of: engine) { nv in EngineStore.current = nv }
        }
    }
}

// v1.10.177 弹幕两钮收进二级页(说明归位, 主列表不再拖三段长文)
private struct DanmakuHelpView: View {
    @EnvironmentObject var app: AppState
    @State private var busy = false
    @State private var msg = ""

    var body: some View {
        Form {
            Section("补拉缺失") {
                Button {
                    busy = true
                    Task {
                        await DanmakuStore.backfill(app) { s in
                            Task { @MainActor in
                                msg = s
                                if s.hasPrefix("弹幕补齐") { busy = false }
                            }
                        }
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("给旧剧补弹幕")
                            Text("只处理档案里没有弹幕的存量剧，每部约 2-5 分钟，中途退出已收部分已落盘")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { PlateIcon(sys: "text.bubble", color: .teal) }
                }
                .disabled(busy)
            }
            Section("换马甲重采") {
                Button {
                    busy = true
                    Task {
                        await DanmakuStore.reharvest(app) { s in
                            Task { @MainActor in
                                msg = s
                                if s.hasPrefix("重采完成") || s.hasPrefix("没有已有") { busy = false }
                            }
                        }
                    }
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("给已有弹幕加餐")
                            Text("服务器每台设备发不同套餐——逐部换马甲再榨一轮，新料去重增量并入（旧的永不丢），每部半分钟到几分钟")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { PlateIcon(sys: "arrow.triangle.2.circlepath", color: .teal) }
                }
                .disabled(busy)
            }
            if !msg.isEmpty {
                Section { Text(msg).font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                Text("弹幕随档案自动入库；拉完后坊里/观看全集自动飘，全程离线。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("弹幕工具箱")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden)   // v1.10.218 dir-1
        .background(HgTok.paper)
    }
}
