import AppKit
import PicCore

// MARK: - 截图工具条（QQ / 企微式：左侧标注工具，右侧动作；编辑时多一行样式）

/// 工具条上的用户动作（SelectionView 转发给 controller / 标注宿主）
enum CaptureToolbarAction {
    /// nil = 选择工具（只移动/缩放选区，不绘制）
    case tool(AnnotationKind?)
    case undo, redo
    case pin, save, ocr
    case gif, scroll, editInMainWindow
    case cancel, finish
    case color(AnnotationColor)
    case size(CGFloat)
}

/// 工具条渲染所需的状态快照（标注状态变化后由 SelectionView 传入）
struct CaptureToolbarState {
    var selectedTool: AnnotationKind?
    var canUndo = false
    var canRedo = false
    /// 是否显示样式行（编辑态且当前工具有可调样式）
    var showsStyleRow = false
    /// 属性读数基准：选中元素的类型/样式，否则当前工具
    var effectiveKind: AnnotationKind?
    var effectiveStyle = AnnotationStyle()
}

/// 悬停提示在遮罩窗内自绘（见 ToolbarTipView）：系统 toolTip 的窗口层级（103）低于遮罩窗（1000），
/// 会被工具条自身盖住，所以这里不用 `toolTip`，改为跟踪区 + 延迟显示。
final class CaptureToolbar: NSView {

    var onAction: ((CaptureToolbarAction) -> Void)?

    private let showsTools: Bool
    private var row1: [NSView] = []
    private var row2: [NSView] = []
    private var pointerButton: FlatIconButton?
    private var toolButtons: [AnnotationKind: FlatIconButton] = [:]
    private var undoButton: FlatIconButton?
    private var redoButton: FlatIconButton?
    private var swatches: [SwatchButton] = []
    private var sizeControl: NSSegmentedControl?
    private var state = CaptureToolbarState()

    /// 自绘悬停提示：提示层、延迟任务、当前悬停的控件，以及各控件的提示文案（按需求值）
    private let tipView = ToolbarTipView()
    private var tipTimer: DispatchWorkItem?
    private var tipHovered: NSView?
    private var tipTexts: [ObjectIdentifier: () -> String?] = [:]
    private let tipDelay: TimeInterval = 0.45

    static let pad: CGFloat = 6
    static let spacing: CGFloat = 2
    static let buttonSize: CGFloat = 28
    static let styleRowHeight: CGFloat = 24

    /// - Parameters:
    ///   - showsTools: 是否显示标注工具行（GIF 录制入口不标注，只保留动作）
    ///   - finishTitle: 右侧主按钮文案（截图为「确定」，GIF 入口为「开始录制」）
    ///   - finishSymbol: 右侧主按钮左侧 SF Symbol（截图为 `"checkmark"`）
    ///   - finishTip: 右侧主按钮的悬停提示（说明它执行的动作）
    init(showsTools: Bool, finishTitle: String, finishSymbol: String? = nil, finishTip: String) {
        self.showsTools = showsTools
        super.init(frame: .zero)
        build(finishTitle: finishTitle, finishSymbol: finishSymbol, finishTip: finishTip)
        setAccessibilityElement(false)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) {
        showsTools = false
        super.init(coder: coder)
        fatalError(L10n.t("init(coder:) 未实现"))
    }

    /// Tab 进入工具条时的第一个按钮
    var firstKeyView: NSView? { row1.first }

    /// 当前内容所需尺寸（含内边距；编辑态含样式行）
    var preferredSize: CGSize {
        let height = Self.pad * 2 + Self.buttonSize
            + (state.showsStyleRow ? 4 + Self.styleRowHeight : 0)
        return CGSize(width: Self.pad * 2 + contentWidth(row1), height: height)
    }

    func refresh(_ state: CaptureToolbarState) {
        self.state = state
        pointerButton?.state = showsTools && state.selectedTool == nil ? .on : .off
        for (kind, button) in toolButtons {
            button.state = kind == state.selectedTool ? .on : .off
        }
        undoButton?.isEnabled = state.canUndo
        redoButton?.isEnabled = state.canRedo
        for swatch in swatches {
            swatch.isSelected = swatch.color.hex == state.effectiveStyle.color.hex
        }
        configureSizeControl(kind: state.effectiveKind)
        for item in row2 { item.isHidden = !state.showsStyleRow }
        // 悬停中的控件被隐藏（如切到橡皮擦时尺寸档位消失）收不到 mouseExited，这里兜底收起
        if tipHovered?.isHidden == true { hideTip() }
        needsLayout = true
        needsDisplay = true
    }

