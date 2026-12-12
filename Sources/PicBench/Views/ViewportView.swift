import SwiftUI
import AppKit
import PicCore

// MARK: - SwiftUI ↔ AppKit 桥

struct ViewportView: NSViewRepresentable {
    @ObservedObject var model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> ZoomPanNSView {
        let view = ZoomPanNSView()
        view.delegate = context.coordinator
        context.coordinator.attach(view: view)
        context.coordinator.sync(model: model)
        return view
    }

    func updateNSView(_ view: ZoomPanNSView, context: Context) {
        context.coordinator.attach(view: view)
        context.coordinator.sync(model: model)
    }

    // MARK: - 协调器

    @MainActor
    final class Coordinator: NSObject, ZoomPanViewDelegate {
        let model: AppModel
        private weak var view: ZoomPanNSView?
        private var lastGeneration = -1
        private var lastImageSize: CGSize = .zero
        private var lastCommandStamp = -1

        init(model: AppModel) {
            self.model = model
        }

        func attach(view: ZoomPanNSView) {
            self.view = view
            model.zoomPanView = view
            // 长图模式开/关同步到状态对象（工具栏高亮；视口 setImage 自动退出时也回写）
            view.onFitWidthChanged = { [weak model] on in
                model?.status.isFitWidthMode = on
            }
        }

        func sync(model: AppModel) {
            guard let view else { return }
            // 同步配置
            view.interactionWheelZooms = model.snapshot.wheelZooms
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            view.inertiaEnabled = model.snapshot.inertiaPanning && !reduceMotion
            view.doubleClickAction = model.snapshot.doubleClick
            view.isCropMode = model.isCropMode
            view.isAnnotateMode = model.isAnnotateMode
            view.isOCRSelectionMode = model.isOCRSelectionMode
            // 裁剪接管时退出长图模式（长图下滚轮被禁，裁剪框够不到）
            if model.isCropMode { view.exitFitWidthIfActive() }
            // 有标注或划选 OCR 时禁用视口动画（与覆盖层保持同步，避免高亮滞后）
            view.animationsEnabled = model.annotations.isEmpty && !model.isOCRSelectionMode && !reduceMotion
            // 适应计算扣除底部 UI 实测高度（A7）；无文档时无需扣除
            view.fitBottomInset = model.document != nil ? model.bottomChromeHeight : 0

            // 新图像
            if lastGeneration != model.displayGeneration {
                let newSize = model.composedSize
                let sizeChanged = lastImageSize != newSize && lastImageSize != .zero
                lastImageSize = newSize
                lastGeneration = model.displayGeneration
                // 已编辑（像素/标注）的动图不再播原动画（否则编辑结果被原帧覆盖且变形）
                let edited = model.canUndo || !model.annotations.isEmpty
                let gifURL: URL? = (model.document?.isAnimated == true && !edited) ? model.document?.url : nil
                view.setImage(model.composedImage, animatedURL: gifURL)
                // A6：编辑（旋转/裁剪/缩放）改变图像尺寸时，窗口重新适应
                applyWindowPolicy(model: model, view: view, force: sizeChanged)
            }

            // 视口命令
            if lastCommandStamp != model.commandStamp, let cmd = model.pendingCommand {
                lastCommandStamp = model.commandStamp
                switch cmd {
                case .fit: view.fit(animated: true)
                case .fitWidthToggle: view.toggleFitWidth()
                case .actualSize: view.actualSize()
                case .zoomIn: view.zoomStep(1.25, animated: true)
                case .zoomOut: view.zoomStep(1 / 1.25, animated: true)
                case .setPercent(let p): view.setZoomPercent(p)
                }
            }
        }

        /// 打开新图时按「窗口适应图片」策略调整窗口尺寸
        /// - Parameter force: 尺寸未变化时跳过（编辑后尺寸变化时强制重算，A6）
        private func applyWindowPolicy(model: AppModel, view: ZoomPanNSView, force: Bool = false) {
            guard model.snapshot.windowPolicy == .fitToImage,
                  let cg = model.composedImage,
                  model.document?.isDownsampled != true,
                  let window = view.window else { return }
            let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            guard screen.width > 100 else { return }
            var w = CGFloat(cg.width)
            var h = CGFloat(cg.height)
            let capW = screen.width * 0.78
            let capH = screen.height * 0.78
            if w > capW || h > capH {
                let ratio = min(capW / w, capH / h)
                w *= ratio; h *= ratio
            }
            let chrome: CGFloat = 120   // 工具栏 + 信息条 + 缩略图条余量
            // 640 下限：与窗口最小宽度一致，避免旋转后窄窗口把工具栏挤进 » 溢出菜单
            let target = NSSize(width: max(w + 24, 640), height: max(h + chrome, 480))
            guard force
                || abs(target.width - window.frame.width) > 8
                || abs(target.height - window.frame.height) > 8 else { return }
            var frame = window.frame
            // 保持窗口中心
            let cx = frame.midX, cy = frame.midY
            frame.size = target
            frame.origin.x = cx - target.width / 2
            frame.origin.y = cy - target.height / 2
            // 屏幕内收敛
            frame.origin.x = min(max(frame.origin.x, screen.minX), screen.maxX - target.width)
            frame.origin.y = min(max(frame.origin.y, screen.minY), screen.maxY - target.height)
            window.setFrame(frame, display: true, animate: false)
        }

        // MARK: ZoomPanViewDelegate

        func viewportStatusChanged(state: ViewState, percent: Int, contentRect: CGRect) {
            model.status.percent = percent
            model.status.contentRect = contentRect
            model.status.viewState = state
        }

        func viewportNavigate(delta: Int) {
            model.navigate(delta)
        }

        func viewportKeyAction(_ action: ViewportKeyAction) {
            switch action {
            case .rotateLeft: model.rotate(left: true)
            case .rotateRight: model.rotate(left: false)
            case .flipH: model.flip(horizontal: true)
            case .flipV: model.flip(horizontal: false)
            case .next: model.navigate(1)
            case .prev: model.navigate(-1)
            case .fullscreen: model.toggleFullscreen()
            case .escape: model.handleEscape()
            case .delete: model.deleteCurrent()
            case .slideshow: model.toggleSlideshow()
            }
        }

        func viewportShowContextMenu(at point: NSPoint, in view: NSView) {
            let menu = model.buildContextMenu()
            menu.popUp(positioning: nil, at: point, in: view)
        }

        func viewportDidDropURLs(_ urls: [URL]) {
            guard let first = urls.first else { return }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
                model.openFolder(first)
            } else {
                model.openFile(first)
            }
        }

        func viewportDidDropImage(_ image: CGImage) {
            let doc = ImageLoader.document(fromImage: image)
            model.loadRawDocument(doc)
        }

        func viewportHover(at point: NSPoint?) {
            model.updateHoverPixel(at: point, state: model.status.viewState)
        }

        func viewportPickColor(at point: NSPoint) {
            model.pickColor(at: point, state: model.status.viewState)
        }
    }
}
