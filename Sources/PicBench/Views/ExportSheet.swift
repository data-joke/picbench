import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PicCore

/// 导出面板：格式 / 质量 / 长边限制 / PDF 页面
struct ExportSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var format: ExportFormat = .image(.png)
    @State private var quality: Double = 0.9
    @State private var limitEnabled = false
    @State private var limitText = "2048"
    @State private var includeAnnotations = true
    @State private var presetSelection: String = "custom"
    @State private var pdfPage: PDFPageMode = .imageSize
    /// 预设最近一次生效时间（短窗口内参数变化视为预设自身引起，不切回「自定义」）
    @State private var presetAppliedAt = Date.distantPast
    /// 上次导出设置只恢复一次，避免覆盖用户本次改动
    @State private var didRestoreLastExport = false
    @State private var watermarkEnabled = false
    @State private var watermarkText = ""
    @State private var watermarkPosition: WatermarkSpec.Position = .bottomRight
    @State private var nameTemplate = "{name}"
    @State private var copyOriginal = false

    /// 可选导出格式：图片格式 + 动图 GIF + PDF
    private var availableFormats: [ExportFormat] {
        ExportFormat.choices(animated: model.document?.isAnimated == true)
    }

    private var isLossy: Bool { format.isLossy }

    private var formatAvailable: Bool {
        ImageExporter.canExport(format)
    }

    /// 比例裁剪 + 长边限制后的像素尺寸（PDF「按图片尺寸」页面同此）
    private var preparedPixelSize: CGSize {
        let size = model.composedSize
        guard size.width > 0 else { return .zero }
        var w = size.width, h = size.height
        if let ratio = appliedAspect {
            let current = w / h
            if abs(current - ratio) >= 0.001 {
                if current > ratio { w = h * ratio } else { h = w / ratio }
            }
        }
        if limitEnabled, let maxDim = Double(limitText), maxDim > 0 {
            let long = max(w, h)
            if long > maxDim {
                let scale = CGFloat(maxDim) / long
                w *= scale; h *= scale
            }
        }
        return CGSize(width: w, height: h)
    }

    private var outputSizeText: String {
        if format.isPDF && pdfPage == .a4 {
            let size = preparedPixelSize
            return size.width > size.height
                ? L10n.t("A4 横向 842 × 595 pt")
                : L10n.t("A4 纵向 595 × 842 pt")
        }
        let size = preparedPixelSize
        guard size.width > 0 else { return "" }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    /// 「按图片尺寸」PDF 超过 14400pt 时提前给出提示
    private var pdfPageTooLarge: Bool {
        guard format.isPDF, pdfPage == .imageSize else { return false }
        let size = preparedPixelSize
        return max(size.width, size.height) > PDFExporter.maxPageSide
    }

    /// 手动改参数 → 预设切回「自定义」（此前预设标签残留，比例仍被静默裁剪）
    private func manualChangeResetPreset() {
        guard Date().timeIntervalSince(presetAppliedAt) > 0.5 else { return }
        presetSelection = "custom"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("导出"))
                .font(.headline)

            Picker(L10n.t("预设"), selection: $presetSelection) {
                Text(L10n.t("自定义")).tag("custom")
                ForEach(ExportPreset.builtin) { preset in
                    Text(L10n.t(preset.name)).tag(preset.id)
                }
            }
            .onChange(of: presetSelection) { _, newValue in
                applyPreset(newValue)
            }

            Picker(L10n.t("格式"), selection: $format) {
                ForEach(availableFormats, id: \.self) { item in
                    Text(L10n.t(item.displayName)).tag(item)
                }
            }
            .pickerStyle(.radioGroup)
            .onChange(of: format) { _, _ in manualChangeResetPreset() }

            if format.isPDF {
                HStack {
                    Text(L10n.t("页面"))
                    Picker("", selection: $pdfPage) {
                        ForEach(PDFPageMode.allCases, id: \.self) { mode in
                            Text(L10n.t(mode.rawValue)).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 260)
                }
                Text(L10n.t(pdfPage == .imageSize
                            ? L10n.t("单页 · 1 像素 = 1 磅 · 无页边距（适合 1:1 归档）")
                            : L10n.t("单页 · A4 自动横竖 · 图片等比居中留白（适合打印）")))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isLossy {
                HStack {
                    Text(L10n.t("质量"))
                    Slider(value: $quality, in: 0.1...1, step: 0.05) { editing in
                        if !editing { manualChangeResetPreset() }
                    }
                    Text("\(Int(quality * 100))%")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
            }

            Toggle(L10n.t("限制长边（等比缩小）"), isOn: $limitEnabled)
                .onChange(of: limitEnabled) { _, _ in manualChangeResetPreset() }
            if limitEnabled {
                HStack {
                    Text(L10n.t("长边"))
                    TextField(L10n.t("像素"), text: $limitText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)
                        .onChange(of: limitText) { _, _ in manualChangeResetPreset() }
                }
            }

            HStack {
                Text(L10n.t(format.isPDF ? L10n.t("页面尺寸") : L10n.t("输出尺寸")))
                Spacer()
                Text(outputSizeText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            if let ratio = appliedAspect {
                // 比例裁剪提示（居中裁剪可能切掉主体，明示给用户）
                Text(L10n.t("将按 %.2f:1 居中裁剪后导出", Double(ratio)))
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if pdfPageTooLarge {
                Label(L10n.isEnglish
                      ? "PDF page exceeds 14400pt; enable Limit long edge or resize first"
                      : L10n.t("PDF 页面超过 14400pt，请开启「限制长边」或先调整大小"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if !model.annotations.isEmpty {
                Toggle(L10n.t("包含标注（合成到导出图）"), isOn: $includeAnnotations)
            }

            Toggle(L10n.t("导出水印"), isOn: $watermarkEnabled)
            if watermarkEnabled {
                HStack {
                    TextField(L10n.t("水印文字"), text: $watermarkText)
                        .textFieldStyle(.roundedBorder)
                    Picker("", selection: $watermarkPosition) {
                        ForEach(WatermarkSpec.Position.allCases, id: \.self) { p in
                            Text(L10n.t(p.displayName)).tag(p)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 96)
                }
            }

            Toggle(L10n.t("原始文件（无编辑且格式一致时直接复制）"), isOn: $copyOriginal)
                .disabled(model.hasPixelEdits || !model.annotations.isEmpty
                          || model.document?.url == nil || optionsFormatMismatch
                          || limitEnabled || appliedAspect != nil || format.isPDF || watermarkEnabled)
                .help(L10n.t("仅在无像素编辑、无标注且导出格式与源格式一致时可用"))

            HStack {
                Text(L10n.t("文件名模板"))
                TextField("{name}", text: $nameTemplate)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)
                Text("{name} · {date} · {time}")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.document?.isDownsampled == true {
                Label(L10n.t("超大图：当前为预览分辨率（长边 ≤ 8192px），导出将使用预览尺寸"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if model.document?.isAnimated == true {
                Text(L10n.t(format.isPDF
                            ? L10n.t("PDF：动图仅导出首帧")
                            : L10n.t("动图导出：未编辑时直接复制原文件保留动画；已编辑则仅导出首帧")))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !formatAvailable {
                Text(L10n.t("该格式在此系统不可用"))
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button(L10n.t("复制到剪贴板")) { copyToClipboard() }
                    .disabled(model.composedImage == nil)
                Image(systemName: "hand.draw")
                    .help(L10n.t("拖出为图片文件"))
                    .onDrag {
                        if let url = makeDragFile() {
                            return NSItemProvider(contentsOf: url) ?? NSItemProvider()
                        }
                        return NSItemProvider()
                    }
                Spacer()
                Button(L10n.t("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("导出…")) { startExport() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!formatAvailable || pdfPageTooLarge)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 460, height: 580)
        .onAppear(perform: restoreLastExportSettings)
    }

    private var optionsFormatMismatch: Bool {
        guard let target = format.imageFormat, let doc = model.document else { return true }
        return target != doc.format
    }

    private var appliedAspect: CGFloat? {
        guard presetSelection != "custom",
              let preset = ExportPreset.builtin.first(where: { $0.id == presetSelection }) else { return nil }
        return preset.aspectRatio
    }

    private func applyPreset(_ id: String) {
        guard let preset = ExportPreset.builtin.first(where: { $0.id == id }) else { return }
        presetAppliedAt = Date()
        format = .image(preset.format)
        quality = preset.quality
        if let dim = preset.maxDimension {
            limitEnabled = true
            limitText = String(Int(dim))
        } else {
            limitEnabled = false
        }
    }

    /// 恢复上次导出设置（格式/质量/长边/水印/模板）
    private func restoreLastExportSettings() {
        guard !didRestoreLastExport else { return }
        didRestoreLastExport = true
        if let saved = model.snapshot.lastExportFormat,
           availableFormats.contains(saved),
           ImageExporter.canExport(saved) {
            format = saved
        }
        quality = model.snapshot.lastExportQuality
        limitEnabled = model.snapshot.lastExportLimitEnabled
        limitText = String(model.snapshot.lastExportLimitValue)
        watermarkEnabled = model.snapshot.lastExportWatermarkEnabled
        watermarkText = model.snapshot.lastExportWatermarkText
        watermarkPosition = model.snapshot.lastExportWatermarkPosition
        nameTemplate = model.snapshot.exportNameTemplate
    }

    private func watermarkSpec() -> WatermarkSpec? {
        let text = watermarkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard watermarkEnabled, !text.isEmpty else { return nil }
        var spec = WatermarkSpec()
        spec.text = text
        spec.position = watermarkPosition
        spec.alpha = 0.65
        spec.color = .white
        return spec
    }

    private func exportOptions() -> ExportOptions {
        var maxDim: CGFloat? = nil
        if limitEnabled, let value = Double(limitText), value > 0 {
            maxDim = CGFloat(value)
        }
        return ExportOptions(format: format, quality: quality,
                             maxDimension: maxDim, aspectRatio: appliedAspect,
                             pdfPage: pdfPage,
                             watermark: watermarkSpec(),
                             copyOriginal: copyOriginal)
    }

    private func defaultFileName() -> String {
        let base = (model.document?.url?.lastPathComponent as NSString?)?
            .deletingPathExtension ?? L10n.t("未命名")
        let trimmedBase = base.isEmpty ? L10n.t("未命名") : base
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HHmmss"
        let now = Date()
        var name = (nameTemplate.isEmpty ? "{name}" : nameTemplate)
            .replacingOccurrences(of: "{name}", with: trimmedBase)
            .replacingOccurrences(of: "{date}", with: formatter.string(from: now))
            .replacingOccurrences(of: "{time}", with: timeFormatter.string(from: now))
            .replacingOccurrences(of: "/", with: "-")
        if name == trimmedBase { name += L10n.t("-副本") }   // ⌘S 存储副本默认不覆盖原图
        return "\(name).\(format.typicalExtension)"
    }

    private func startExport() {
        guard model.composedImage != nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultFileName()
        panel.allowedContentTypes = [contentType(for: format)]
        panel.allowsOtherFileTypes = false
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        if let dir = model.snapshot.lastExportDirectory,
           FileManager.default.fileExists(atPath: dir) {
            panel.directoryURL = URL(fileURLWithPath: dir, isDirectory: true)
        }

        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        var url = normalizedURL(chosen, for: format)
        // 兜底：用户手动选回源文件时自动改名为「-副本」，绝不覆盖原图
        if let source = model.document?.url?.standardizedFileURL,
           url.standardizedFileURL == source {
            let base = url.deletingPathExtension().lastPathComponent
            url = url.deletingLastPathComponent()
                .appendingPathComponent(base + L10n.t("-副本"))
                .appendingPathExtension(format.typicalExtension)
            model.showToast(L10n.t("目标为源文件，已改为 %@", url.lastPathComponent))
        }

        model.snapshot.lastExportDirectory = url.deletingLastPathComponent().path
        model.snapshot.lastExportFormat = format
        model.snapshot.lastExportQuality = quality
        model.snapshot.lastExportLimitEnabled = limitEnabled
        model.snapshot.lastExportLimitValue = Int(limitText) ?? 2048
        model.snapshot.lastExportWatermarkEnabled = watermarkEnabled
        model.snapshot.lastExportWatermarkText = watermarkText
        model.snapshot.lastExportWatermarkPosition = watermarkPosition
        model.snapshot.exportNameTemplate = nameTemplate

        dismiss()
        model.performExport(options: exportOptions(), to: url,
                            includeAnnotations: includeAnnotations && !model.annotations.isEmpty)
    }

    private func copyToClipboard() {
        guard let image = model.exportableImage(includeAnnotations: includeAnnotations) else { return }
        // 与保存路径共用同一几何/水印管线，避免复制出全尺寸未裁剪的图
        let output = ImageExporter.outputImage(image, options: exportOptions())
        ClipboardService.writeImage(output)
        model.showToast(L10n.t("已复制导出图"))
        dismiss()
    }

    /// 拖出：拖拽开始前同步落盘（异步编码来不及）
    private func makeDragFile() -> URL? {
        guard let image = model.exportableImage(includeAnnotations: includeAnnotations) else { return nil }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pw-export-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = (model.document?.url?.lastPathComponent as NSString?)?.deletingPathExtension ?? "export"
        let url = dir.appendingPathComponent(base + ".png")
        do {
            // 拖出统一 PNG，避免 JPEG 内容写成 .png；copyOriginal 仅用于直接保存原文件
            var options = exportOptions()
            options.format = .image(.png)
            options.copyOriginal = false
            try ImageExporter.export(image, to: url, options: options)
            return url
        } catch {
            model.showError(L10n.t("导出失败：%@", error.localizedDescription))
            return nil
        }
    }

    /// 保存面板只允许所选格式，避免内容与扩展名不一致
    private func contentType(for format: ExportFormat) -> UTType {
        switch format {
        case .pdf:
            return .pdf
        case .image(let imageFormat):
            return UTType(imageFormat.uti)
                ?? UTType(filenameExtension: imageFormat.typicalExtension)
                ?? .image
        }
    }

    /// 用户手改扩展名时强制纠正为所选格式
    private func normalizedURL(_ url: URL, for format: ExportFormat) -> URL {
        let accepted: [String]
        switch format {
        case .pdf: accepted = ["pdf"]
        case .image(let imageFormat): accepted = imageFormat.fileExtensions
        }
        if accepted.contains(url.pathExtension.lowercased()) {
            return url
        }
        return url.deletingPathExtension().appendingPathExtension(format.typicalExtension)
    }
}

/// 调整大小面板（等比）
struct ResizeSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var widthText: String = ""
    @State private var heightText: String = ""
    @State private var percent: Double = 100

    private var original: CGSize { model.composedSize }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.t("调整大小"))
                .font(.headline)

            HStack {
                Text(L10n.t("当前尺寸"))
                Spacer()
                Text("\(Int(original.width)) × \(Int(original.height))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Slider(value: $percent, in: 10...400, step: 5, onEditingChanged: { editing in
                if !editing { syncFromPercent() }
            })

            HStack {
                Text(L10n.t("宽"))
                TextField(L10n.t("宽"), text: $widthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                Text("×")
                Text(L10n.t("高"))
                TextField(L10n.t("高"), text: $heightText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .disabled(true)
            }

            Text(L10n.t("输入宽度自动按比例计算高度（等比）"))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button(L10n.t("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L10n.t("应用")) { apply() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 400, height: 330)
        .onAppear {
            widthText = String(Int(original.width))
            heightText = String(Int(original.height))
        }
        .onChange(of: widthText) { _, newValue in
            syncHeight(from: newValue)
        }
    }

    private func syncFromPercent() {
        guard original.width > 0 else { return }
        let w = (original.width * CGFloat(percent) / 100).rounded()
        let h = (original.height * CGFloat(percent) / 100).rounded()
        widthText = String(Int(w))
        heightText = String(Int(h))
    }

    private func syncHeight(from text: String) {
        guard let w = Double(text), w.isFinite, w > 0, w <= 32000, original.width > 0 else { return }
        let h = (w * original.height / original.width).rounded()
        guard h.isFinite, h <= 32000 else { return }   // 超大输入防 Int(inf) 崩溃
        heightText = String(Int(h))
        percent = min(400, max(10, w * 100 / Double(original.width)))
    }

    private func apply() {
        guard let w = Double(widthText), let h = Double(heightText),
              w >= 1, h >= 1, w <= 32000, h <= 32000 else {
            model.errorMessage = L10n.t("尺寸无效（1–32000）")
            return
        }
        // 总像素上限（32000×32000 ≈ 1GB 位图会 OOM 或静默 no-op）
        guard w * h <= 100_000_000 else {
            model.errorMessage = L10n.t("总像素超出上限（1 亿 px）")
            return
        }
        model.applyResize(to: CGSize(width: w, height: h))
        dismiss()
    }
}