    // MARK: 构建

    private func build(finishTitle: String, finishSymbol: String?, finishTip: String) {
        var items: [NSView] = []
        if showsTools {
            let pointer = FlatIconButton(symbol: "cursorarrow")
            installTip(pointer) { L10n.t("选择（只移动/缩放选区）") }
            pointer.setAccessibilityLabel(L10n.t("选择工具"))
            pointer.target = self
            pointer.action = #selector(pointerTapped)
            items.append(pointer)
            pointerButton = pointer
            for (index, kind) in AnnotationKind.allCases.enumerated() {
                let button = FlatIconButton(symbol: kind == .badge ? nil : kind.symbolName,
                                            text: kind == .badge ? "1" : nil)
                installTip(button) {
                    kind.toolShortcut.map {
                        L10n.isEnglish ? "\(kind.displayName) (\($0))" : "\(kind.displayName)（\($0)）"
                    } ?? kind.displayName
                }
                button.setAccessibilityLabel(kind.displayName)
                button.tag = index
                button.target = self
                button.action = #selector(toolTapped(_:))
                items.append(button)
                toolButtons[kind] = button
            }
            items.append(ToolbarSeparator())
            undoButton = actionButton("arrow.uturn.backward", L10n.t("撤销（⌘Z）"), #selector(undoTapped))
            redoButton = actionButton("arrow.uturn.forward", L10n.t("重做（⇧⌘Z）"), #selector(redoTapped))
            items += [undoButton!, redoButton!, ToolbarSeparator()]
        }
        items.append(actionButton("pin.fill", L10n.t("贴图：把截图固定在屏幕上"), #selector(pinTapped)))
        items.append(actionButton("square.and.arrow.down", L10n.t("保存：另存为图片文件"), #selector(saveTapped)))
        items.append(actionButton("text.viewfinder", L10n.t("识别文字（OCR）…"), #selector(ocrTapped)))
        items.append(ToolbarSeparator())
        let more = FlatIconButton(symbol: "ellipsis")
        installTip(more) { L10n.t("更多：GIF 录制 / 滚动长截图 / 在主窗口编辑") }
        more.setAccessibilityLabel(L10n.t("更多"))
        more.target = self
        more.action = #selector(moreTapped)
        items.append(more)
        items.append(ToolbarSeparator())
        let cancel = FlatIconButton(symbol: "xmark")
        installTip(cancel) { L10n.t("取消截图（Esc）") }
        cancel.setAccessibilityLabel(L10n.t("取消"))
        cancel.target = self
        cancel.action = #selector(cancelTapped)
        items.append(cancel)
        let finish = ProminentButton(title: finishTitle, symbol: finishSymbol)
        installTip(finish) { finishTip }
        finish.target = self
        finish.action = #selector(finishTapped)
        items.append(finish)
        row1 = items

        // 样式行：色板 + 三档尺寸（粗细/字号/粒度/浓度，随工具）
        var styleItems: [NSView] = []
        for color in AnnotationColor.palette {
            let swatch = SwatchButton(color: color)
            installTip(swatch) { L10n.t("标注颜色") }
            swatch.target = self
            swatch.action = #selector(swatchTapped(_:))
            styleItems.append(swatch)
            swatches.append(swatch)
        }
        styleItems.append(ToolbarSeparator())
        let control = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectOne,
                                         target: self, action: #selector(sizeTapped(_:)))
        control.controlSize = .small
        installTip(control) { [weak self] in self?.sizeSpec(for: self?.state.effectiveKind)?.name }
        styleItems.append(control)
        sizeControl = control
        row2 = styleItems

        (row1 + row2).forEach(addSubview)
        addSubview(tipView)   // 提示层最后加，压在所有控件之上
    }

    private func actionButton(_ symbol: String, _ tip: String, _ action: Selector) -> FlatIconButton {
        let button = FlatIconButton(symbol: symbol)
        installTip(button) { tip }
        button.setAccessibilityLabel(tip)
        button.target = self
        button.action = action
        return button
    }

    // MARK: 悬停提示

    /// 给控件挂一个 owner 为工具条的跟踪区；文案按需求值（尺寸档位的名称随工具变化）
    private func installTip(_ view: NSView, _ text: @escaping () -> String?) {
        tipTexts[ObjectIdentifier(view)] = text
        view.addTrackingArea(NSTrackingArea(rect: .zero,
                                            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                            owner: self, userInfo: ["view": view]))
    }

    /// 点击控件后收起提示
    func hideTip() {
        tipTimer?.cancel()
        tipTimer = nil
        tipView.hide()
    }

    override func mouseEntered(with event: NSEvent) {
        guard let view = event.trackingArea?.userInfo?["view"] as? NSView,
              let text = tipTexts[ObjectIdentifier(view)]?() else { return }
        tipHovered = view
        tipTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.tipView.show(text, anchor: view)
        }
        tipTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + tipDelay, execute: work)
    }

    /// 相邻控件间移动时，entered(新控件) 可能先于 exited(旧控件) 到达；
    /// 只在离开的正是当前悬停控件时才取消，避免误取消新控件的延迟任务
    override func mouseExited(with event: NSEvent) {
        guard let view = event.trackingArea?.userInfo?["view"] as? NSView, view === tipHovered else { return }
        tipHovered = nil
        hideTip()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { hideTip() }   // 工具条被移除时不再触发延迟显示
    }

    // MARK: 布局（手工排布：各项取固有尺寸，从左到右）

    private func intrinsicSize(_ view: NSView) -> CGSize {
        if let control = view as? NSSegmentedControl { return control.fittingSize }
        let size = view.intrinsicContentSize
        return size.width == NSView.noIntrinsicMetric || size == .zero ? view.fittingSize : size
    }

    private func contentWidth(_ items: [NSView]) -> CGFloat {
        guard !items.isEmpty else { return 0 }
        let sum = items.reduce(CGFloat(0)) { $0 + intrinsicSize($1).width }
        return sum + Self.spacing * CGFloat(items.count - 1)
    }

    private func layoutRow(_ items: [NSView], y: CGFloat, rowHeight: CGFloat) {
        var x = Self.pad
        for item in items {
            let size = intrinsicSize(item)
            item.frame = CGRect(x: x, y: y + (rowHeight - size.height) / 2,
                                width: size.width, height: size.height)
            x += size.width + Self.spacing
        }
    }

    override func layout() {
        super.layout()
        layoutRow(row1, y: bounds.height - Self.pad - Self.buttonSize, rowHeight: Self.buttonSize)
        if state.showsStyleRow {
            layoutRow(row2, y: Self.pad, rowHeight: Self.styleRowHeight)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9)
        NSColor(white: 0.13, alpha: 0.95).setFill()
        path.fill()
        NSColor(white: 1, alpha: 0.10).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .arrow)
    }

    // MARK: 样式行

    /// 三档尺寸的取值随工具：描边类=线宽，文字类=字号，马赛克=粒度，高亮=浓度
    private func sizeSpec(for kind: AnnotationKind?) -> (name: String, labels: [String],
                                                          values: [CGFloat], current: CGFloat)? {
        guard let kind else { return nil }
        let style = state.effectiveStyle
        let thin = [L10n.t("细"), L10n.t("中"), L10n.t("粗")]
        switch kind {
        case .arrow, .rect, .ellipse, .line, .pen, .callout:
            return (L10n.t("粗细"), thin, [4, 6, 12], style.lineWidth)
        case .marker:
            return (L10n.t("粗细"), thin, [16, 24, 40], style.lineWidth)
        case .text, .badge:
            return (L10n.t("字号"), [L10n.t("小"), L10n.t("中"), L10n.t("大")], [28, 48, 72], style.fontSize)
        case .mosaic:
            return (L10n.t("粒度"), thin, [12, 18, 28], CGFloat(style.mosaicCell))
        case .highlight:
            return (L10n.t("浓度"), [L10n.t("淡"), L10n.t("中"), L10n.t("浓")], [0.25, 0.4, 0.6], style.alpha)
        case .eraser:
            return nil
        }
    }

    private func configureSizeControl(kind: AnnotationKind?) {
        guard let control = sizeControl else { return }
        guard let spec = sizeSpec(for: kind) else {
            control.isHidden = true
            return
        }
        control.isHidden = false
        for (index, label) in spec.labels.enumerated() {
            control.setLabel(label, forSegment: index)
        }
        // 当前值不在三档上（主窗口调过滑杆）时不点亮任何一段
        control.selectedSegment = spec.values.firstIndex { abs($0 - spec.current) < 0.01 } ?? -1
        control.sizeToFit()
    }

    // MARK: 动作

    @objc private func pointerTapped() { onAction?(.tool(nil)) }
    @objc private func toolTapped(_ sender: NSButton) {
        onAction?(.tool(AnnotationKind.allCases[sender.tag]))
    }
    @objc private func undoTapped() { onAction?(.undo) }
    @objc private func redoTapped() { onAction?(.redo) }
    @objc private func pinTapped() { onAction?(.pin) }
    @objc private func saveTapped() { onAction?(.save) }
    @objc private func ocrTapped() { onAction?(.ocr) }
    @objc private func cancelTapped() { onAction?(.cancel) }
    @objc private func finishTapped() { onAction?(.finish) }

    @objc private func moreTapped(_ sender: NSButton) {
        hideTip()   // 菜单不经过 handleToolbar，提示会留在菜单后面
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        add(L10n.t("GIF 录制（选区）"), #selector(gifTapped))
        add(L10n.t("滚动长截图（选区）"), #selector(scrollTapped))
        menu.addItem(.separator())
        add(L10n.t("在主窗口编辑…"), #selector(editTapped))
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.frame.minY), in: self)
    }
    @objc private func gifTapped() { onAction?(.gif) }
    @objc private func scrollTapped() { onAction?(.scroll) }
    @objc private func editTapped() { onAction?(.editInMainWindow) }

    @objc private func swatchTapped(_ sender: SwatchButton) {
        onAction?(.color(sender.color))
    }

    @objc private func sizeTapped(_ sender: NSSegmentedControl) {
        guard let spec = sizeSpec(for: state.effectiveKind),
              sender.selectedSegment >= 0, sender.selectedSegment < spec.values.count else { return }
        onAction?(.size(spec.values[sender.selectedSegment]))
    }
}

// MARK: - 子控件

/// 扁平图标按钮：无描边，自绘悬停/选中底色，图标按状态着色（遮罩底色深，不能依赖系统模板色）
final class FlatIconButton: NSButton {
    private let symbol: String?
    private let text: String?
    private let size: CGFloat
    private var hovered = false {
        didSet { if hovered != oldValue { needsDisplay = true } }
    }
    /// 自绘悬停用的跟踪区：只增删这一个，不动其它 owner 的跟踪区
    /// （此前每次 updateTrackingAreas 都清空全部跟踪区，会把系统 toolTip 等跟踪区一并删掉）
    private var hoverArea: NSTrackingArea?

    init(symbol: String?, text: String? = nil, size: CGFloat = CaptureToolbar.buttonSize) {
        self.symbol = symbol
        self.text = text
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        isBordered = false
        title = ""
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        if selected {
            NSColor.controlAccentColor.withAlphaComponent(0.34).setFill()
        } else if hovered {
            NSColor.white.withAlphaComponent(0.14).setFill()
        }
        if selected || hovered {
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }

        let tint: NSColor = !isEnabled
            ? NSColor.white.withAlphaComponent(0.32)
            : (selected ? NSColor.controlAccentColor : NSColor.white)
        if let text {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: size * 0.46, weight: .bold),
                .foregroundColor: tint,
            ]
            let textSize = (text as NSString).size(withAttributes: attrs)
            (text as NSString).draw(at: CGPoint(x: (bounds.width - textSize.width) / 2,
                                               y: (bounds.height - textSize.height) / 2),
                                    withAttributes: attrs)
        } else if let symbol, let image = Self.symbolImage(symbol, size: size, tint: tint) {
            let imageSize = image.size
            image.draw(in: CGRect(x: (bounds.width - imageSize.width) / 2,
                                  y: (bounds.height - imageSize.height) / 2,
                                  width: imageSize.width, height: imageSize.height),
                       from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
        }
    }

    /// 用调色板配置给符号着色（模板图默认跟随系统外观，浅色模式下会是黑色）
    static func symbolImage(_ name: String, size: CGFloat, tint: NSColor) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return nil }
        let config = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        return base.withSymbolConfiguration(config)
    }
}

/// 实心按钮：填充色底 + 白字，可带左侧符号。「完成」用强调色，录制 HUD 的「停止」用红色
final class ProminentButton: NSButton {
    private let label: String
    private let symbol: String?
    private let fillColor: NSColor

    init(title: String, symbol: String? = nil, fillColor: NSColor = .controlAccentColor) {
        label = title
        self.symbol = symbol
        self.fillColor = fillColor
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        setAccessibilityLabel(label)
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    override var intrinsicContentSize: NSSize {
        let width = (label as NSString).size(withAttributes: Self.attributes).width
        return NSSize(width: ceil(width) + 28 + (symbol == nil ? 0 : 16), height: 26)
    }

    private static var attributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white]
    }

    /// 按下时略微变淡，给出点击反馈
    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        (isHighlighted ? fillColor.withAlphaComponent(0.8) : fillColor).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        let textSize = (label as NSString).size(withAttributes: Self.attributes)
        // 文字居中；带符号时符号靠左、文字在符号右侧的剩余区域内居中
        var textMinX: CGFloat = 0
        var textWidth = bounds.width
        if let symbol, let image = FlatIconButton.symbolImage(symbol, size: 22, tint: .white) {
            let imageRect = CGRect(x: 9, y: (bounds.height - image.size.height) / 2,
                                   width: image.size.width, height: image.size.height)
            image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: nil)
            textMinX = imageRect.maxX + 5
            textWidth = bounds.width - textMinX - 8
        }
        (label as NSString).draw(at: CGPoint(x: textMinX + (textWidth - textSize.width) / 2,
                                            y: (bounds.height - textSize.height) / 2),
                                 withAttributes: Self.attributes)
    }
}

