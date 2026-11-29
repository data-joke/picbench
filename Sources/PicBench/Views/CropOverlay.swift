import SwiftUI
import PicCore

/// 裁剪覆盖层：暗区 + 九宫格 + 8 句柄 + 移动。
/// 坐标约定：CropMath 在 content-local 空间工作；渲染时统一加 contentRect.origin 偏移。
struct CropOverlay: View {
    @ObservedObject var model: AppModel
    @ObservedObject var status: ViewportStatus

    /// 手势起始矩形（content-local；解决 DragGesture.translation 为累计位移导致的加速失控）
    @State private var dragStartRect: CGRect = .zero
    @State private var gestureCaptured = false

    init(model: AppModel) {
        self.model = model
        self.status = model.status
    }

    private var content: CGRect { status.contentRect }

    private var aspect: CGFloat? {
        model.cropAspect.pixelRatio(imageSize: model.composedSize)
    }

    /// 当前选区（content-local）
    private var currentRect: CGRect {
        guard content.width > 4, content.height > 4 else { return .zero }
        return CGRect(x: model.cropNormalized.minX * content.width,
                      y: model.cropNormalized.minY * content.height,
                      width: model.cropNormalized.width * content.width,
                      height: model.cropNormalized.height * content.height)
    }

    var body: some View {
        ZStack {
            // 暗区（挖洞；允许命中用于取消选中态点击）
            Path { p in
                p.addRect(CGRect(origin: .zero, size: CGSize(width: 100000, height: 100000)))
                p.addRect(screenRect(currentRect))
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // 选区：边框 + 九宫格（纯视觉）
            selectionVisual
                .allowsHitTesting(false)

            // 移动命中层（透明填充，覆盖选区内部与边框附近）
            Color.clear
                .frame(width: max(screenRect(currentRect).width, 12),
                       height: max(screenRect(currentRect).height, 12))
                .position(x: screenRect(currentRect).midX, y: screenRect(currentRect).midY)
                .contentShape(Rectangle())
                .gesture(moveGesture)

            // 句柄
            ForEach(CropHandle.allCases, id: \.rawValue) { handle in
                handleView(handle)
            }

            // 底部操作条（避开信息条/缩略图条区域）
            VStack {
                Spacer()
                controlBar
                    .padding(.bottom, model.bottomChromeHeight + 14)
            }
        }
        .onAppear {
            // 初始矩形：进入裁剪时按内容区 8% 内缩
            if content.width > 4, content.height > 4 {
                let initial = CropMath.initialRect(in: CGRect(origin: .zero, size: content.size))
                updateNormalized(initial)
            }
        }
        .onChange(of: model.cropAspect) { _, _ in
            applyAspectReset()
        }
    }

    // MARK: - 视觉

    private func screenRect(_ r: CGRect) -> CGRect {
        r.offsetBy(dx: content.minX, dy: content.minY)
    }

    private var selectionVisual: some View {
        let r = screenRect(currentRect)
        return ZStack {
            Rectangle()
                .stroke(Color.white, lineWidth: 1.2)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
            Path { p in
                for i in 1...2 {
                    let x = r.minX + r.width * CGFloat(i) / 3
                    p.move(to: CGPoint(x: x, y: r.minY))
                    p.addLine(to: CGPoint(x: x, y: r.maxY))
                    let y = r.minY + r.height * CGFloat(i) / 3
                    p.move(to: CGPoint(x: r.minX, y: y))
                    p.addLine(to: CGPoint(x: r.maxX, y: y))
                }
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 0.5)
        }
    }

    // MARK: - 操作条

    private var controlBar: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(CropAspect.allCases, id: \.rawValue) { a in
                    Button(L10n.t(a.displayName)) { model.cropAspect = a }
                }
            } label: {
                Label(L10n.t(model.cropAspect.displayName), systemImage: "ratio")
            }
            .frame(minWidth: 110)

            Button(L10n.t("取消（Esc）")) { model.cancelCrop() }
                .keyboardShortcut(.cancelAction)

            Button(L10n.t("裁剪")) { model.applyCrop() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .shadow(radius: 4)
    }

    // MARK: - 手势（基于起始矩形 + 累计位移，幂等）

    private func captureStartIfNeeded() {
        guard !gestureCaptured else { return }
        dragStartRect = currentRect
        gestureCaptured = true
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                captureStartIfNeeded()
                let next = CropMath.move(rect: dragStartRect,
                                         delta: value.translation,
                                         in: CGRect(origin: .zero, size: content.size))
                updateNormalized(next)
            }
            .onEnded { _ in gestureCaptured = false }
    }

    private func handleGesture(_ handle: CropHandle) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                captureStartIfNeeded()
                let next = CropMath.applyDrag(handle: handle,
                                              to: dragStartRect,
                                              delta: value.translation,
                                              in: CGRect(origin: .zero, size: content.size),
                                              aspect: aspect)
                updateNormalized(next)
            }
            .onEnded { _ in gestureCaptured = false }
    }

    private func handleView(_ handle: CropHandle) -> some View {
        let r = screenRect(currentRect)
        let p = handlePoint(handle, rect: r)
        return Circle()
            .fill(Color.white)
            .frame(width: 12, height: 12)
            .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 1))
            .position(p)
            .gesture(handleGesture(handle))
    }

    private func handlePoint(_ handle: CropHandle, rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        }
    }

    // MARK: - 坐标换算

    /// content-local rect → 归一化写回模型
    private func updateNormalized(_ rect: CGRect) {
        guard content.width > 4, content.height > 4 else { return }
        model.cropNormalized = CGRect(x: rect.minX / content.width,
                                      y: rect.minY / content.height,
                                      width: rect.width / content.width,
                                      height: rect.height / content.height)
    }

    private func applyAspectReset() {
        guard content.width > 4 else { return }
        let base = CropMath.initialRect(in: CGRect(origin: .zero, size: content.size))
        var r = base
        if let a = aspect {
            let h = base.width / a
            if h <= content.height {
                r = CGRect(x: base.minX, y: base.midY - h / 2, width: base.width, height: h)
            } else {
                let w = base.height * a
                r = CGRect(x: base.midX - w / 2, y: base.minY, width: w, height: base.height)
            }
        }
        updateNormalized(r)
    }
}
