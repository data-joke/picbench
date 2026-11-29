import AppKit
import SwiftUI
import PicCore

// MARK: - 标注画布（NSView）：绘制/选中/移动/句柄/文字输入

final class AnnotationCanvasNSView: NSView {

    var model: (any AnnotationHost)?
    var status: ViewportStatus?
    /// 上次清空马赛克缓存的 displayGeneration（每块画布独立，避免多窗口互相干扰）
    var lastCacheGeneration = -1

    /// 截图遮罩内：编辑时显示的光标（nil = 不加光标区，沿用窗口当前光标）
    var captureCursor: NSCursor?
    /// 截图遮罩内：文字输入框不伸出选区（钳制到画布范围并裁剪溢出）
    var clampsTextEditingToBounds = false {
        didSet { clipsToBounds = clampsTextEditingToBounds }
    }
    /// 截图遮罩内：输入框字号始终按画布缩放（所见即所得）。
    /// 主窗口不换行时保留大字号输入体验，提交后缩小；遮罩里这种跳变很突兀。
    var wysiwygTextEditing = false

    override func resetCursorRects() {
        super.resetCursorRects()
        if let captureCursor {
            addCursorRect(bounds, cursor: captureCursor)
        }
    }

    /// 整图马赛克源缓存（单条：key=cell|blur；拖动只裁切不重建）
    private var mosaicCache: AnnotationRenderer.MosaicCacheEntry?

    private enum Drag {
        case none
        case drawing(Annotation)
        case moving(origins: [UUID: Annotation], start: CGPoint)
        case handle(id: UUID, handle: CropHandle, origin: Annotation)
        case erasing
    }
    private var drag: Drag = .none
    private var focusObservers: [NSObjectProtocol] = []