/// 色板圆点
final class SwatchButton: NSButton {
    let color: AnnotationColor
    var isSelected = false {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    init(color: AnnotationColor) {
        self.color = color
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        isBordered = false
        title = ""
        setAccessibilityRole(.button)
        setAccessibilityLabel(L10n.t("标注颜色"))
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    override var intrinsicContentSize: NSSize { NSSize(width: 20, height: 20) }

    override func draw(_ dirtyRect: NSRect) {
        let diameter: CGFloat = isSelected ? 18 : 15
        let rect = CGRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2,
                          width: diameter, height: diameter)
        NSColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1).setFill()
        let dot = NSBezierPath(ovalIn: rect)
        dot.fill()
        NSColor.white.withAlphaComponent(isSelected ? 0.95 : 0.25).setStroke()
        dot.lineWidth = isSelected ? 1.5 : 0.5
        dot.stroke()
    }
}

/// 分组分隔线（两侧各留一组间距）
final class ToolbarSeparator: NSView {
    override var intrinsicContentSize: NSSize {
        CGSize(width: CaptureToolbar.spacing * 2 + 9, height: 16)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.18).setFill()
        NSBezierPath(rect: NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height)).fill()
    }
}

/// 工具条的自绘悬停提示（工具条的子视图，可伸出工具条边界）。
/// 系统 toolTip 的窗口层级（103）低于遮罩窗（1000），会被工具条自己盖住，所以在遮罩窗内另画一层；
/// 浅底深字，在深色遮罩上对比明确。
final class ToolbarTipView: NSView {
    private var text = ""

