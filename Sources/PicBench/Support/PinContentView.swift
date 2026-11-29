import AppKit
import SwiftUI
import PicCore

/// 贴图窗内容：底层 ZoomPanNSView + 标注画布覆盖层 + 顶部紧凑标注条 + 左上角悬停控制条。
final class PinContentView: NSView {
    let model: PinAnnotationModel
    let viewport: ZoomPanNSView
    let canvas: AnnotationCanvasNSView

    private weak var panel: NSPanel?
    private var barHost: NSHostingView<PinAnnotationBar>?
    private let chromeState = PinChromeState()
    private var chromeHost: PinChromeHostingView<PinChromeView>?
    private var chromeTrackingArea: NSTrackingArea?
    private var restoreFrame: CGRect?

    init(frame frameRect: NSRect, image: CGImage, panel: NSPanel) {
        self.panel = panel
        self.model = PinAnnotationModel(image: image)
        self.viewport = ZoomPanNSView(frame: NSRect(origin: .zero, size: frameRect.size))
        self.canvas = AnnotationCanvasNSView(frame: NSRect(origin: .zero, size: frameRect.size))
        super.init(frame: frameRect)

        wantsLayer = true
        viewport.setImage(image)
        viewport.autoresizingMask = [.width, .height]
        viewport.dragMovesWindow = true
        viewport.acceptsFirstMouseAlways = true
        canvas.autoresizingMask = [.width, .height]
        canvas.acceptsFirstMouseAlways = true
        canvas.model = model
        canvas.status = model.status
        model.zoomPanView = viewport
        model.annotationCanvasView = canvas

        model.onFinish = { [weak self] image in
            self?.viewport.setImage(image)
            self?.canvas.needsDisplay = true
        }
        model.onRequestClose = { [weak panel] in panel?.close() }
        model.onRequestHide = { [weak panel] in panel?.orderOut(nil) }
        model.onAnnotationModeChanged = { [weak self] annotating in
            guard let self else { return }
            self.setToolbarVisible(annotating)
            if annotating {
                self.hideChrome(animated: false)
                // borderless + nonactivating 面板必须显式 makeKey，否则键盘事件仍发给主窗口
                self.window?.makeKey()
                self.window?.makeFirstResponder(self.canvas)
            } else {
                self.window?.makeFirstResponder(self.viewport)
            }
            self.canvas.needsDisplay = true
        }

        addSubview(viewport)
        addSubview(canvas)
        installChrome()
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    func attach(delegate: PinViewportDelegate) {
        delegate.contentView = self
        viewport.delegate = delegate
    }

    override func layout() {
        super.layout()
        viewport.frame = bounds
        canvas.frame = bounds
        if let barHost {
            barHost.frame = CGRect(x: 0, y: bounds.height - 38, width: bounds.width, height: 38)
        }
        chromeHost?.frame = CGRect(x: 8, y: max(0, bounds.height - 34), width: 84, height: 28)
        updateChromeTrackingArea()
    }

    // MARK: 左上角悬停控制条

    private func installChrome() {
        let chrome = PinChromeHostingView(rootView: PinChromeView(
            state: chromeState,
            onClose: { [weak self] in self?.panel?.close() },
            onMaximize: { [weak self] in self?.toggleMaximize() },
            onMinimize: { [weak self] in self?.panel?.orderOut(nil) }
        ))
        chrome.frame = CGRect(x: 8, y: max(0, bounds.height - 34), width: 84, height: 28)
        chrome.autoresizingMask = [.maxXMargin, .minYMargin]
        chrome.isHidden = true
        chrome.alphaValue = 0
        addSubview(chrome)
        chromeHost = chrome
        updateChromeTrackingArea()
    }

    private var chromeHotspotRect: CGRect {
        let width = min(120, bounds.width)
        let height = min(46, bounds.height)
        return CGRect(x: 0,
                      y: max(0, bounds.height - height),
                      width: max(0, width),
                      height: max(0, height))
    }

    private func updateChromeTrackingArea() {
        if let chromeTrackingArea {
            removeTrackingArea(chromeTrackingArea)
        }
        let area = NSTrackingArea(rect: chromeHotspotRect,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        chromeTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !model.isAnnotateMode else { return }
        let local = convert(event.locationInWindow, from: nil)
        if chromeHotspotRect.contains(local) {
            showChrome()
        } else {
            hideChrome(animated: true)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard !model.isAnnotateMode else { return }
        // 窗口移动/新建时 AppKit 可能合成 entered 事件；必须校验指针确实在左上角热区
        let local = convert(event.locationInWindow, from: nil)
        guard chromeHotspotRect.contains(local) else { return }
        showChrome()
    }

    override func mouseExited(with event: NSEvent) {
        hideChrome(animated: true)
    }

    private func showChrome() {
        guard let host = chromeHost, host.isHidden else { return }
        host.isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            host.animator().alphaValue = 1
        }
    }

    private func hideChrome(animated: Bool) {
        guard let host = chromeHost, !host.isHidden else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                host.animator().alphaValue = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak host] in
                guard let host, host.alphaValue < 0.05 else { return }
                host.isHidden = true
            }
        } else {
            host.alphaValue = 0
            host.isHidden = true
        }
    }

    private func toggleMaximize() {
        guard let panel else { return }
        if let restore = restoreFrame {
            panel.setFrame(restore, display: true, animate: true)
            restoreFrame = nil
            chromeState.isMaximized = false
            return
        }
        guard let screen = panel.screen ?? NSScreen.main else { return }
        restoreFrame = panel.frame
        let visible = screen.visibleFrame.insetBy(dx: 16, dy: 16)
        let current = panel.frame
        let aspect = current.width / max(current.height, 1)
        var width = visible.width
        var height = width / aspect
        if height > visible.height {
            height = visible.height
            width = height * aspect
        }
        let frame = CGRect(x: visible.midX - width / 2,
                           y: visible.midY - height / 2,
                           width: width,
                           height: height)
        panel.setFrame(frame, display: true, animate: true)
        chromeState.isMaximized = true
    }

    private func setToolbarVisible(_ visible: Bool) {
        if visible {
            if barHost == nil {
                let host = NSHostingView(rootView: PinAnnotationBar(model: model))
                host.frame = CGRect(x: 0, y: bounds.height - 38, width: bounds.width, height: 38)
                host.autoresizingMask = [.width, .minYMargin]
                addSubview(host)
                barHost = host
            }
        } else {
            barHost?.removeFromSuperview()
            barHost = nil
        }
        needsLayout = true
    }
}