    func clearMosaicCache() {
        mosaicCache = nil
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.t("标注画布"))
        // 标注模式下持有键盘焦点（Delete/Esc）
        let obs = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                         object: nil, queue: .main) { [weak self] note in
            Task { @MainActor in
                guard let self, let window = note.object as? NSWindow, window === self.window else { return }
                // 正在输入文字（field editor 持焦）时不抢
                if self.model?.isAnnotateMode == true,
                   !(window.firstResponder is AnnotationCanvasNSView),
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

    /// 贴图窗非 key 时第一次点击也要直接进入标注；主窗口保持系统默认
    var acceptsFirstMouseAlways = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        acceptsFirstMouseAlways || super.acceptsFirstMouse(for: event)
    }

    /// 与 ZoomPanNSView 统一 y-down 坐标系（否则标注与图像垂直镜像）
    override var isFlipped: Bool { true }

    /// 非标注模式不拦截任何鼠标事件（标注常显但浏览交互不受影响）
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard model?.isAnnotateMode == true else { return nil }
        return super.hitTest(point)
    }

    // MARK: 事件转发（标注模式下的缩放/平移通道）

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

    private var vs: ViewState { status?.viewState ?? ViewState() }

    /// 屏幕(视图)点 → 图像像素
    private func toPixel(_ p: NSPoint) -> CGPoint {
        CGPoint(x: (p.x - vs.offset.x) / vs.scale,
                y: (p.y - vs.offset.y) / vs.scale)
    }

    /// 图像像素 rect → 屏幕 rect
    private func toScreen(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * vs.scale + vs.offset.x,
               y: r.minY * vs.scale + vs.offset.y,
               width: r.width * vs.scale,
               height: r.height * vs.scale)
    }

    /// 命中容差（像素，随缩放补偿为约 8pt）
    private var hitThreshold: CGFloat { max(8 / max(vs.scale, 0.01), 2) }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        guard let model,
              let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 变换到图像像素空间（y-down，与 ZoomMath 一致）
        ctx.saveGState()
        ctx.translateBy(x: vs.offset.x, y: vs.offset.y)
        ctx.scaleBy(x: vs.scale, y: vs.scale)
        // 标注裁剪到图像范围（防止画到 letterbox 区域导出丢失）
        if let img = model.composedImage {
            ctx.clip(to: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
        for e in model.annotations {
            AnnotationRenderer.drawElement(e, in: ctx,
                                           mosaicSource: model.composedImage,
                                           mosaicCache: &mosaicCache)
        }
        if case .drawing(let draft) = drag {
            AnnotationRenderer.drawElement(draft, in: ctx,
                                           mosaicSource: model.composedImage,
                                           mosaicCache: &mosaicCache)
        }
        ctx.restoreGState()

        // 选中框 + 句柄（屏幕空间，尺寸不随缩放；仅标注模式显示编辑框）
        if model.isAnnotateMode, !model.selectedAnnotationIDs.isEmpty {
            let selected = model.annotations.filter { model.selectedAnnotationIDs.contains($0.id) }
            NSColor.controlAccentColor.setStroke()
            let dash: [CGFloat] = [4, 3]
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: dash)
            if selected.count == 1, let e = selected.first {
                let r = toScreen(e.rect).insetBy(dx: -3, dy: -3)
                ctx.stroke(r)
                ctx.setLineDash(phase: 0, lengths: [])
                // line/arrow 只画角句柄（边句柄改 rect 不改 points，无视觉效果）
                let cornerOnly = e.kind == .line || e.kind == .arrow
                for (hp, h) in Self.handlePoints(r) where !cornerOnly || Annotation.isCornerHandle(h) {
                    let hRect = CGRect(x: hp.x - 4.5, y: hp.y - 4.5, width: 9, height: 9)
                    ctx.setFillColor(NSColor.white.cgColor)
                    ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
                    ctx.setLineWidth(1.2)
                    ctx.fill(hRect)
                    ctx.stroke(hRect)
                }
            } else {
                // 多选：画整组包围盒，不显示句柄
                let box = selected.reduce(CGRect.null) { $0.union($1.rect) }
                if !box.isNull {
                    ctx.stroke(toScreen(box).insetBy(dx: -3, dy: -3))
                }
                ctx.setLineDash(phase: 0, lengths: [])
            }
        }
    }

    static func handlePoints(_ r: CGRect) -> [(CGPoint, CropHandle)] {
        [(CGPoint(x: r.minX, y: r.minY), .topLeft),
         (CGPoint(x: r.maxX, y: r.minY), .topRight),
         (CGPoint(x: r.minX, y: r.maxY), .bottomLeft),
         (CGPoint(x: r.maxX, y: r.maxY), .bottomRight),
         (CGPoint(x: r.midX, y: r.minY), .top),
         (CGPoint(x: r.midX, y: r.maxY), .bottom),
         (CGPoint(x: r.minX, y: r.midY), .left),
         (CGPoint(x: r.maxX, y: r.midY), .right)]
    }

    // MARK: - 鼠标（绘制与编辑）

    override func mouseDown(with event: NSEvent) {
        guard let model, model.isAnnotateMode else {
            super.mouseDown(with: event)
            return
        }
        // ⌘+点击取色：与浏览模式一致
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            model.pickColor(at: convert(event.locationInWindow, from: nil), state: vs)
            return
        }
        // 无边框贴图面板从右键菜单进入标注时不会自动成为 key window，
        // 不 makeKey 的话 Esc/Delete 会落到主窗口。
        window?.makeKey()
        window?.makeFirstResponder(self)
        let pView = convert(event.locationInWindow, from: nil)
        let p = toPixel(pView)
        // 双击编辑：文字/序号就地修改（先于句柄/命中检查——编辑是更高意图）
        if event.clickCount >= 2 {
            for e in model.annotations.reversed() where e.hitTest(p, threshold: hitThreshold) {
                if e.kind == .text || e.kind == .badge || e.kind == .callout {
                    beginTextEditing(existing: e)
                    return
                }
            }
        }
        // 任何落笔/选中操作先结算旧文字输入框（此前仅文字工具会收，切工具后输入框残留）
        commitTextFieldIfEditing()

        let shift = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)
        // 1) 选中元素的句柄？（仅单选时显示/可用）
        if model.selectedAnnotationIDs.count == 1,
           let sel = model.selectedAnnotationID,
           let e = model.annotations.first(where: { $0.id == sel }),
           let h = e.handle(at: p, threshold: hitThreshold) {
            drag = .handle(id: sel, handle: h, origin: e)
            return
        }
        // 2) 橡皮擦工具：按下即进入擦除态（不选中、不绘制）
        if model.annotationTool == .eraser {
            drag = .erasing
            erase(at: p)
            return
        }
        // 3) 命中已有元素（后绘制的优先；rect/ellipse 描边态只命中边框带，内部穿透可画新元素）
        for e in model.annotations.reversed() where e.hitTest(p, threshold: hitThreshold) {
            if shift {
                model.selectAnnotation(id: e.id, additive: true)
                needsDisplay = true
                return
            }
            // ⌥拖拽：复制选中元素后拖动副本
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.option),
               let size = imagePixelSize {
                if !model.selectedAnnotationIDs.contains(e.id) {
                    model.selectedAnnotationID = e.id
                }
                let selected = model.annotations.filter { model.selectedAnnotationIDs.contains($0.id) }
                let copies = offsetCopies(selected, within: size)
                model.commitBatchAnnotations(copies)
                let origins = Dictionary(uniqueKeysWithValues: copies.map { ($0.id, $0) })
                drag = .moving(origins: origins, start: p)
                needsDisplay = true
                return
            }
            // 点击未选中元素 → 只选它；点击已选元素 → 保持整组，开始组拖动
            if !model.selectedAnnotationIDs.contains(e.id) {
                model.selectedAnnotationID = e.id
            }
            let origins = Dictionary(uniqueKeysWithValues: model.annotations
                .filter { model.selectedAnnotationIDs.contains($0.id) }
                .map { ($0.id, $0) })
            drag = .moving(origins: origins.isEmpty ? [e.id: e] : origins, start: p)
            needsDisplay = true
            return
        }
        model.selectedAnnotationID = nil

        // 4) 新建元素
        let style = model.annotationStyle
        let tool = model.annotationTool
        switch tool {
        case .arrow, .line:
            // 记录真实起终点（决定箭头方向），rect 仅作包围盒
            drag = .drawing(Annotation(kind: tool,
                                       rect: CGRect(origin: p, size: .zero),
                                       points: [p, p],
                                       style: style))
        case .rect, .ellipse, .mosaic, .highlight, .callout:
            drag = .drawing(Annotation(kind: tool,
                                       rect: CGRect(origin: p, size: .zero),
                                       style: style))
        case .pen, .marker:
            drag = .drawing(Annotation(kind: tool,
                                       rect: CGRect(origin: p, size: .zero),
                                       points: [p],
                                       style: style))
        case .text:
            showTextField(at: pView, pixel: p)
        case .badge:
            let n = model.nextBadgeNumber()
            let radius = max(style.fontSize * 0.62, 14)
            let e = Annotation(kind: .badge,
                               rect: CGRect(x: p.x - radius, y: p.y - radius,
                                            width: radius * 2, height: radius * 2),
                               text: "\(n)", style: style)
            model.commitAnnotation(e)
            needsDisplay = true
        case .eraser:
            break  // 上面已 return，防御
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model, model.isAnnotateMode else { return }
        let pView = convert(event.locationInWindow, from: nil)
        let p = toPixel(pView)
        let shift = event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.shift)
        switch drag {
        case .drawing(var draft):
            switch draft.kind {
            case .pen, .marker:
                // 抽稀：<1.5px 的抖动点丢弃（配合渲染端二次曲线平滑）
                if let last = draft.points?.last, hypot(p.x - last.x, p.y - last.y) < 1.5 { break }
                draft.points?.append(p)
                if let pts = draft.points {
                    draft.rect = Self.boundingBox(of: pts)
                }
            case .line, .arrow:
                // 真实起终点跟随拖拽方向（不归一化）；Shift 吸附 45° 步进
                guard let start = draft.points?.first else { break }
                var end = p
                if shift {
                    let dx = p.x - start.x, dy = p.y - start.y
                    let angle = atan2(dy, dx)
                    let step = CGFloat.pi / 4
                    let snapped = (angle / step).rounded() * step
                    let dist = hypot(dx, dy)
                    end = CGPoint(x: start.x + cos(snapped) * dist, y: start.y + sin(snapped) * dist)
                }
                draft.points = [start, end]
                draft.rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                                    width: abs(end.x - start.x), height: abs(end.y - start.y))
            default:
                // 区域类：从按下点拖到当前点；Shift 约束正方形/正圆
                let start = draft.rect.origin
                var w = abs(p.x - start.x), h = abs(p.y - start.y)
                if shift {
                    let side = max(w, h)
                    w = side; h = side
                }
                draft.rect = CGRect(x: p.x < start.x ? start.x - w : start.x,
                                    y: p.y < start.y ? start.y - h : start.y,
                                    width: w, height: h)
            }
            drag = .drawing(draft)
            needsDisplay = true
        case .erasing:
            erase(at: p)
        case .moving(let origins, let start):
            let dx = p.x - start.x, dy = p.y - start.y
            for (id, origin) in origins {
                model.previewAnnotation(id: id) { e in
                    e.rect = origin.rect.offsetBy(dx: dx, dy: dy)
                    // line/arrow/pen/marker 的真实端点存于 points（渲染只用 points），必须同步平移
                    if origin.kind == .pen || origin.kind == .marker
                        || origin.kind == .line || origin.kind == .arrow,
                       let pts = origin.points {
                        e.points = pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
                    }
                }
            }
            needsDisplay = true
        case .handle(let id, let handle, let origin):
            let r = AnnotationGeometry.resizedRect(origin.rect, handle: handle, to: p)
            model.previewAnnotation(id: id) { e in
                e.rect = r
                switch e.kind {
                case .line, .arrow:
                    // 角句柄：距离该角较近的端点绑定到新角
                    if let corner = Self.cornerPoint(of: r, handle: handle) {
                        let dStart = Self.distance(origin.startPoint, corner)
                        let dEnd = Self.distance(origin.endPoint, corner)
                        if dStart <= dEnd {
                            e.points = [corner, origin.endPoint]
                        } else {
                            e.points = [origin.startPoint, corner]
                        }
                    }
                case .pen, .marker:
                    // 轨迹点按新旧包围盒比例映射（此前只改 rect 视觉不变）
                    if let pts = origin.points, origin.rect.width > 0.01, origin.rect.height > 0.01 {
                        let sx = r.width / origin.rect.width
                        let sy = r.height / origin.rect.height
                        e.points = pts.map {
                            CGPoint(x: r.minX + ($0.x - origin.rect.minX) * sx,
                                    y: r.minY + ($0.y - origin.rect.minY) * sy)
                        }
                    }
                case .text, .callout:
                    // 高度变化同步字号（视觉缩放一致）
                    if origin.rect.height > 0.01 {
                        e.style.fontSize = max(8, origin.style.fontSize * r.height / origin.rect.height)
                    }
                case .badge:
                    if origin.rect.height > 0.01 {
                        e.style.fontSize = max(10, origin.style.fontSize * r.height / origin.rect.height)
                    }
                default:
                    break
                }
            }
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let model else { return }
        defer {
            drag = .none
            needsDisplay = true
        }
        switch drag {
        case .drawing(let draft):
            // 过滤过小的元素
            var valid = false
            switch draft.kind {
            case .line, .arrow:
                valid = hypot(draft.rect.width, draft.rect.height) > 6
            case .pen, .marker:
                valid = (draft.points?.count ?? 0) > 1 && hypot(draft.rect.width, draft.rect.height) > 4
            default:
                valid = draft.rect.width > 6 && draft.rect.height > 6
            }
            if valid {
                model.commitAnnotation(draft)
                model.selectedAnnotationID = draft.id
                // 气泡拖完直接进入文字输入，避免产生一个“看不见的空气泡”
                if draft.kind == .callout {
                    beginTextEditing(existing: draft)
                }
            }
        case .moving(let origins, _):
            model.commitPreviewedAnnotations(origins)
        case .handle(let id, _, let origin):
            if let current = model.annotations.first(where: { $0.id == id }), current != origin {
                model.pushAnnotationOp(.modify(id: id, before: origin, after: current))
            }
        case .erasing:
            break  // 删除已在拖动中逐条入栈
        case .none:
            break
        }
    }

    /// 橡皮擦：路径命中即删（对象式，逐条入撤销栈）
    private func erase(at p: CGPoint) {
        guard let model else { return }
        let hits = model.annotations.filter { $0.hitTest(p, threshold: hitThreshold + 2) }
        for e in hits {
            model.deleteAnnotation(id: e.id)
        }
        if !hits.isEmpty { needsDisplay = true }
    }

    static func boundingBox(of points: [CGPoint]) -> CGRect {
        AnnotationGeometry.boundingBox(of: points)
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }

    /// 角句柄对应的矩形角点（边句柄返回 nil）
    static func cornerPoint(of r: CGRect, handle: CropHandle) -> CGPoint? {
        switch handle {
        case .topLeft: return CGPoint(x: r.minX, y: r.minY)
        case .topRight: return CGPoint(x: r.maxX, y: r.minY)
        case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
        case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
        default: return nil
        }
    }

    // MARK: - 键盘

    private static let annotationPasteboardType =
        NSPasteboard.PasteboardType("cn.datajoke.PicBench.annotations")

    private var imagePixelSize: CGSize? {
        guard let cg = model?.composedImage else { return nil }
        return CGSize(width: cg.width, height: cg.height)
    }

    // MARK: 菜单命令（⌘C/⌘V/⌘A 路由）

    /// 返回 false = 交回菜单/图像命令处理。
    /// 标注模式有选中对象 → 复制对象；否则复制当前图像（主窗口或贴图窗）。
    func copyForMenu() -> Bool {
        guard let model else { return false }
        if model.isAnnotateMode, !model.selectedAnnotationIDs.isEmpty {
            copySelectedAnnotations()
            return true
        }
        guard let base = model.composedImage else { return false }
        let flat = model.annotations.isEmpty
            ? base
            : AnnotationRenderer.flattened(base: base, annotations: model.annotations)
        ClipboardService.writeImage(flat)
        return true
    }

    func pasteAnnotationSelection() -> Bool {
        guard let model, model.isAnnotateMode else { return false }
        return pasteAnnotations()
    }

    func selectAllAnnotationsForMenu() -> Bool {
        guard let model, model.isAnnotateMode else { return false }
        model.selectAllAnnotations()
        needsDisplay = true
        return true
    }

    func undoAnnotationForMenu() -> Bool {
        guard let model, model.isAnnotateMode else { return false }
        model.undoAnnotation()
        needsDisplay = true
        return true
    }

    func redoAnnotationForMenu() -> Bool {
        guard let model, model.isAnnotateMode else { return false }
        model.redoAnnotation()
        needsDisplay = true
        return true
    }

    private func copySelectedAnnotations() {
        guard let model else { return }
        let selected = model.annotations.filter { model.selectedAnnotationIDs.contains($0.id) }
        guard !selected.isEmpty, let data = try? JSONEncoder().encode(selected) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: Self.annotationPasteboardType)
    }

    private func pasteAnnotations() -> Bool {
        guard let model,
              let data = NSPasteboard.general.data(forType: Self.annotationPasteboardType),
              let decoded = try? JSONDecoder().decode([Annotation].self, from: data),
              !decoded.isEmpty,
              let size = imagePixelSize else { return false }
        let copies = offsetCopies(decoded, within: size)
        model.commitBatchAnnotations(copies)
        return true
    }

    /// 复制一份元素并偏移 20pt，钳制在图内；用于粘贴与 ⌥拖拽再制
    private func offsetCopies(_ elements: [Annotation], within size: CGSize) -> [Annotation] {
        elements.map { original -> Annotation in
            var e = original
            e.id = UUID()
            var rect = e.rect.offsetBy(dx: 20, dy: 20)
            rect.origin.x = min(max(rect.minX, 0), max(0, size.width - rect.width))
            rect.origin.y = min(max(rect.minY, 0), max(0, size.height - rect.height))
            let dx = rect.minX - original.rect.minX
            let dy = rect.minY - original.rect.minY
            e.rect = rect
            if let pts = original.points {
                e.points = pts.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }
            }
            return e
        }
    }

    override func keyDown(with event: NSEvent) {
        guard let model else { return }
        let key = event.charactersIgnoringModifiers ?? ""
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // 文字输入框未持有焦点时（例如刚调完属性条），⌘↩ 仍只确认文字，不应退出标注
        if textView != nil, event.keyCode == 36, mods.contains(.command) {
            commitTextFieldIfEditing()
            return
        }
        // 标注对象剪贴板：⌘A 全选、⌘C 复制选中、⌘V 粘贴（无标注数据时交回系统复制图像）
        if mods.contains(.command) {
            switch key.lowercased() {
            case "a":
                model.selectAllAnnotations()
                needsDisplay = true
                return
            case "c":
                if !model.selectedAnnotationIDs.isEmpty {
                    copySelectedAnnotations()
                    return
                }
            case "v":
                if pasteAnnotations() {
                    needsDisplay = true
                    return
                }
            default:
                break
            }
        }

        switch key {
        case "\u{7f}", "\u{f728}":
            model.deleteSelectedAnnotation()
            needsDisplay = true
        case "\u{1b}":
            model.handleEscape()
        case "\r":
            // ⏎ 完成标注：复制含标注图像并退出（截图工作流闭环）
            model.finishAnnotationFlow()
        case " ":
            // 标注模式空格不翻页：翻页会静默清空全部标注（误触数据丢失入口）
            break
        case "]":
            // ] 置顶；⌥] 上移一层
            if mods.contains(.option) {
                model.moveSelectedForward()
            } else if mods.isEmpty {
                model.bringSelectedToFront()
            }
            needsDisplay = true
        case "[":
            // [ 置底；⌥[ 下移一层
            if mods.contains(.option) {
                model.moveSelectedBackward()
            } else if mods.isEmpty {
                model.sendSelectedToBack()
            }
            needsDisplay = true
        case "\u{f702}":
            commitTextFieldIfEditing()
            model.navigate(-1)
        case "\u{f703}":
            commitTextFieldIfEditing()
            model.navigate(1)
        default:
            // 数字键/E 切换工具（业界标配，对标 Snipaste/PixPin）
            if mods.isEmpty, let kind = AnnotationKind.allCases.first(where: {
                $0.toolShortcut?.lowercased() == key.lowercased()
            }) {
                model.annotationTool = kind
                needsDisplay = true
                return
            }
            // 其余键（R/L/X/Y/W/F/+/-…）转发给视口：两视图是兄弟节点不在同一响应者链，
            // 此前 super.keyDown 直接丢弃，标注模式下这些快捷键全部失效
            if let vp = model.zoomPanView {
                vp.keyDown(with: event)
            } else {
                // 无视口（截图遮罩）：显式交给父视图（选区的 ⏎ / Esc / 方向键）
                nextResponder?.keyDown(with: event)
            }
        }
    }

    /// 标注模式下右键菜单（与视口一致）
    override func rightMouseDown(with event: NSEvent) {
        guard model?.isAnnotateMode == true else {
            super.rightMouseDown(with: event)
            return
        }
        let p = convert(event.locationInWindow, from: nil)
        model?.buildContextMenu().popUp(positioning: nil, at: p, in: self)
    }

    // MARK: - 文字输入（多行 NSTextView；回车换行、⌘↩ 或点外部确认、Esc 取消）

    private var textView: NSTextView?
    private var pendingTextPixel: CGPoint?
    /// 双击编辑的元素与编辑前快照（确认时入撤销栈）
    private var editingID: UUID?
    private var editingBefore: Annotation?

    private func showTextField(at viewPoint: NSPoint, pixel: CGPoint) {
        setupTextView(at: viewPoint, pixel: pixel, existing: nil)
    }

    /// 双击已有文字/序号进入编辑
    private func beginTextEditing(existing: Annotation) {
        let r = toScreen(existing.rect)
        setupTextView(at: CGPoint(x: r.minX, y: r.minY - 3),
                      pixel: existing.rect.origin,
                      existing: existing)
    }

    private func setupTextView(at viewPoint: NSPoint, pixel: CGPoint, existing: Annotation?) {
        cancelTextFieldIfEditing()
        guard let model else { return }
        // 编辑已有元素时用元素自己的样式；新建时用当前工具样式
        let style = existing?.style ?? model.annotationStyle
        let scale = max(vs.scale, 0.05)
        let wrapWidthPixels = style.textMaxWidth
        let wrapped = wrapWidthPixels > 0
        // 软换行时输入框随画布缩放（所见即所得）；不换行时保留原有大字号输入体验
        // （截图遮罩内一律所见即所得）
        let fontSize = wysiwygTextEditing
            ? max(9, style.fontSize * scale)
            : (wrapped ? max(9, style.fontSize * scale) : max(14, style.fontSize))
        let tv = NSTextView()
        tv.font = .systemFont(ofSize: fontSize, weight: .semibold)
        tv.isRichText = false
        tv.drawsBackground = true
        tv.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.96)
        tv.textColor = NSColor(srgbRed: style.color.r,
                               green: style.color.g,
                               blue: style.color.b, alpha: 1)
        if wrapped {
            let width = max(120, wrapWidthPixels * scale)
            tv.textContainer?.widthTracksTextView = true
            tv.textContainer?.containerSize = CGSize(width: width,
                                                     height: CGFloat.greatestFiniteMagnitude)
            tv.isHorizontallyResizable = false
            tv.isVerticallyResizable = true
            tv.frame = CGRect(x: viewPoint.x, y: viewPoint.y,
                              width: width, height: fontSize * 1.35 + 14)
        } else {
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude)
            tv.isHorizontallyResizable = true
            tv.isVerticallyResizable = true
            tv.frame = CGRect(x: viewPoint.x, y: viewPoint.y,
                              width: 220, height: fontSize * 1.35 + 14)
        }
        tv.autoresizingMask = []
        tv.delegate = self
        addSubview(tv)
        self.textView = tv
        clampTextViewFrame()   // 须在 textView 赋值之后（钳制读取的是 self.textView）
        window?.makeFirstResponder(tv)
        self.pendingTextPixel = pixel
        self.editingID = existing?.id
        self.editingBefore = existing
        if let existing {
            // 编辑已有文字时选中它，属性条（字号/颜色/换行）才作用于这个元素
            model.selectedAnnotationID = existing.id
            tv.string = existing.text ?? ""
            refitTextViewFrame()
        }
    }

    /// 输入框尺寸跟随内容：软换行只增高，不换行横向增长（所见即所得）
    private func refitTextViewFrame() {
        guard let tv = textView, let container = tv.textContainer else { return }
        let used = tv.layoutManager?.usedRect(for: container) ?? .zero
        let fs = tv.font?.pointSize ?? 16
        if tv.textContainer?.widthTracksTextView == true {
            tv.frame.size.height = max(fs * 1.35 + 14, used.height + 16)
        } else {
            tv.frame.size = CGSize(width: max(160, used.width + 26),
                                   height: max(fs * 1.35 + 14, used.height + 16))
        }
        clampTextViewFrame()
    }

    /// 截图遮罩内：输入框整体保持在画布（选区）范围内
    private func clampTextViewFrame() {
        guard clampsTextEditingToBounds, let tv = textView else { return }
        var frame = tv.frame
        frame.origin.x = min(max(frame.minX, 0), max(0, bounds.width - frame.width))
        frame.origin.y = min(max(frame.minY, 0), max(0, bounds.height - frame.height))
        tv.frame = frame
    }

    /// 属性条修改字号/颜色/换行宽度时，实时同步正在显示的文字输入框
    func updateEditingTextStyle(_ style: AnnotationStyle) {
        guard let tv = textView else { return }
        let scale = max(vs.scale, 0.05)
        let wrapped = style.textMaxWidth > 0
        let fontSize = wysiwygTextEditing
            ? max(9, style.fontSize * scale)
            : (wrapped ? max(9, style.fontSize * scale) : max(14, style.fontSize))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let color = NSColor(srgbRed: style.color.r,
                            green: style.color.g,
                            blue: style.color.b, alpha: 1)
        tv.font = font
        tv.textColor = color
        // isRichText=false 时字体不一定回写到已有文本，直接刷一次属性确保整段同步
        if let storage = tv.textStorage, storage.length > 0 {
            storage.beginEditing()
            storage.addAttributes([.font: font, .foregroundColor: color],
                                  range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        if wrapped {
            let width = max(120, style.textMaxWidth * scale)
            tv.textContainer?.widthTracksTextView = true
            tv.textContainer?.containerSize = CGSize(width: width,
                                                     height: CGFloat.greatestFiniteMagnitude)
            tv.isHorizontallyResizable = false
            tv.isVerticallyResizable = true
            tv.frame.size.width = width
        } else {
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = CGSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude)
            tv.isHorizontallyResizable = true
            tv.isVerticallyResizable = true
        }
        refitTextViewFrame()
    }

    /// 取消文字输入（Esc）
    func cancelTextFieldIfEditing() {
        guard textView != nil else { return }
        let editing = editingID
        let original = editingBefore
        textView?.removeFromSuperview()
        textView = nil
        pendingTextPixel = nil
        editingID = nil
        editingBefore = nil
        // 新建气泡/文字时 Esc：不要留下一个空元素
        if let editing, let original, original.text?.isEmpty ?? true {
            model?.deleteAnnotation(id: editing)
        }
        window?.makeFirstResponder(self)
    }

    func commitTextFieldIfEditing() {
        guard let tv = textView else { return }
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines)
        tv.removeFromSuperview()
        textView = nil
        window?.makeFirstResponder(self)
        let pixel = pendingTextPixel
        let editID = editingID
        pendingTextPixel = nil
        editingID = nil
        editingBefore = nil
        guard let model else { return }

        if let editID {
            // 编辑已有：清空文本 = 删除元素
            if text.isEmpty {
                model.deleteAnnotation(id: editID)
            } else {
                model.modifyAnnotation(id: editID) { e in
                    e.text = text
                    if e.kind == .text {
                        let size = AnnotationRenderer.measureText(text, fontSize: e.style.fontSize,
                                                                  maxWidth: e.style.textMaxWidth)
                        e.rect = CGRect(origin: e.rect.origin, size: size)
                    }
                }
                model.selectedAnnotationID = editID
            }
        } else if let pixel, !text.isEmpty {
            let size = AnnotationRenderer.measureText(text, fontSize: model.annotationStyle.fontSize,
                                                      maxWidth: model.annotationStyle.textMaxWidth)
            let e = Annotation(kind: .text,
                               rect: CGRect(origin: pixel, size: size),
                               text: text,
                               style: model.annotationStyle)
            model.commitAnnotation(e)
            model.selectedAnnotationID = e.id
        }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, model?.isAnnotateMode == true {
            window?.makeFirstResponder(self)
        }
    }

    // MARK: - 重绘门控（悬停取色等无关状态变化不再触发整画布重绘）

    private var lastViewState: ViewState?
    private var lastAnnotations: [Annotation] = []
    private var lastSelected: UUID?
    private var lastSelectedIDs: Set<UUID> = []
    private var lastAnnotateMode = false
    private var lastGeneration = -1

    /// 仅在影响绘制的状态变化时置脏（此前 updateNSView 无条件重绘，鼠标悬停 60~120Hz 全画布重画）
    func refreshIfDirty() {
        guard let model else { return }
        let vs = status?.viewState ?? ViewState()
        if vs == lastViewState,
           model.annotations == lastAnnotations,
           model.selectedAnnotationID == lastSelected,
           model.selectedAnnotationIDs == lastSelectedIDs,
           model.isAnnotateMode == lastAnnotateMode,
           model.displayGeneration == lastGeneration {
            return
        }
        lastViewState = vs
        lastAnnotations = model.annotations
        lastSelected = model.selectedAnnotationID
        lastSelectedIDs = model.selectedAnnotationIDs
        lastAnnotateMode = model.isAnnotateMode
        lastGeneration = model.displayGeneration
        needsDisplay = true
    }
}