    init() {
        super.init(frame: .zero)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError(L10n.t("init(coder:) 未实现")) }

    private static let font = NSFont.systemFont(ofSize: 11)
    private static let insetX: CGFloat = 8
    private static let insetY: CGFloat = 4
    /// 提示框四周留给阴影的边距
    private static let shadowMargin: CGFloat = 4

    private static var attributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor(white: 0.1, alpha: 1)]
    }

    /// 显示并相对 anchor 定位：默认在工具条下方，贴到屏幕底边时改到上方；水平方向不出屏
    func show(_ text: String, anchor: NSView) {
        self.text = text
        let textSize = (text as NSString).size(withAttributes: Self.attributes)
        let size = CGSize(width: ceil(textSize.width) + Self.insetX * 2,
                          height: ceil(textSize.height) + Self.insetY * 2)
        // anchor 与本视图同为工具条的子视图；非翻转坐标（y 向上）
        guard let bar = anchor.superview, let host = bar.superview else { return }
        let barFrame = bar.frame
        let gap: CGFloat = 6
        var y = -gap - size.height                      // 工具条下方
        if barFrame.minY < size.height + gap {          // 下方放不下：改到工具条上方
            y = bar.bounds.height + gap
        }
        let minX = 4 - barFrame.minX                    // 宿主视图内水平钳制
        let maxX = host.bounds.width - 4 - size.width - barFrame.minX
        let x = min(max(anchor.frame.midX - size.width / 2, minX), max(minX, maxX))
        // 视图四周多留一圈给阴影（图层化视图会裁掉边界外的绘制）
        frame = CGRect(x: x - Self.shadowMargin, y: y - Self.shadowMargin,
                       width: size.width + Self.shadowMargin * 2,
                       height: size.height + Self.shadowMargin * 2)
        isHidden = false
        needsDisplay = true
    }

    func hide() { isHidden = true }

    /// 提示层不拦截鼠标
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: Self.shadowMargin, dy: Self.shadowMargin)
        let path = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        shadow.shadowBlurRadius = 5
        shadow.set()
        NSColor(white: 0.97, alpha: 1).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 1
        path.stroke()

        let textSize = (text as NSString).size(withAttributes: Self.attributes)
        (text as NSString).draw(at: CGPoint(x: box.minX + (box.width - textSize.width) / 2,
                                            y: box.minY + (box.height - textSize.height) / 2),
                                withAttributes: Self.attributes)
    }
}
