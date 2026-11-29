import SwiftUI
import PicCore

/// 标注模式覆盖 UI：顶部属性条 + 左侧两列工具网格
///
/// 设计要点：
/// - 属性条按窗口宽度三段自适应（单行 / 双行 / 紧凑 Popover），不再裁掉最右侧控件。
/// - 左侧工具栏改为两列网格，最小窗口高度下也能完整显示，并避让底部信息条。
/// - 所有工具都有自定义悬停提示（名称 + 快捷键），比系统 `.help` 更快、更明确。
struct AnnotationToolbar: View {
    @ObservedObject var model: AppModel

    /// 滑杆拖动事务基准（拖动中只预览不入栈，松手一次性入栈——此前每格一条撤销记录）
    @State private var styleDragBase: [UUID: Annotation]?

    /// 同一时间只允许一个属性 Popover 打开，避免颜色面板与样式面板叠在一起
    private enum ActivePopover { case color, style, help }
    @State private var activePopover: ActivePopover?

    private var colorPopoverBinding: Binding<Bool> {
        Binding(get: { activePopover == .color },
                set: { activePopover = $0 ? .color : nil })
    }

    private var stylePopoverBinding: Binding<Bool> {
        Binding(get: { activePopover == .style },
                set: { activePopover = $0 ? .style : nil })
    }

    private var helpPopoverBinding: Binding<Bool> {
        Binding(get: { activePopover == .help },
                set: { activePopover = $0 ? .help : nil })
    }