// MARK: - 文字输入框委托（Esc 取消 / ⌘↩ 确认 / 尺寸自适应）
extension AnnotationCanvasNSView: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        refitTextViewFrame()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelTextFieldIfEditing()
            return true
        }
        // ⌘↩ 确认（回车本身换行，支持多行）
        if commandSelector == #selector(NSResponder.insertNewline(_:)),
           let ev = NSApp.currentEvent,
           ev.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
            commitTextFieldIfEditing()
            return true
        }
        return false
    }
}

// MARK: - SwiftUI 桥

/// 主窗口的标注画布桥（贴图窗与截图遮罩直接用 AppKit 装 AnnotationCanvasNSView）
struct AnnotationCanvasView: NSViewRepresentable {
    @ObservedObject var model: AppModel
    @ObservedObject var status: ViewportStatus

    init(model: AppModel) {
        self.model = model
        self.status = model.status
    }

    func makeNSView(context: Context) -> AnnotationCanvasNSView {
        let v = AnnotationCanvasNSView()
        v.model = model
        v.status = status
        return v
    }

    func updateNSView(_ view: AnnotationCanvasNSView, context: Context) {
        view.model = model
        view.status = status
        model.annotationCanvasView = view
        // 底图变化时清空马赛克缓存（tile 内容依赖源图像素）
        if view.lastCacheGeneration != model.displayGeneration {
            view.lastCacheGeneration = model.displayGeneration
            view.clearMosaicCache()
        }
        // 退出标注模式时收掉未结算的文字输入框，并把键盘焦点交还视口
        // （否则画布仍持 firstResponder 且视口的 focusHeldBySibling 会拒绝收回，裸键全部失效）
        if !model.isAnnotateMode {
            view.cancelTextFieldIfEditing()
            if let window = view.window, window.firstResponder is AnnotationCanvasNSView,
               let vp = model.zoomPanView {
                window.makeFirstResponder(vp)
            }
        }
        // 标注常显（非标注模式由 hitTest 返回 nil 透传鼠标，只读渲染）；
        // 只在相关状态变化时置脏（hover/百分比等高频变化不重绘画布）
        view.refreshIfDirty()
        if model.isAnnotateMode, let window = view.window,
           !(window.firstResponder is AnnotationCanvasNSView),
           !(window.firstResponder is NSTextView) {
            window.makeFirstResponder(view)
        }
    }
}
