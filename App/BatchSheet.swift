import SwiftUI

struct BatchSheet: View {
    let mix: MixData
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var runner = BatchRunner()
    // v1.10.189: 老记忆值"短剧"自动映射新柜名"红果短剧"
    @State private var base = { let b = UserDefaults.standard.string(forKey: "batchBase") ?? "短剧"; return b == "短剧" ? "红果短剧" : b }()
    @State private var patchEp: MixEpisode?
    @State private var mode = -1   // 0 内嵌免费 1 多平台API(不限量) 2 抖音原画(配额)
    @State private var existing = 0
    @State private var subbed = false

    private var isWebEngine: Bool { EngineStore.current == .web }
    private var junkCount: Int { mix.eps.filter { $0.durMs > 0 && $0.durMs < 20_000 }.count }

    var body: some View {
        NavigationStack {
            Form {
                Section("合集") {
                    Text(mix.name).font(.headline)
                    Text("\(mix.eps.count) 集 · 本机已有 \(existing) 集 · 待下 \(mix.eps.count - existing - junkCount) 集"
                         + (junkCount > 0 ? "\n⚠️ \(junkCount) 集是官方卡片/预告碎料（已自动跳过，去抖音或红果 App 看）" : ""))
                        .font(.footnote).foregroundStyle(junkCount > 0 ? HgAcc.c : .secondary)
                }
                Section {
                    Button {
                        if subbed {
                            SubscriptionStore.remove(mix.id)
                        } else {
                            SubscriptionStore.add(mixID: mix.id, title: mix.name, base: base)
                        }
                        subbed.toggle()
                        app.loadSubs()
                    } label: {
                        Label(subbed ? "已订阅 · 点一下退订（打开App自动检测新集）"
                                     : "订阅此合集（自动发现新集，一键追更）",
                              systemImage: subbed ? "bell.fill" : "bell")
                    }
                    .foregroundStyle(subbed ? HgAcc.c : Color.accentColor)
                }
                Section("存放位置") {
                    Picker("位置", selection: $base) {
                        Text("红果短剧/\(mix.name)").tag("红果短剧")
                        Text("私密/\(mix.name)").tag("私密")
                    }
                    .pickerStyle(.inline)
                    .disabled(runner.phase == .running)
                }
                Section("下载模式") {
                    if isWebEngine {
                        Text("浏览器引擎：批量走免费内嵌地址（约720p，不耗配额）")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Picker("模式", selection: $mode) {
                            Text("多平台 API（svparse·不限量·默认·吃卡片自动退内嵌）").tag(1)
                            Text("免费快速（内嵌，0 配额·实测下发完整正片）").tag(0)
                            Text("抖音原画（每集 1 次配额）").tag(2)
                        }
                        .pickerStyle(.inline)
                        .disabled(runner.phase == .running)
                    }
                }
                Section("进度") {
                    ProgressView(value: Double(min(runner.got + runner.failed, max(runner.total, 1))),
                                 total: Double(max(runner.total, 1)))
                    Text(runner.current.isEmpty ? "待开始" : runner.current)
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("已下 \(runner.got) · 跳过 \(runner.skipped) · 碎料拒收 \(runner.junk) · 失败 \(runner.failed)")
                        .font(.footnote).foregroundStyle(.secondary)
                    if runner.skipped > 0 {
                        // v1.10.232 用户真机困惑"跳过3集是不是记录没清": 跳过=续传语义, 说人话
                        Text("跳过 = 那几集文件还在盘上(续传不重下)；想重下先去文件 App 删对应文件")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    switch runner.phase {
                    case .ready:
                        Button("开始批量（补下缺失集）") {
                            UserDefaults.standard.set(base, forKey: "batchBase")
                            Task { await runner.start(mix: mix, base: base,
                                useEngine: (mode == 1 || mode == 2) && !isWebEngine,
                                folderName: mix.name,
                                apiEngine: mode == 1 ? .svparse : (mode == 2 ? .dyjx : nil),
                                onFinish: {
                                    app.refreshDramaSeries(); app.refreshPrivateSeries(); app.refresh()
                                    // v1.10.135 批量完工弹回抖音继续下一条(开关统管)
                                    if app.autoReturn {
                                        Task { @MainActor in
                                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                                            ParseView.launchDouyin()
                                        }
                                    }
                                }) }
                        }
                        NavigationLink {
                            SniffAutoView(eps: mix.eps, base: base, mixID: mix.id, folder: mix.name)
                                .environmentObject(app)
                        } label: {
                            Label("整剧 1080 自动补漏（嗅探流水线）", systemImage: "robot")
                        }
                    case .running:
                        Button("停止", role: .destructive) { runner.cancel() }
                    case .done:
                        Text("完成：下 \(runner.got) 集，跳过 \(runner.skipped) 集"
                             + (runner.junk > 0 ? "，碎料拒收 \(runner.junk) 集（这几集抖音只下发卡片，去红果App看）" : "")
                             + (runner.switched ? "，连吃两集卡片已自动转内嵌跑完" : "")
                             + (runner.failed > 0 ? "，失败 \(runner.failed) 集" : "")).font(.callout)
                        if !runner.junkEps.isEmpty {
                            Text("碎料缺集（\(runner.junkEps.count) 集）· 逐集点开浏览器补漏：")
                                .font(.footnote).bold().foregroundStyle(HgAcc.c)
                            ForEach(runner.junkEps) { ep in
                                Button {
                                    patchEp = ep
                                } label: {
                                    HStack {
                                        Text("第 \(ep.num) 集 · \(String(ep.title.prefix(20)))")
                                            .font(.callout)
                                        Spacer()
                                        Image(systemName: "play.rectangle.on.rectangle")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                        }
                        NavigationLink {
                            SniffAutoView(eps: mix.eps, base: base, mixID: mix.id, folder: mix.name)
                                .environmentObject(app)
                        } label: {
                            Label("一键流水线补漏（只嗅缺的，1080）", systemImage: "robot")
                        }
                        Button("完成") { dismiss() }
                    case .failed:
                        Text(runner.current).font(.callout)
                        Button("完成") { dismiss() }
                    }
                }
            }
            .navigationTitle("合集批量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { if runner.phase != .running { dismiss() } }
                }
            }
            .fullScreenCover(item: $patchEp) { ep in
                SniffView(seed: "https://www.douyin.com/video/\(ep.id)", desktop: true)
                    .environmentObject(app)
            }
            .onAppear {
                let rec = MixManifest.map(mix.id)
                existing = rec.values.filter { SavePaths.exists(rel: $0) }.count
                // v1.10.179 批量默认扛多平台API(svparse 不限量)；浏览器引擎或没配 svparse key 退内嵌
                if mode < 0 { mode = (!isWebEngine && !KeyStore.value(for: .svparse).isEmpty) ? 1 : 0 }
                subbed = SubscriptionStore.exists(mix.id)
            }
        }
    }
}