// MARK: - 悬停控制条

final class PinChromeState: ObservableObject {
    @Published var isMaximized = false
}

/// `NSHostingView` 默认会吞掉非 key 窗口的第一次点击；贴图窗需要首次点击即可用。
final class PinChromeHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct PinChromeView: View {
    @ObservedObject var state: PinChromeState
    var onClose: () -> Void
    var onMaximize: () -> Void
    var onMinimize: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            circleButton(color: .red, symbol: "xmark", action: onClose, help: L10n.t("关闭贴图（Esc / Delete）"))
            circleButton(color: .green,
                         symbol: state.isMaximized ? "arrow.down.right.and.arrow.up.left"
                                                   : "arrow.up.left.and.arrow.down.right",
                         action: onMaximize,
                         help: state.isMaximized ? L10n.t("还原大小") : L10n.t("最大化"))
            circleButton(color: .yellow, symbol: "minus", action: onMinimize, help: L10n.t("隐藏贴图"))
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(.regularMaterial, in: Capsule())
    }

    private func circleButton(color: Color,
                              symbol: String,
                              action: @escaping () -> Void,
                              help: String) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(color)
                Image(systemName: symbol)
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.7))
            }
            .frame(width: 12, height: 12)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 贴图窗顶部紧凑标注条（横向可滚动，窗口较窄时也能用）
