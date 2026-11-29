import SwiftUI
import PicCore

/// 图像调整面板（预设 + 实时小图预览 + 应用烘焙）
struct AdjustSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var values = AdjustmentValues()
    @State private var previewImage: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("图像调整"))
                .font(.headline)

            // 预览
            HStack(spacing: 14) {
                previewCanvas
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(AdjustmentValues.presets) { preset in
                        Button {
                            values = preset.values
                        } label: {
                            Text(preset.name)
                                .frame(minWidth: 58)
                        }
                        .buttonStyle(.bordered)
                        .disabled(preset.values == values)
                    }
                }
            }

            slider(L10n.t("亮度"), value: $values.brightness, range: -0.5...0.5)
            slider(L10n.t("对比度"), value: $values.contrast, range: 0.5...1.5)
            slider(L10n.t("饱和度"), value: $values.saturation, range: 0...2)
            slider(L10n.t("色温"), value: $values.temperature, range: 3000...9000)
            slider(L10n.t("锐化"), value: $values.sharpen, range: 0...1)

            HStack {
                Button(L10n.t("重置")) { values = AdjustmentValues() }
                Spacer()
                Button(L10n.t("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("应用")) { apply() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(values.isIdentity)
            }
        }
        .padding(20)
        .frame(width: 480, height: 520)
        .onAppear { renderPreview() }
        .onChange(of: values) { _, _ in renderPreview() }
    }

    private var previewCanvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
            if let cg = previewImage {
                Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(width: 300, height: 220)
    }

    private func slider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(label).frame(width: 52, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.2f", value.wrappedValue))
                .monospacedDigit()
                .frame(width: 50, alignment: .trailing)
                .foregroundStyle(.secondary)
        }
    }

    private var previewBase: CGImage? {
        guard let img = model.composedImage else { return nil }
        // 大图先降到预览尺寸保证滑杆流畅
        let maxSide: CGFloat = 720
        let long = max(img.width, img.height)
        return long > Int(maxSide) ? ImageOps.resize(img, maxDimension: maxSide) : img
    }

    private func renderPreview() {
        guard let base = previewBase else { return }
        previewImage = Adjustments.render(base, values: values)
    }

    private func apply() {
        model.applyAdjustments(values)
        dismiss()
    }
}

/// 文字水印面板
struct WatermarkSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var spec = WatermarkSpec()
    @State private var previewImage: CGImage?
    @State private var selectedColor: AnnotationColor = .white
    @State private var logoPicked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("水印"))
                .font(.headline)

            HStack(spacing: 14) {
                previewCanvas
                VStack(alignment: .leading, spacing: 10) {
                    Picker(L10n.t("类型"), selection: textMode) {
                        Text(L10n.t("文字")).tag(true)
                        Text(L10n.t("图片 Logo")).tag(false)
                    }
                    .pickerStyle(.segmented)

                    if textMode.wrappedValue {
                        TextField(L10n.t("水印文字"), text: $spec.text)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: 5) {
                            ForEach(AnnotationColor.palette, id: \.hex) { c in
                                Circle()
                                    .fill(Color(red: c.r, green: c.g, blue: c.b))
                                    .frame(width: 19, height: 19)
                                    .overlay(Circle().stroke(selectedColor == c ? Color.accentColor : .clear, lineWidth: 2))
                                    .onTapGesture {
                                        selectedColor = c
                                        spec.color = c
                                    }
                            }
                        }
                        Toggle(L10n.t("平铺（倾斜重复）"), isOn: $spec.tiling)
                    } else {
                        HStack {
                            Button(logoPicked ? L10n.t("更换图片…") : L10n.t("选择 Logo 图片…")) { pickLogo() }
                            if logoPicked {
                                Button(L10n.t("移除")) {
                                    spec.logoData = nil
                                    logoPicked = false
                                }
                            }
                        }
                        sliderRow(L10n.t("大小"), value: $spec.logoScaleRatio, range: 0.03...0.5, format: "%.2f")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.t("位置")).font(.caption).foregroundStyle(.secondary)
                        positionGrid
                    }
                }
            }

            if textMode.wrappedValue {
                sliderRow(L10n.t("字号"), value: $spec.fontSizeRatio, range: 0.015...0.1, format: "%.3f")
            }
            sliderRow(L10n.t("浓度"), value: $spec.alpha, range: 0.2...1, format: "%.2f")
            if !spec.tiling {
                sliderRow(L10n.t("水平偏移"), value: $spec.offsetX, range: -400...400, format: "%.0f")
                sliderRow(L10n.t("垂直偏移"), value: $spec.offsetY, range: -400...400, format: "%.0f")
            }

            HStack {
                Spacer()
                Button(L10n.t("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("应用")) { apply() }
                    .keyboardShortcut(.defaultAction)
                    // Logo 模式（text 为空）也可应用
                    .disabled(!spec.usesLogo && spec.text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 500, height: 560)
        .onAppear(perform: renderPreview)
        .onChange(of: spec) { _, _ in renderPreview() }
    }

    private var previewCanvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(nsColor: .controlBackgroundColor))
            if let cg = previewImage {
                Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(width: 300, height: 220)
    }

    private var positionGrid: some View {
        let rows: [[WatermarkSpec.Position]] = [
            [.topLeft, .top, .topRight],
            [.left, .center, .right],
            [.bottomLeft, .bottom, .bottomRight],
        ]
        return VStack(spacing: 3) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(row, id: \.self) { p in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(spec.position == p ? Color.accentColor : Color(nsColor: .quaternaryLabelColor))
                            .frame(width: 30, height: 22)
                            .onTapGesture { spec.position = p }
                    }
                }
            }
        }
    }

    private func sliderRow(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        HStack {
            Text(label).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: format, value.wrappedValue))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(.secondary)
        }
    }

    /// 文字/图片模式切换（图片模式清空文字，文字模式清空 logo）
    private var textMode: Binding<Bool> {
        Binding(get: { !spec.usesLogo && (spec.logoData == nil || !spec.text.isEmpty || !logoPicked) },
                set: { toText in
                    if toText {
                        if spec.text.isEmpty { spec.text = "© PicBench" }
                    } else {
                        spec.text = ""
                        if spec.logoData == nil { pickLogo() }
                    }
                })
    }

    private func pickLogo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.png, .jpeg, .image]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            spec.logoData = data
            logoPicked = true
        }
    }

    private func renderPreview() {
        guard let img = model.composedImage else { return }
        let maxSide: CGFloat = 720
        let long = max(img.width, img.height)
        let base = long > Int(maxSide) ? ImageOps.resize(img, maxDimension: maxSide) : img
        previewImage = WatermarkRenderer.flattened(base: base, spec: spec)
    }

    private func apply() {
        var s = spec
        if s.usesLogo { s.tiling = false }
        model.applyWatermark(s)
        dismiss()
    }
}
