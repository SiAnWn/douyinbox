import SwiftUI
import AVFoundation

// v1.10.226 局域网直播: PC 端 tools/lan_server.py  serve 视频目录(标准库 HTTP + Range 206),
// 手机侧(同一局域网)在 场→书架→「网」段 浏览目录、点片直接串流播放(可拖进度)。
// 语法循 dir-1 纸墨: 地址行描边盒 / 目录行折页 / 视频行等宽体积; 播放层复用全盒播放器组件。

private struct LanList: Decodable {
    let dirs: [String]
    let files: [LanFile]
    struct LanFile: Decodable { let name: String; let size: Int }
}

private struct LanPlay: Identifiable {
    let id = UUID()
    let url: URL
}

struct LanView: View {
    @State private var host = UserDefaults.standard.string(forKey: "lanHost") ?? ""
    @State private var port = UserDefaults.standard.string(forKey: "lanPort") ?? "8765"
    @State private var path = ""
    @State private var list: LanList?
    @State private var busy = false
    @State private var errMsg = ""
    @State private var play: LanPlay?

    private var segments: [String] {
        path.isEmpty ? [] : path.split(separator: "/").map(String.init)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("电脑 IP(如 192.168.1.5)", text: $host)
                    .font(HgFont.mono(12)).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("端口", text: $port)
                    .font(HgFont.mono(12)).frame(width: 60)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.numberPad)
                Button { connect() } label: {
                    Text(busy ? "连接中…" : "连接").font(HgFont.song(13)).bold()
                        .foregroundStyle(HgTok.paper)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(HgTok.cin)
                }
            }
            .padding(10).decoBox()
            .padding(.horizontal, 14)

            HStack(spacing: 4) {
                Button(path.isEmpty ? "根目录" : segments[0]) {
                    path = segments.count > 1 ? segments.prefix(segments.count - 1).joined(separator: "/") : ""
                    Task { await load() }
                }
                .font(.system(size: 12)).foregroundStyle(HgTok.ink55)
                ForEach(Array(segments.enumerated()), id: \.offset) { i, seg in
                    if i > 0 {
                        Text("/").font(.system(size: 12)).foregroundStyle(HgTok.ink55)
                        Button(seg) {
                            path = segments.prefix(i + 1).joined(separator: "/")
                            Task { await load() }
                        }
                        .font(.system(size: 12)).foregroundStyle(HgTok.ink)
                    }
                }
                Spacer()
                if !errMsg.isEmpty {
                    Text(errMsg).font(.system(size: 11)).foregroundStyle(HgTok.cin).lineLimit(1)
                }
            }
            .padding(.horizontal, 16)

            ScrollView {
                LazyVStack(spacing: 8) {
                    if let l = list {
                        ForEach(l.dirs, id: \.self) { d in
                            Button {
                                path = path.isEmpty ? d : path + "/" + d
                                Task { await load() }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.fill").foregroundStyle(HgTok.ink55)
                                    Text(d).font(.system(size: 13, weight: .semibold))
                                        .foregroundStyle(HgTok.ink).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11)).foregroundStyle(HgTok.ink55)
                                }
                                .padding(10).decoBox()
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 14)
                        }
                        ForEach(l.files, id: \.name) { f in
                            Button { playFile(f) } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "play.rectangle.fill").foregroundStyle(HgTok.cin)
                                    Text(f.name).font(.system(size: 13))
                                        .foregroundStyle(HgTok.ink).lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(Naming.fmtSize(f.size))
                                        .font(HgFont.mono(10)).foregroundStyle(HgTok.ink55)
                                }
                                .padding(10).decoBox()
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 14)
                        }
                        if l.dirs.isEmpty, l.files.isEmpty {
                            Text("此目录为空").font(.system(size: 12))
                                .foregroundStyle(HgTok.ink55).padding(.vertical, 20)
                        }
                    } else if errMsg.isEmpty {
                        Text("PC 端先跑 lan_server.py --root 视频目录, 这里填 IP 连接")
                            .font(.system(size: 12)).multilineTextAlignment(.center)
                            .foregroundStyle(HgTok.ink55).padding(.vertical, 20).padding(.horizontal, 24)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.top, 8)
        .background(HgTok.paper)
        .fullScreenCover(item: $play) { LanPlayerView(url: $0.url) }
    }

    private func connect() {
        UserDefaults.standard.set(host, forKey: "lanHost")
        UserDefaults.standard.set(port, forKey: "lanPort")
        path = ""
        Task { await load() }
    }

    private func load() async {
        busy = true
        errMsg = ""
        defer { busy = false }
        guard let base = URL(string: "http://\(host):\(port)") else {
            errMsg = "地址格式不对"; list = nil; return
        }
        var comp = URLComponents(url: base.appendingPathComponent("api/list"), resolvingAgainstBaseURL: false)
        comp?.queryItems = [URLQueryItem(name: "path", value: path)]
        guard let u = comp?.url else { return }
        do {
            let (data, resp) = try await URLSession.shared.data(from: u)
            if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
                errMsg = "HTTP \(http.statusCode)"; list = nil; return
            }
            list = try JSONDecoder().decode(LanList.self, from: data)
        } catch {
            errMsg = "连不上: " + String(error.localizedDescription.prefix(40))
            list = nil
        }
    }

    private func playFile(_ f: LanList.LanFile) {
        guard let base = URL(string: "http://\(host):\(port)") else { return }
        let rel = (path.isEmpty ? "" : path + "/") + f.name
        let enc = rel.split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        guard let u = URL(string: base.absoluteString + "/media/" + enc) else { return }
        play = LanPlay(url: u)
    }
}

// 局域网播放层: 复用全盒播放器组件(PlayerController/PlayerSurface/PlayerScrubber),
// 双击暂停/单击显隐 UI/下滑关闭; 进度按 URL 记 ProgressStore, 跨次续播。
private struct LanPlayerView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pc = PlayerController()
    @State private var revealUI = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: pc.player, fill: true).ignoresSafeArea()
            Color.clear.contentShape(Rectangle()).ignoresSafeArea()
                .onTapGesture(count: 2) { pc.togglePlay() }
                .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { revealUI.toggle() } }
            if revealUI {
                VStack(spacing: 0) {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(HgTok.paper)
                                .shadow(color: HgTok.ink.opacity(0.8), radius: 3)
                        }
                        Spacer()
                    }
                    .padding()
                    Spacer()
                    PlayerScrubber(pc: pc)
                        .padding(.horizontal)
                        .padding(.bottom, 26)
                }
                .transition(.opacity)
            }
        }
        .onAppear { pc.load(url, id: "lan-" + url.absoluteString) }
        .onDisappear { pc.pause(); pc.removeObs() }
        .statusBarHidden(true)
        .toolbar(.hidden, for: .tabBar)
    }
}