struct PinAnnotationBar: View {
    @ObservedObject var model: PinAnnotationModel
    @State private var styleDragBase: [UUID: Annotation]?

    private var effectiveKind: AnnotationKind {
        if let id = model.selectedAnnotationID,
           let element = model.annotations.first(where: { $0.id == id }) {
            return element.kind
        }
        return model.annotationTool
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(AnnotationKind.allCases, id: \.rawValue) { kind in
                    toolButton(kind)
                }
                Divider().frame(height: 16)
                ColorPicker("", selection: colorBinding)
                    .labelsHidden()
                    .frame(width: 26)
                    .help(L10n.t("标注颜色"))
                Menu {
                    styleMenu
                } label: {
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24)
                .help(L10n.t("样式"))
                if effectiveKind == .text || effectiveKind == .badge || effectiveKind == .callout {
                    Text(L10n.t("字号")).font(.caption2).foregroundStyle(.secondary)
                    Slider(value: liveSlider(get: { Double($0.fontSize) },
                                             set: { $0.fontSize = CGFloat($1) }),
                           in: 12...200, step: 2, onEditingChanged: handleSliderEditing)
                        .frame(width: 70)
                } else {
                    Text(L10n.t("粗细")).font(.caption2).foregroundStyle(.secondary)
                    Slider(value: liveSlider(get: { Double($0.lineWidth) },
                                             set: { $0.lineWidth = CGFloat($1) }),
                           in: 1...40, step: 1, onEditingChanged: handleSliderEditing)
                        .frame(width: 70)
                }
                Divider().frame(height: 16)
                Button { model.undoAnnotation() } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .disabled(!model.canUndoAnnotation)
                .help(L10n.t("撤销（⌘Z）"))
                Button { model.redoAnnotation() } label: {
                    Image(systemName: "arrow.uturn.forward").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .disabled(!model.canRedoAnnotation)
                .help(L10n.t("重做（⇧⌘Z）"))
                Button { model.deleteSelectedAnnotation() } label: {
                    Image(systemName: "trash").font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .disabled(model.selectedAnnotationID == nil)
                .help(L10n.t("删除选中（Delete）"))
                Divider().frame(height: 16)
                Button(L10n.t("复制")) { model.finishAnnotationFlow() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .help(L10n.isEnglish ? "Copy annotated image and exit"
                                         : L10n.t("复制含标注图像并退出标注"))
                Button(L10n.t("退出")) { model.isAnnotateMode = false }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(L10n.t("退出标注（Esc）"))
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 38)
        .background(.regularMaterial)
    }

    private func toolButton(_ kind: AnnotationKind) -> some View {
        let selected = model.annotationTool == kind
        return Button { model.annotationTool = kind } label: {
            ZStack {
                if selected {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor.opacity(0.22))
                }
                if kind == .badge {
                    Text("1")
                        .font(.system(size: 12, weight: .bold))
                } else {
                    Image(systemName: kind.symbolName)
                        .font(.system(size: 12))
                }
            }
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(kind.toolShortcut.map {
            L10n.isEnglish ? "\(kind.displayName) (\($0))" : "\(kind.displayName)（\($0)）"
        } ?? kind.displayName)
    }

    @ViewBuilder
    private var styleMenu: some View {
        if effectiveKind == .rect || effectiveKind == .ellipse {
            Picker(L10n.t("填充"), selection: Binding(
                get: { effectiveStyle.fill },
                set: { value in applyStyle { $0.fill = value } }
            )) {
                ForEach(ShapeFill.allCases, id: \.self) { f in
                    Text(L10n.t(f.rawValue)).tag(f)
                }
            }
        }
        if effectiveKind == .mosaic {
            Toggle(L10n.t("模糊模式"), isOn: Binding(
                get: { effectiveStyle.mosaicBlur },
                set: { value in applyStyle { $0.mosaicBlur = value } }
            ))
        }
        if effectiveKind == .text || effectiveKind == .callout {
            Toggle(L10n.t("自动换行"), isOn: Binding(
                get: { effectiveStyle.textMaxWidth > 0 },
                set: { value in applyStyle { $0.textMaxWidth = value ? 600 : 0 } }
            ))
            Toggle(L10n.t("文字底色"), isOn: Binding(
                get: { effectiveStyle.textBackground },
                set: { value in applyStyle { $0.textBackground = value } }
            ))
        }
        if effectiveKind == .arrow {
            Picker(L10n.t("箭头"), selection: Binding(
                get: { effectiveStyle.arrowHead },
                set: { value in applyStyle { $0.arrowHead = value } }
            )) {
                ForEach(ArrowHeadStyle.allCases, id: \.self) { s in
                    Text(L10n.t(s.displayName)).tag(s)
                }
            }
        }
        if effectiveKind == .arrow || effectiveKind == .line || effectiveKind == .rect
            || effectiveKind == .ellipse || effectiveKind == .pen || effectiveKind == .marker
            || effectiveKind == .callout {
            Toggle(L10n.t("虚线"), isOn: Binding(
                get: { effectiveStyle.lineDash },
                set: { value in applyStyle { $0.lineDash = value } }
            ))
        }
    }

    private var effectiveStyle: AnnotationStyle {
        if let id = model.selectedAnnotationID,
           let element = model.annotations.first(where: { $0.id == id }) {
            return element.style
        }
        return model.annotationStyle
    }

    private func handleSliderEditing(_ editing: Bool) {
        if editing {
            let selected = model.annotations.filter { model.selectedAnnotationIDs.contains($0.id) }
            guard !selected.isEmpty else { return }
            styleDragBase = Dictionary(uniqueKeysWithValues: selected.map { ($0.id, $0) })
        } else {
            defer { styleDragBase = nil }
            guard let base = styleDragBase else { return }
            model.commitPreviewedAnnotations(base)
        }
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                Color(red: model.annotationStyle.color.r,
                      green: model.annotationStyle.color.g,
                      blue: model.annotationStyle.color.b)
            },
            set: { color in
                let ns = NSColor(color)
                let converted = ns.usingColorSpace(.sRGB) ?? ns
                applyStyle {
                    $0.color = AnnotationColor(r: Double(converted.redComponent),
                                               g: Double(converted.greenComponent),
                                               b: Double(converted.blueComponent),
                                               a: Double(converted.alphaComponent))
                }
            }
        )
    }

    private func applyStyle(_ change: (inout AnnotationStyle) -> Void) {
        var style = model.annotationStyle
        change(&style)
        model.annotationStyle = style
        guard !model.selectedAnnotationIDs.isEmpty else { return }
        model.modifySelectedAnnotations { element in
            change(&element.style)
            AnnotationGeometry.restyleBounds(&element)
        }
    }


    private func liveSlider(get: @escaping (AnnotationStyle) -> Double,
                            set: @escaping (inout AnnotationStyle, Double) -> Void) -> Binding<Double> {
        Binding(
            get: {
                if let id = model.selectedAnnotationID,
                   let element = model.annotations.first(where: { $0.id == id }) {
                    return get(element.style)
                }
                return get(model.annotationStyle)
            },
            set: { value in
                var toolStyle = model.annotationStyle
                set(&toolStyle, value)
                model.annotationStyle = toolStyle
                guard !model.selectedAnnotationIDs.isEmpty else { return }
                model.previewSelectedAnnotations { element in
                    set(&element.style, value)
                    AnnotationGeometry.restyleBounds(&element)
                }
                model.annotationCanvasView?.needsDisplay = true
            }
        )
    }
}
