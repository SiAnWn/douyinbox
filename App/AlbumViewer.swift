import SwiftUI
import UIKit

// 图集翻看器：左右滑动看图，底部页码，右上分享原图
struct AlbumViewer: View {
    let album: AlbumItem
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    @State private var idx = 0

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if files.isEmpty {
                    EmptyArt("photo", "图片不见了", "文件夹可能被删")   // v174
                } else {
                    TabView(selection: $idx) {
                        ForEach(Array(files.enumerated()), id: \.offset) { i, u in
                            PageImage(url: u).tag(i)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .navigationTitle(files.isEmpty ? album.title : "第 \(idx + 1)/\(files.count) 图")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if idx < files.count {
                            ShareLink(item: files[idx]) { Label("分享这张", systemImage: "square.and.arrow.up") }
                        }
                        Button(role: .destructive) {
                            appDelete()
                        } label: { Label("删除整本", systemImage: "trash") }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
        }
        .onAppear {
            files = Library.imageFiles(in: album.url)
            idx = 0
        }
    }

    @EnvironmentObject private var app: AppState
    private func appDelete() {
        try? FileManager.default.removeItem(at: album.url)
        app.openAlbum = nil
        app.refresh()
    }
}

private struct PageImage: View {
    let url: URL
    @State private var img: UIImage?

    var body: some View {
        Group {
            if let i = img {
                ZoomableImage(image: i)   // v1.10.188 双击放大2.5x/捏合4x/放大后平移
            } else {
                ProgressView().tint(.white)
            }
        }
        .padding(8)
        .task {
            if img == nil {
                img = await Task.detached(priority: .userInitiated) {
                    UIImage(contentsOfFile: url.path)
                }.value
            }
        }
    }
}
