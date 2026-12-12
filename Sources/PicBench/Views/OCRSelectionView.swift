import AppKit
import SwiftUI
import PicCore

// MARK: - 主窗口 Live Text 划选覆盖层（NSView）：悬停高亮、拖拽选字、松手自动复制

final class OCRSelectionNSView: NSView {

    weak var model: AppModel?
    weak var status: ViewportStatus?

    private enum DragKind {
        case none
        case character(anchor: OCRTextPosition, startPixel: CGPoint, startView: NSPoint, nearText: Bool)
        case word(origin: OCRTextSelection)
        case line(origin: OCRTextSelection)
    }

    private var dragKind: DragKind = .none
    private var didExceedDragThreshold = false
    private var shouldAutoCopyOnUp = false
    private var hoveredLineIndex: Int?
    private var trackingAreaRef: NSTrackingArea?
    private var focusObservers: [NSObjectProtocol] = []

    // 重绘门控（避免悬停更新 hoverPixel 时 120Hz 全量重绘）
    private var lastViewState: ViewState?
    private var lastDocument: OCRDocument?
    private var lastSelection: OCRTextSelection?
    private var lastModeActive = false
    private var lastHoveredLine: Int?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.t("划选图片文字"))
        let obs = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                         object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = note.object as? NSWindow, window === self.window else { return }
                if self.model?.isOCRSelectionMode == true,
                   !(window.firstResponder is OCRSelectionNSView),
                   !(window.firstResponder is NSTextView) {
                    window.makeFirstResponder(self)
                }
            }
        }
        focusObservers = [obs]
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    deinit {
        focusObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    override var acceptsFirstResponder: Bool { true }
    /// 与 ZoomPanNSView / AnnotationCanvasNSView 统一 y-down 坐标系
    override var isFlipped: Bool { true }

    /// 非划选 OCR 模式完全透传鼠标事件
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard model?.isOCRSelectionMode == true else { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    // MARK: - 事件转发（缩放 / 平移透传给 ZoomPanNSView）

    override func scrollWheel(with event: NSEvent) {
        if let vp = model?.zoomPanView {
            vp.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func magnify(with event: NSEvent) {
        if let vp = model?.zoomPanView {
            vp.magnify(with: event)
        } else {
            super.magnify(with: event)
        }
    }

    override func smartMagnify(with event: NSEvent) {
        if let vp = model?.zoomPanView {
            vp.smartMagnify(with: event)
        } else {
            super.smartMagnify(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        if let vp = model?.zoomPanView, event.buttonNumber == 2 {
            vp.otherMouseDown(with: event)
        } else {
            super.otherMouseDown(with: event)
        }
    }

    override func otherMouseDragged(with event: NSEvent) {
        if let vp = model?.zoomPanView {
            vp.otherMouseDragged(with: event)
        } else {
            super.otherMouseDragged(with: event)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if let vp = model?.zoomPanView {
            vp.otherMouseUp(with: event)
        } else {
            super.otherMouseUp(with: event)
        }
    }

    // MARK: - 坐标换算

    private var viewState: ViewState { status?.viewState ?? ViewState() }

    private var imageSize: CGSize {
        if let doc = model?.ocrDocument, doc.imageSize.width > 0, doc.imageSize.height > 0 {
            return doc.imageSize
        }
        return model?.composedSize ?? .zero
    }

    private func toPixel(_ viewPoint: NSPoint) -> CGPoint {
        ZoomMath.viewPointToImagePixel(viewPoint, state: viewState, imageSize: imageSize)
    }

    private func toScreen(_ pixelRect: CGRect) -> CGRect {
        ZoomMath.imagePixelRectToViewRect(pixelRect, state: viewState, imageSize: imageSize)
    }

    private var hitPaddingPixels: CGFloat {
        6.0 / max(viewState.scale, 0.05)
    }

    private var nearTextPaddingPixels: CGFloat {
        16.0 / max(viewState.scale, 0.05)
    }

    // MARK: - 悬停与光标

    override func mouseMoved(with event: NSEvent) {
        guard let model, model.isOCRSelectionMode else { return }
        // 指针停在上方 SwiftUI 浮条（OCRSelectionBar / InfoBar / ThumbnailStrip）时不抢光标与高亮
        let inContentSuper = window?.contentView?.superview?.convert(event.locationInWindow, from: nil)
            ?? event.locationInWindow
        if let hitView = window?.contentView?.hitTest(inContentSuper), hitView !== self {
            if hoveredLineIndex != nil {
                hoveredLineIndex = nil
                needsDisplay = true
            }
            if NSCursor.current == .iBeam {
                NSCursor.arrow.set()
            }
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        model.updateHoverPixel(at: p, state: viewState)
        updateHoverState(at: p)
    }

    override func mouseExited(with event: NSEvent) {
        guard let model, model.isOCRSelectionMode else { return }
        model.updateHoverPixel(at: nil, state: viewState)
        if hoveredLineIndex != nil {
            hoveredLineIndex = nil
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    private func updateHoverState(at viewPoint: NSPoint) {
        guard let doc = model?.ocrDocument, !doc.isEmpty else {
            if hoveredLineIndex != nil {
                hoveredLineIndex = nil
                needsDisplay = true
            }
            NSCursor.arrow.set()
            return
        }
        let px = toPixel(viewPoint)
        let hit = OCRSelectionMath.hitTestLine(at: px, in: doc, padding: hitPaddingPixels)
        if hit != hoveredLineIndex {
            hoveredLineIndex = hit
            needsDisplay = true
        }
        if hit != nil {
            NSCursor.iBeam.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    // MARK: - 鼠标划选（松手自动复制）

    override func mouseDown(with event: NSEvent) {
        guard let model, model.isOCRSelectionMode else { return }
        let p = convert(event.locationInWindow, from: nil)
        // ⌘+点击保留取色能力
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            model.pickColor(at: p, state: viewState)
            return
        }
        window?.makeFirstResponder(self)
        guard let doc = model.ocrDocument, !doc.isEmpty else {
            model.ocrSelection = nil
            dragKind = .none
            shouldAutoCopyOnUp = false
            needsDisplay = true
            return
        }

        let px = toPixel(p)
        if event.clickCount >= 3 {
            if let sel = OCRSelectionMath.lineSelection(at: px, in: doc, padding: hitPaddingPixels) {
                model.ocrSelection = sel
                dragKind = .line(origin: sel)
                shouldAutoCopyOnUp = true
            } else {
                model.ocrSelection = nil
                dragKind = .none
                shouldAutoCopyOnUp = false
            }
            needsDisplay = true
            return
        }
        if event.clickCount == 2 {
            if let sel = OCRSelectionMath.wordSelection(at: px, in: doc, padding: hitPaddingPixels) {
                model.ocrSelection = sel
                dragKind = .word(origin: sel)
                shouldAutoCopyOnUp = true
            } else {
                model.ocrSelection = nil
                dragKind = .none
                shouldAutoCopyOnUp = false
            }
            needsDisplay = true
            return
        }

        // Shift+点击：扩展当前选区
        if event.modifierFlags.contains(.shift),
           let existing = model.ocrSelection,
           let pos = OCRSelectionMath.nearestPosition(to: px, in: doc) {
            let extended = OCRTextSelection(anchor: existing.anchor, focus: pos)
            model.ocrSelection = extended.isEmpty ? nil : extended
            dragKind = .character(anchor: existing.anchor, startPixel: px, startView: p, nearText: true)
            didExceedDragThreshold = true
            shouldAutoCopyOnUp = !extended.isEmpty
            needsDisplay = true
            return
        }

        // 普通左键按下：准备划选，清除旧高亮但不触碰剪贴板
        let nearText = OCRSelectionMath.hitTestLine(at: px, in: doc, padding: nearTextPaddingPixels) != nil
        if let anchor = OCRSelectionMath.nearestPosition(to: px, in: doc) {
            dragKind = .character(anchor: anchor, startPixel: px, startView: p, nearText: nearText)
        } else {
            dragKind = .none
        }
        didExceedDragThreshold = false
        shouldAutoCopyOnUp = false
        if model.ocrSelection != nil {
            model.ocrSelection = nil
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model, model.isOCRSelectionMode,
              let doc = model.ocrDocument, !doc.isEmpty else { return }
        let p = convert(event.locationInWindow, from: nil)
        let px = toPixel(p)

        switch dragKind {
        case .none:
            return
        case .character(let anchor, let startPixel, let startView, let nearText):
            // 3pt 拖拽死区：防单击抖动误覆盖剪贴板；一旦越过死区，拖回起点也可平滑缩回空选区
            if !didExceedDragThreshold {
                guard hypot(p.x - startView.x, p.y - startView.y) >= 3 else { return }
                didExceedDragThreshold = true
            }
            let sweepRect = CGRect(x: min(startPixel.x, px.x),
                                   y: min(startPixel.y, px.y),
                                   width: abs(px.x - startPixel.x),
                                   height: abs(px.y - startPixel.y))
            // 空白区无意拖拽不强行选中远处文本；一旦起点在文本附近或扫过任意文本行即平滑追踪
            guard nearText || OCRSelectionMath.intersectsAnyLine(sweepRect, in: doc, padding: hitPaddingPixels) else {
                if model.ocrSelection != nil {
                    model.ocrSelection = nil
                    needsDisplay = true
                }
                shouldAutoCopyOnUp = false
                return
            }
            guard let focus = OCRSelectionMath.nearestPosition(to: px, in: doc) else { return }
            let sel = OCRTextSelection(anchor: anchor, focus: focus)
            model.ocrSelection = sel.isEmpty ? nil : sel
            shouldAutoCopyOnUp = !sel.isEmpty
            NSCursor.iBeam.set()
            needsDisplay = true

        case .word(let origin):
            if let wordSel = OCRSelectionMath.wordSelection(at: px, in: doc, padding: nearTextPaddingPixels) {
                model.ocrSelection = OCRSelectionMath.union(origin, wordSel)
            } else if let pos = OCRSelectionMath.nearestPosition(to: px, in: doc) {
                model.ocrSelection = pos < origin.start
                    ? OCRTextSelection(anchor: origin.end, focus: pos)
                    : OCRTextSelection(anchor: origin.start, focus: pos)
            }
            shouldAutoCopyOnUp = !(model.ocrSelection?.isEmpty ?? true)
            NSCursor.iBeam.set()
            needsDisplay = true

        case .line(let origin):
            guard let pos = OCRSelectionMath.nearestPosition(to: px, in: doc) else { return }
            let count = doc.lines[pos.lineIndex].characters.count
            let lineSel = OCRTextSelection(anchor: OCRTextPosition(lineIndex: pos.lineIndex, charIndex: 0),
                                           focus: OCRTextPosition(lineIndex: pos.lineIndex, charIndex: count))
            model.ocrSelection = OCRSelectionMath.union(origin, lineSel)
            shouldAutoCopyOnUp = !(model.ocrSelection?.isEmpty ?? true)
            NSCursor.iBeam.set()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let shouldCopy = shouldAutoCopyOnUp
        dragKind = .none
        didExceedDragThreshold = false
        shouldAutoCopyOnUp = false
        if shouldCopy {
            _ = model?.copyCurrentOCRSelection()
        }
        let p = convert(event.locationInWindow, from: nil)
        updateHoverState(at: p)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let model, model.isOCRSelectionMode else { return }
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        func item(_ title: String, action: Selector, enabled: Bool = true) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled
            return i
        }
        let hasSelection = !(model.ocrSelection?.isEmpty ?? true)
        let hasDoc = !(model.ocrDocument?.isEmpty ?? true)
        if hasSelection {
            menu.addItem(item(L10n.t("复制选中文字"), action: #selector(menuCopySelection)))
        }
        menu.addItem(item(L10n.t("全部复制"), action: #selector(menuCopyAll), enabled: hasDoc))
        menu.addItem(item(L10n.t("识别全文（面板）…"), action: #selector(menuOpenSheet), enabled: model.composedImage != nil))
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("退出划选文字"), action: #selector(menuExit)))
        menu.popUp(positioning: nil, at: p, in: self)
    }

    @objc private func menuCopySelection() { _ = model?.copyCurrentOCRSelection() }
    @objc private func menuCopyAll() { _ = model?.selectAllAndCopyOCRText() }
    @objc private func menuOpenSheet() { model?.openOCRSheet() }
    @objc private func menuExit() { model?.exitOCRSelectionMode() }

    // MARK: - 键盘与菜单命令路由

    override func keyDown(with event: NSEvent) {
        guard let model, model.isOCRSelectionMode else {
            super.keyDown(with: event)
            return
        }
        if event.charactersIgnoringModifiers == "\u{1b}" {
            model.handleEscape()
            return
        }
        if let vp = model.zoomPanView {
            vp.keyDown(with: event)
        } else {
            super.keyDown(with: event)
        }
    }

    /// 菜单 ⌘C：有划选文字时复制选中文字，无选区时返回 false 交由复制图像接管
    func copyForMenu() -> Bool {
        guard let model, model.isOCRSelectionMode else { return false }
        return model.copyCurrentOCRSelection()
    }

    /// 菜单 ⌘A：全选识别文字并自动复制
    func selectAllForMenu() -> Bool {
        guard let model, model.isOCRSelectionMode else { return false }
        _ = model.selectAllAndCopyOCRText()
        needsDisplay = true
        return true
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let model, model.isOCRSelectionMode,
              let doc = model.ocrDocument, !doc.isEmpty,
              let ctx = NSGraphicsContext.current?.cgContext else { return }

        let accent = NSColor.controlAccentColor

        // 1. 可选文字行提示胶囊（淡色底+细框，悬停时加亮）
        for (idx, line) in doc.lines.enumerated() {
            let viewRect = toScreen(line.boundingBox).insetBy(dx: -1.5, dy: -1.5)
            guard viewRect.width >= 2, viewRect.height >= 2, viewRect.intersects(bounds) else { continue }
            let isHovered = (idx == hoveredLineIndex)
            let path = CGPath(roundedRect: viewRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.setFillColor(accent.withAlphaComponent(isHovered ? 0.12 : 0.05).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(accent.withAlphaComponent(isHovered ? 0.55 : 0.24).cgColor)
            ctx.setLineWidth(isHovered ? 1.2 : 0.8)
            ctx.addPath(path)
            ctx.strokePath()
        }

        // 2. 当前选区高亮（等高连续矩形）
        if let sel = model.ocrSelection, !sel.isEmpty {
            let rects = OCRSelectionMath.highlightRects(for: sel, in: doc)
            ctx.setFillColor(accent.withAlphaComponent(0.36).cgColor)
            for pixelRect in rects {
                let viewRect = toScreen(pixelRect).insetBy(dx: -0.5, dy: -1)
                guard viewRect.width >= 1, viewRect.height >= 1 else { continue }
                let path = CGPath(roundedRect: viewRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()
            }
        }
    }

    // MARK: - 脏检查重绘门控

    func refreshIfDirty() {
        guard let model else { return }
        let vs = viewState
        let active = model.isOCRSelectionMode
        if !active && lastModeActive {
            dragKind = .none
            didExceedDragThreshold = false
            shouldAutoCopyOnUp = false
            hoveredLineIndex = nil
            NSCursor.arrow.set()
        }
        if vs == lastViewState,
           model.ocrDocument == lastDocument,
           model.ocrSelection == lastSelection,
           active == lastModeActive,
           hoveredLineIndex == lastHoveredLine {
            return
        }
        lastViewState = vs
        lastDocument = model.ocrDocument
        lastSelection = model.ocrSelection
        lastModeActive = active
        lastHoveredLine = hoveredLineIndex
        needsDisplay = true
    }
}

// MARK: - SwiftUI 桥

struct OCRSelectionOverlayView: NSViewRepresentable {
    @ObservedObject var model: AppModel
    @ObservedObject var status: ViewportStatus

    init(model: AppModel) {
        self.model = model
        self.status = model.status
    }

    func makeNSView(context: Context) -> OCRSelectionNSView {
        let view = OCRSelectionNSView()
        view.model = model
        view.status = status
        model.ocrSelectionView = view
        return view
    }

    func updateNSView(_ view: OCRSelectionNSView, context: Context) {
        view.model = model
        view.status = status
        model.ocrSelectionView = view
        view.refreshIfDirty()
        if model.isOCRSelectionMode,
           let window = view.window,
           window.isKeyWindow,
           window.attachedSheet == nil,
           !(window.firstResponder is OCRSelectionNSView),
           !(window.firstResponder is NSTextView) {
            window.makeFirstResponder(view)
        }
    }
}

// MARK: - 顶部轻浮操作条（识别状态 / 语言 / 复制全部 / 全文面板 / 退出）

struct OCRSelectionBar: View {
    @ObservedObject var model: AppModel

    private var selectedCharCount: Int {
        guard let doc = model.ocrDocument, let sel = model.ocrSelection, !sel.isEmpty else { return 0 }
        return OCRSelectionMath.extractText(selection: sel, in: doc).count
    }

    var body: some View {
        VStack {
            HStack(spacing: 10) {
                statusBadge
                Divider().frame(height: 16)
                Menu {
                    ForEach(OCRLanguage.allCases, id: \.self) { lang in
                        Button {
                            model.snapshot.ocrLanguage = lang
                        } label: {
                            if model.snapshot.ocrLanguage == lang {
                                Label(L10n.t(lang.displayName), systemImage: "checkmark")
                            } else {
                                Text(L10n.t(lang.displayName))
                            }
                        }
                    }
                } label: {
                    Text(L10n.t(model.snapshot.ocrLanguage.displayName))
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                Button(L10n.t("全部复制")) {
                    _ = model.selectAllAndCopyOCRText()
                }
                .controlSize(.small)
                .disabled(model.isRecognizingOCRSelection || (model.ocrDocument?.isEmpty ?? true))

                Button(L10n.t("全文面板")) {
                    model.openOCRSheet()
                }
                .controlSize(.small)
                .disabled(model.isRecognizingOCRSelection || model.composedImage == nil)

                Button {
                    model.exitOCRSelectionMode()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.t("退出划选文字（Esc）"))
                .accessibilityLabel(L10n.t("退出划选文字"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .padding(.top, 12)
            Spacer()
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        if model.isRecognizingOCRSelection {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L10n.t("正在识别文字…"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if selectedCharCount > 0 {
            Text(L10n.t("已选 %d 字", selectedCharCount))
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
        } else if let doc = model.ocrDocument {
            if doc.isEmpty {
                Text(L10n.t("未识别到文字"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(L10n.t("划选图片文字 · 共 %d 行", doc.lines.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
