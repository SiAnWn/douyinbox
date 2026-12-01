import SwiftUI

// MARK: - 通用可放大图 (v1.10.190 修翻页回归)
// 双击切换 1x <-> 2.5x、双指捏合 1~4x。
// v188 教训: 平移手势 1x 也挂载会把 TabView 翻页掐死(v182 同族案)。v190:
// 平移只在放大时挂且用 highPriorityGesture(放大拖的是图不翻页); 1x 零拖拽翻页原装活;
// 捏合用 simultaneousGesture 永不替换他人手势(gesture() 后者吃前者的坑绕开)。
struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var pinchBase: CGFloat = 1
    @State private var dragBase: CGSize = .zero

    private var core: some View {
        Image(uiImage: image)
            .resizable()
            .interpolation(.medium)
            .aspectRatio(image.size, contentMode: .fit)
            .scaleEffect(scale)
            .offset(offset)
    }

    var body: some View {
        Group {
            if scale > 1.05 {
                core.highPriorityGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { g in
                            offset = CGSize(width: dragBase.width + g.translation.width,
                                            height: dragBase.height + g.translation.height)
                        }
                        .onEnded { _ in dragBase = offset }
                )
            } else {
                core   // 1x: 零拖拽挂载, TabView 翻页原装活
            }
        }
        .onTapGesture(count: 2) {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                if scale > 1.05 {
                    scale = 1; pinchBase = 1; offset = .zero; dragBase = .zero
                } else {
                    scale = 2.5; pinchBase = 2.5
                }
            }
        }
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { v in scale = min(max(pinchBase * v, 1), 4) }
                .onEnded { _ in
                    pinchBase = scale
                    if scale <= 1.05 {
                        scale = 1; pinchBase = 1; offset = .zero; dragBase = .zero
                    }
                }
        )
    }
}

// 本地文件版包装: 自己解 UIImage 进放大件(AsyncImage 的 success 载荷是 SwiftUI Image, 喂不进)
struct ZoomableFileImage: View {
    let url: URL
    @State private var img: UIImage?

    var body: some View {
        Group {
            if let i = img {
                ZoomableImage(image: i)
            } else {
                ProgressView().tint(.white)
            }
        }
        .task(id: url) {
            if img == nil {
                img = await Task.detached(priority: .userInitiated) {
                    UIImage(contentsOfFile: url.path)
                }.value
            }
        }
    }
}
