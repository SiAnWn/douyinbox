import SwiftUI

// MARK: - 通用可放大图 (v1.10.188 用户点单"图没有放大功能")
// 双击切换 1x <-> 2.5x、双指捏合 1~4x、放大后单指拖平移、缩回底部自动归位。
// 挂在 TabView 翻页内用 simultaneousGesture + minimumDistance 10, paging 手势不受害(v182 铁律沿用)。
struct ZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var pinchBase: CGFloat = 1
    @State private var dragBase: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .interpolation(.medium)
            .aspectRatio(image.size, contentMode: .fit)
            .scaleEffect(scale)
            .offset(offset)
            .onTapGesture(count: 2) {
                withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                    if scale > 1.05 {
                        scale = 1; pinchBase = 1; offset = .zero; dragBase = .zero
                    } else {
                        scale = 2.5; pinchBase = 2.5
                    }
                }
            }
            .gesture(
                MagnificationGesture()
                    .onChanged { v in scale = min(max(pinchBase * v, 1), 4) }
                    .onEnded { _ in
                        pinchBase = scale
                        if scale <= 1.05 {
                            scale = 1; pinchBase = 1; offset = .zero; dragBase = .zero
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 10)
                    .onChanged { g in
                        guard scale > 1.05 else { return }
                        offset = CGSize(width: dragBase.width + g.translation.width,
                                        height: dragBase.height + g.translation.height)
                    }
                    .onEnded { _ in dragBase = offset }
            )
    }
}