    var body: some View {
        VStack(spacing: 4) {
            propertyBar
                .padding(.top, 6)

            GeometryReader { geo in
                HStack(alignment: .top, spacing: 0) {
                    toolRail(availableHeight: geo.size.height)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
            }

            // 给底部信息条/缩略图条留位，避免退出按钮被覆盖
            Color.clear
                .frame(height: model.bottomChromeHeight + 8)
                .allowsHitTesting(false)
        }
        .padding(.bottom, 4)
    }

    // MARK: - 左侧工具网格

    private func railButtonSize(for height: CGFloat) -> CGFloat {
        if height >= 300 { return 28 }
        if height >= 250 { return 24 }
        if height >= 210 { return 22 }
        return 20
    }

    private func toolRail(availableHeight: CGFloat) -> some View {
        let size = railButtonSize(for: availableHeight)
        let spacing: CGFloat = size >= 24 ? 2 : 1
        let columns = [
            GridItem(.fixed(size), spacing: spacing),
            GridItem(.fixed(size), spacing: spacing)
        ]

        return VStack(spacing: 5) {
            LazyVGrid(columns: columns, spacing: spacing) {
                ForEach(AnnotationKind.allCases, id: \.rawValue) { kind in
                    toolButton(kind, size: size)
                        .modifier(HoverTip(title: kind.displayName,
                                           shortcut: kind.toolShortcut,
                                           offsetX: size * 2 + 10))
                }
                railActionButton("arrow.uturn.backward", size: size,
                                 help: L10n.t("撤销标注（⌘Z）"),
                                 disabled: !model.canUndoAnnotation) {
                    model.undoAnnotation()
                }
                railActionButton("arrow.uturn.forward", size: size,
                                 help: L10n.t("重做标注（⇧⌘Z）"),
                                 disabled: !model.canRedoAnnotation) {
                    model.redoAnnotation()
                }
                railActionButton("trash", size: size,
                                 help: L10n.t("删除选中（Delete）"),
                                 disabled: model.selectedAnnotationID == nil) {
                    model.deleteSelectedAnnotation()
                }
            }

            Divider().frame(width: size * 2 + spacing)

            Button { model.toggleAnnotateMode() } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: size * 0.46))
                    .frame(width: size * 2 + spacing, height: size)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.t("退出标注（Esc）"))
            .modifier(HoverTip(title: L10n.t("退出标注"), shortcut: "Esc",
                               offsetX: size * 2 + spacing + 10))
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .shadow(radius: 3, y: 1)
        .fixedSize()
    }

    private func toolButton(_ kind: AnnotationKind, size: CGFloat) -> some View {
        let selected = model.annotationTool == kind
        return Button {
            model.annotationTool = kind
        } label: {
            ZStack {
                if selected {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.accentColor.opacity(0.22))
                }
                if kind == .badge {
                    Text("1")
                        .font(.system(size: size * 0.52, weight: .bold))
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                } else {
                    Image(systemName: kind.symbolName)
                        .font(.system(size: size * 0.46))
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                }
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(kind.toolShortcut.map {
            L10n.t("%@，快捷键 %@", kind.displayName, $0)
        } ?? kind.displayName)
    }

    private func railActionButton(_ symbol: String, size: CGFloat, help: String,
                                  disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.42))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }

    // MARK: - 顶部属性条（三段自适应）

    private var propertyBar: some View {
        ViewThatFits(in: .horizontal) {
            singleRowBar
            twoRowBar
            compactBar
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 12)
    }

    private var singleRowBar: some View {
        HStack(spacing: 8) {
            toolIdentity
            colorControl
            contextControlsRow
            if model.selectedAnnotationID != nil {
                layerMenu
            }
            Divider().frame(height: 16)
            templateMenu(closePopovers: true)
            infoButton
            doneButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 3, y: 1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var twoRowBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                toolIdentity
                colorControl
                contextControlsRow
            }
            HStack(spacing: 8) {
                selectionHint
                if model.selectedAnnotationID != nil {
                    layerMenu
                }
                Divider().frame(height: 14)
                templateMenu(closePopovers: true)
                infoButton
                doneButton
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 3, y: 1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactBar: some View {
        HStack(spacing: 8) {
            toolIdentity
            colorControl
            if model.selectedAnnotationID != nil {
                layerMenu
            }
            Button {
                activePopover = activePopover == .style ? nil : .style
            } label: {
                Label(L10n.t("样式"), systemImage: "slider.horizontal.3")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.isEnglish
                  ? "Fill / width / size / opacity / mosaic / style presets"
                  : L10n.t("填充 / 粗细 / 字号 / 浓度 / 马赛克 / 样式模板"))
            .popover(isPresented: stylePopoverBinding, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    contextControlsStack
                    Divider()
                    templateMenu()
                }
                .padding(14)
                .frame(width: 300, alignment: .leading)
            }
            infoButton
            doneButton
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 3, y: 1)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// 当前工具名 + 快捷键（常驻提示，降低新用户学习成本）
    private var toolIdentity: some View {
        HStack(spacing: 5) {
            if model.annotationTool == .badge {
                Text("1").font(.system(size: 12, weight: .bold))
            } else {
                Image(systemName: model.annotationTool.symbolName)
                    .font(.system(size: 12))
            }
            Text(model.annotationTool.displayName)
                .font(.caption.weight(.medium))
            if let shortcut = model.annotationTool.toolShortcut {
                Text(shortcut)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .help(model.annotationTool.toolShortcut.map {
                  L10n.t("当前工具：%@（快捷键 %@）", model.annotationTool.displayName, $0)
              } ?? model.annotationTool.displayName)
    }

    @ViewBuilder
    private var selectionHint: some View {
        if model.selectedAnnotationID != nil {
            Label(L10n.t("已选中 · Delete 删除"), systemImage: "cursorarrow.rays")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            Text(L10n.t("悬停工具看名称/快捷键"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 颜色

    private var currentColor: Color {
        let color = effectiveStyle.color
        return Color(red: color.r, green: color.g, blue: color.b)
    }

    private var colorControl: some View {
        Button {
            activePopover = activePopover == .color ? nil : .color
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(currentColor)
                    .frame(width: 16, height: 16)
                    .overlay(Circle().stroke(Color.primary.opacity(0.15), lineWidth: 0.5))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.t("标注颜色（含自定义取色器）"))
        .popover(isPresented: colorPopoverBinding, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(L10n.t("颜色"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 4),
                          spacing: 8) {
                    ForEach(AnnotationColor.palette, id: \.hex) { color in
                        swatch(color, size: 24)
                    }
                }
                Divider()
                HStack(spacing: 8) {
                    Text(L10n.t("自定义")).font(.caption)
                    NSColorWellRepresentable(color: customColor)
                        .frame(width: 36, height: 24)
                }
            }
            .padding(12)
            .frame(width: 168)
        }
    }

    private func swatch(_ color: AnnotationColor, size: CGFloat = 17) -> some View {
        let selected = effectiveStyle.color == color
        return Circle()
            .fill(Color(red: color.r, green: color.g, blue: color.b))
            .frame(width: size, height: size)
            .overlay(Circle().stroke(selected ? Color.accentColor : Color.primary.opacity(0.15),
                                     lineWidth: selected ? 2 : 0.5))
            .contentShape(Circle())
            .onTapGesture {
                applyStyle { $0.color = color }
                activePopover = nil
            }
    }

    // MARK: - 上下文控件

    @ViewBuilder
    private var contextControlsRow: some View {
        if effectiveKind == .rect || effectiveKind == .ellipse {
            fillControl
        }
        if usesLineWidth {
            lineWidthControl
        }
        if effectiveKind == .text || effectiveKind == .badge || effectiveKind == .callout {
            fontSizeControl
        }
        if usesTextWrap {
            textWrapControl
        }
        if effectiveKind == .text || effectiveKind == .callout {
            textBackgroundToggle
        }
        if effectiveKind == .arrow {
            arrowHeadControl
        }
        if effectiveKind == .badge {
            badgeStartControl
        }
        if usesDash {
            dashToggle
        }
        if usesAlpha {
            alphaControl
        }
        if effectiveKind == .mosaic {
            mosaicControl
        }
    }

    private var textBackgroundToggle: some View {
        Toggle(isOn: Binding(get: { effectiveStyle.textBackground },
                             set: { on in applyStyle { $0.textBackground = on } })) {
            Text(L10n.t("文字底色")).font(.caption)
        }
        .toggleStyle(.button)
        .controlSize(.small)
        .help(L10n.t("为文字/气泡添加高对比背景"))
    }

    private var arrowHeadControl: some View {
        Picker("", selection: Binding(
            get: { effectiveStyle.arrowHead },
            set: { value in applyStyle { $0.arrowHead = value } }
        )) {
            ForEach(ArrowHeadStyle.allCases, id: \.self) { s in
                Text(L10n.t(s.displayName)).tag(s)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 118)
        .help(L10n.t("箭头样式"))
    }

    private var badgeStartControl: some View {
        Stepper(value: Binding(
            get: { model.annotationSession.badgeStart },
            set: { model.annotationSession.badgeStart = $0 }
        ), in: 0...999) {
            Text(L10n.t("起始 %d", model.annotationSession.badgeStart))
                .font(.caption)
                .monospacedDigit()
        }
        .controlSize(.small)
    }

    private var dashToggle: some View {
        Toggle(isOn: Binding(get: { effectiveStyle.lineDash },
                             set: { on in applyStyle { $0.lineDash = on } })) {
            Text(L10n.t("虚线")).font(.caption)
        }
        .toggleStyle(.button)
        .controlSize(.small)
    }

    /// 紧凑面板的上下文控件：与属性条同一组控件（此前是逐行重复的一份）
    private var contextControlsStack: some View { contextControlsRow }

    private var textWrapControl: some View {
        HStack(spacing: 5) {
            Toggle(isOn: textWrapBinding) {
                Text(L10n.t("换行")).font(.caption)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help(L10n.isEnglish
                  ? "Wrap text at the width below (WYSIWYG)"
                  : L10n.t("自动换行：按宽度折行，输入框所见即所得"))

            if effectiveTextMaxWidth > 0 {
                Text(L10n.t("宽度")).font(.caption).foregroundStyle(.secondary)
                Slider(value: liveSlider(get: { Double($0.textMaxWidth) },
                                         set: { $0.textMaxWidth = CGFloat($1) }),
                       in: 200...2000, step: 20, onEditingChanged: handleDragEditingChanged)
                    .frame(width: 80)
                Text("\(Int(effectiveTextMaxWidth))")
                    .font(.caption)
                    .monospacedDigit()
                    .frame(width: 34)
            }
        }
    }

    private var fillControl: some View {
        Picker("", selection: fillBinding) {
            ForEach(ShapeFill.allCases, id: \.self) { fill in
                Text(L10n.t(fill.rawValue)).tag(fill)
            }
        }
        .pickerStyle(.segmented)
        .frame(width: 124)
        .help(L10n.t("填充方式：描边 / 填充 / 描边+填充"))
    }

    private var lineWidthControl: some View {
        HStack(spacing: 5) {
            Text(L10n.t("粗细")).font(.caption).foregroundStyle(.secondary)
            Slider(value: liveSlider(get: { Double($0.lineWidth) },
                                     set: { $0.lineWidth = CGFloat($1) }),
                   in: 1...40, step: 1, onEditingChanged: handleDragEditingChanged)
                .frame(width: 82)
            Text("\(Int(effectiveStyle.lineWidth))")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 22)
        }
    }

    private var fontSizeControl: some View {
        HStack(spacing: 5) {
            Text(L10n.t("字号")).font(.caption).foregroundStyle(.secondary)
            Slider(value: liveSlider(get: { Double($0.fontSize) },
                                     set: { $0.fontSize = CGFloat($1) }),
                   in: 12...200, step: 2, onEditingChanged: handleDragEditingChanged)
                .frame(width: 82)
            Text("\(Int(effectiveStyle.fontSize))")
                .font(.caption)
                .monospacedDigit()
                .frame(width: 28)
        }
    }

    private var alphaControl: some View {
        HStack(spacing: 5) {
            Text(L10n.t("浓度")).font(.caption).foregroundStyle(.secondary)
            Slider(value: liveSlider(get: { Double($0.alpha) },
                                     set: { $0.alpha = CGFloat($1) }),
                   in: 0.1...0.9, step: 0.05, onEditingChanged: handleDragEditingChanged)
                .frame(width: 76)
        }
    }

    private var mosaicControl: some View {
        HStack(spacing: 6) {
            Picker("", selection: mosaicModeBinding) {
                Text(L10n.t("块状")).tag(false)
                Text(L10n.t("模糊")).tag(true)
            }
            .pickerStyle(.segmented)
            .frame(width: 92)
            Text(L10n.t("粒度")).font(.caption).foregroundStyle(.secondary)
            Slider(value: liveSlider(get: { Double($0.mosaicCell) },
                                     set: { $0.mosaicCell = Int($1) }),
                   in: 4...60, step: 2, onEditingChanged: handleDragEditingChanged)
                .frame(width: 70)
        }
    }

    // MARK: - 信息 / 完成 / 样式模板

    private var infoButton: some View {
        Button {
            activePopover = activePopover == .help ? nil : .help
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 14))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(L10n.t("标注快捷键"))
        .popover(isPresented: helpPopoverBinding, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("标注快捷键")).font(.headline)
                Text(L10n.t("⏎ 完成：复制含标注图像并退出"))
                Text(L10n.t("1-9 / 0 / E 切换工具"))
                Text(L10n.t("双击文字/序号 就地编辑"))
                Text(L10n.t("Shift+拖拽 正方形 / 正圆 / 45°"))
                Text(L10n.t("⌘Z / ⇧⌘Z 撤销 / 重做标注"))
                Text(L10n.t("Delete 删除选中 · Esc 退出"))
            }
            .font(.caption)
            .padding(14)
            .frame(width: 260, alignment: .leading)
        }
    }

    private var layerMenu: some View {
        Menu {
            Button(L10n.t("置于顶层（]）")) { model.bringSelectedToFront() }
            Button(L10n.t("上移一层（⌥]）")) { model.moveSelectedForward() }
            Button(L10n.t("下移一层（⌥[）")) { model.moveSelectedBackward() }
            Button(L10n.t("置于底层（[）")) { model.sendSelectedToBack() }
        } label: {
            Label(L10n.t("层级"), systemImage: "square.3.layers.3d")
                .font(.caption)
        }
        .fixedSize()
        .help(L10n.t("调整选中元素的叠放顺序：] 置顶 / [ 置底 / ⌥] ⌥[ 逐层"))
    }

    private var doneButton: some View {
        Button {
            model.finishAnnotationFlow()
        } label: {
            Label(L10n.t("完成"), systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .help(L10n.isEnglish
              ? "Done: copy annotated image and exit (⏎)"
              : L10n.t("完成：复制含标注图像并退出（⏎）"))
    }

    private var builtinPresets: [(String, AnnotationStyle)] {
        [
            (L10n.t("公众号红箭头"), AnnotationStyle(color: .red, lineWidth: 10)),
            (L10n.t("数据高亮"), AnnotationStyle(color: .yellow, alpha: 0.4)),
            (L10n.t("隐私马赛克"), AnnotationStyle(mosaicCell: 28)),
        ]
    }

    private func templateMenu(closePopovers: Bool = false) -> some View {
        Menu {
            Section(L10n.t("内置样式")) {
                ForEach(builtinPresets, id: \.0) { name, style in
                    templateButton(name: name, style: style)
                }
            }
            if !model.snapshot.annotationPresets.isEmpty {
                Section(L10n.t("我的样式")) {
                    ForEach(model.snapshot.annotationPresets.sorted(by: { $0.key < $1.key }),
                            id: \.key) { name, style in
                        templateButton(name: name, style: style)
                    }
                }
            }
            Section(L10n.t("管理")) {
                Button(L10n.t("保存当前样式为模板…")) { saveTemplate() }
                if !model.snapshot.annotationPresets.isEmpty {
                    Menu(L10n.t("删除模板…")) {
                        ForEach(model.snapshot.annotationPresets.sorted(by: { $0.key < $1.key }),
                                id: \.key) { name, _ in
                            Button(L10n.t("删除「%@」", name)) {
                                model.snapshot.annotationPresets.removeValue(forKey: name)
                                model.showToast(L10n.t("已删除样式「%@」", name))
                            }
                        }
                    }
                }
            }
        } label: {
            Label(L10n.t("样式模板"), systemImage: "paintpalette")
                .font(.caption)
        }
        .fixedSize()
        .help(L10n.t("样式模板：保存或套用颜色、粗细、浓度、填充等设置；选中元素时直接套用到该元素"))
        .onHover { inside in
            // 独立属性条上打开样式菜单时，先收起颜色/帮助 Popover
            if inside && closePopovers { activePopover = nil }
        }
    }

    @ViewBuilder
    private func templateButton(name: String, style: AnnotationStyle) -> some View {
        Button {
            applyTemplate(style, name: name)
        } label: {
            if style == effectiveStyle {
                Label(L10n.t(name), systemImage: "checkmark")
            } else {
                Text(L10n.t(name))
            }
        }
    }

    // MARK: - 样式逻辑（保持原有语义）

    /// 属性面板跟随「选中元素的类型 ?? 当前工具」
    private var effectiveKind: AnnotationKind {
        if let id = model.selectedAnnotationID,
           let element = model.annotations.first(where: { $0.id == id }) {
            return element.kind
        }
        return model.annotationTool
    }

    /// 属性面板读值：优先选中元素自己的样式，否则当前工具默认样式。
    /// 避免“选中旧元素改了字号，却又被工具默认样式覆盖/读数不一致”。
    private var effectiveStyle: AnnotationStyle {
        if let id = model.selectedAnnotationID,
           let element = model.annotations.first(where: { $0.id == id }) {
            return element.style
        }
        return model.annotationStyle
    }

    private var usesLineWidth: Bool {
        switch effectiveKind {
        case .arrow, .rect, .ellipse, .line, .pen, .marker, .callout: return true
        default: return false
        }
    }

    /// 支持虚线的工具（描边类）
    private var usesDash: Bool {
        switch effectiveKind {
        case .arrow, .rect, .ellipse, .line, .pen, .marker, .callout: return true
        default: return false
        }
    }

    /// 需要浓度滑杆的（高亮/记号笔/填充形状）
    private var usesAlpha: Bool {
        if effectiveKind == .highlight || effectiveKind == .marker { return true }
        if effectiveKind == .rect || effectiveKind == .ellipse {
            return effectiveStyle.fill.hasFill
        }
        return false
    }

    /// 文字/气泡支持自动换行（序号 badge 保持单行）
    private var usesTextWrap: Bool { effectiveKind == .text || effectiveKind == .callout }

    private var effectiveTextMaxWidth: CGFloat { effectiveStyle.textMaxWidth }

    private var textWrapBinding: Binding<Bool> {
        Binding(get: { effectiveTextMaxWidth > 0 },
                set: { on in applyStyle { $0.textMaxWidth = on ? 600 : 0 } })
    }

    private var fillBinding: Binding<ShapeFill> {
        Binding(get: { effectiveStyle.fill },
                set: { value in applyStyle { $0.fill = value } })
    }

    /// 自定义颜色（NSColorWell；写入后成为当前标注色）
    private var customColor: Binding<Color> {
        Binding(
            get: { currentColor },
            set: { color in
                let nsColor = NSColor(color)
                let converted = nsColor.usingColorSpace(.sRGB) ?? nsColor
                let annotationColor = AnnotationColor(
                    r: Double(converted.redComponent),
                    g: Double(converted.greenComponent),
                    b: Double(converted.blueComponent),
                    a: Double(converted.alphaComponent)
                )
                applyStyle { $0.color = annotationColor }
            }
        )
    }

    private func applyTemplate(_ style: AnnotationStyle, name: String) {
        model.annotationStyle = style
        if !model.selectedAnnotationIDs.isEmpty {
            model.modifySelectedAnnotations { element in
                element.style = style
                AnnotationGeometry.restyleBounds(&element)
            }
        }
        model.annotationCanvasView?.updateEditingTextStyle(style)
        model.annotationCanvasView?.needsDisplay = true
        model.showToast(L10n.t("已套用样式「%@」", name))
    }

    private func saveTemplate() {
        let alert = NSAlert()
        alert.messageText = L10n.t("保存标注样式模板")
        alert.informativeText = L10n.t("为当前样式命名")
        let input = NSTextField(frame: CGRect(x: 0, y: 0, width: 220, height: 24))
        alert.accessoryView = input
        alert.addButton(withTitle: L10n.t("保存"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        model.snapshot.annotationPresets[name] = model.annotationStyle
        model.showToast(L10n.t("已保存样式「%@」", name))
    }

    /// 离散样式修改（色板/填充/换行/马赛克模式）：
    /// 选中元素时以「元素自己的样式」为基准只改目标字段，避免把字号/颜色等其它属性
    /// 重置成工具默认值；同时把同一字段写回工具默认样式，供下一次新建使用。
    /// 正在编辑的文字/气泡输入框实时同步样式（字号/颜色/换行宽度）
    private func syncEditingTextStyle() {
        if let id = model.selectedAnnotationID,
           let element = model.annotations.first(where: { $0.id == id }) {
            model.annotationCanvasView?.updateEditingTextStyle(element.style)
        } else {
            model.annotationCanvasView?.updateEditingTextStyle(model.annotationStyle)
        }
    }

    private func applyStyle(_ change: @escaping (inout AnnotationStyle) -> Void) {
        if !model.selectedAnnotationIDs.isEmpty {
            var toolStyle = model.annotationStyle
            change(&toolStyle)
            model.annotationStyle = toolStyle

            model.modifySelectedAnnotations { e in
                change(&e.style)
                AnnotationGeometry.restyleBounds(&e)
            }
            syncEditingTextStyle()
            model.annotationCanvasView?.needsDisplay = true
        } else {
            var style = model.annotationStyle
            change(&style)
            model.annotationStyle = style
            syncEditingTextStyle()
        }
    }


    /// 滑杆拖动事务：开始记录基准 → 拖动中预览（不入栈）→ 松手一次性入栈
    private func handleDragEditingChanged(_ editing: Bool) {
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

    /// 滑杆实时绑定：读值优先取选中元素（与选中态同步）；
    /// 写入更新默认样式 + 预览选中元素（直接改数组不发布，手动置脏画布）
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
                if !model.selectedAnnotationIDs.isEmpty {
                    // 选中元素：以每个元素自己的样式为基准只改当前字段，保留其它属性
                    model.previewSelectedAnnotations { e in
                        set(&e.style, value)
                        AnnotationGeometry.restyleBounds(&e)
                    }
                    // 工具默认样式同步同一字段（不覆盖它的其它属性），供新标注使用
                    var toolStyle = model.annotationStyle
                    set(&toolStyle, value)
                    model.annotationStyle = toolStyle
                    syncEditingTextStyle()
                    model.annotationCanvasView?.needsDisplay = true
                } else {
                    var style = model.annotationStyle
                    set(&style, value)
                    model.annotationStyle = style
                    model.annotationCanvasView?.updateEditingTextStyle(style)
                }
            }
        )
    }

    private var mosaicModeBinding: Binding<Bool> {
        Binding(get: { effectiveStyle.mosaicBlur },
                set: { value in applyStyle { $0.mosaicBlur = value } })
    }
}

// MARK: - 自定义悬停提示（比系统 .help 更快，避免双提示）

private struct HoverTip: ViewModifier {
    let title: String
    let shortcut: String?
    /// 提示框相对按钮左上角的水平偏移（两列工具条统一放到整栏右侧）
    let offsetX: CGFloat

    @State private var visible = false
    @State private var pending: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                pending?.cancel()
                if inside {
                    let work = DispatchWorkItem { visible = true }
                    pending = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
                } else {
                    visible = false
                    pending = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if visible {
                    HStack(spacing: 5) {
                        Text(title)
                        if let shortcut {
                            Text(shortcut).foregroundStyle(.secondary)
                        }
                    }
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(radius: 2, y: 1)
                    .fixedSize()
                    .offset(x: offsetX, y: 0)
                    .allowsHitTesting(false)
                    .zIndex(100)
                }
            }
    }
}

// MARK: - NSColorWell 包装（自定义标注色）

private struct NSColorWellRepresentable: NSViewRepresentable {
    @Binding var color: Color

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell()
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        well.color = NSColor(color)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject {
        let parent: NSColorWellRepresentable
        init(parent: NSColorWellRepresentable) { self.parent = parent }

        @objc func changed(_ sender: NSColorWell) {
            parent.color = Color(nsColor: sender.color)
        }
    }
}
