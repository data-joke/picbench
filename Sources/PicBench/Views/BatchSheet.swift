import SwiftUI
import CoreGraphics
import UniformTypeIdentifiers
import PicCore

/// 批量处理面板：勾选当前文件夹图片 → 转换/缩放/水印/重命名 → 队列执行
struct BatchSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var selected: Set<String> = []
    @State private var spec = BatchSpec()
    @State private var renameEnabled = false
    @State private var renameTemplate = L10n.t("{名称}_{序号}")
    @State private var wmEnabled = false
    @State private var wmLogoMode = false
    @State private var wmText = "© PicBench"
    @State private var wmPosition: WatermarkSpec.Position = .bottomRight
    @State private var wmTiling = false
    @State private var wmLogoData: Data?
    @State private var wmLogoPicked = false
    @State private var limitEnabled = false
    @State private var limitText = "2048"
    @State private var outputDir: URL?
    @State private var running = false
    @State private var cancelRequested = false
    /// 线程安全取消标记（Runner 在后台队列读取）
    private final class CancelBox: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
        func cancel() { lock.lock(); defer { lock.unlock() }; flag = true }
    }
    @State private var cancelBox = CancelBox()
    @State private var progress: (done: Int, total: Int) = (0, 0)
    @State private var results: [BatchResult] = []
    @State private var exportingPDF = false

    private var hasItems: Bool { !model.browser.items.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("批量处理"))
                .font(.headline)

            if !hasItems {
                Text(L10n.t("当前没有打开文件夹（先打开一张图或一个文件夹）"))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                HStack(spacing: 12) {
                    // 文件列表
                    fileList
                    // 配置面板
                    configPanel
                }
                if running || !results.isEmpty {
                    progressBar
                }
                HStack {
                    if let dir = outputDir ?? defaultOut {
                        Text(L10n.t("输出到 %@", dir.path))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    if !selected.isEmpty && !running {
                        Button(L10n.t(exportingPDF ? L10n.t("导出中…") : L10n.t("导出所选为 PDF…"))) {
                            exportSelectedPDF()
                        }
                        .disabled(exportingPDF)
                        .help(L10n.isEnglish
                              ? "Merge selected images into one multi-page PDF (A4 auto)"
                              : L10n.t("把勾选的图片按顺序合并为一个多页 PDF（A4 自动横竖）"))
                    }
                    if running {
                        Button(L10n.t(cancelRequested ? L10n.t("正在取消…") : L10n.t("取消处理"))) {
                            cancelRequested = true
                            cancelBox.cancel()
                        }
                    } else if !results.isEmpty, let dir = outputDir ?? defaultOut {
                        Button(L10n.t("在 Finder 中打开输出目录")) {
                            NSWorkspace.shared.open(dir)
                        }
                    }
                    Button(L10n.t("关闭")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(false)
                    Button(running
                           ? L10n.t("处理中…")
                           : L10n.t("开始（%d 张）", selected.count)) {
                        start()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || running)
                }
            }
        }
        .padding(20)
        .frame(width: 680, height: 560)
        .onAppear {
            if selected.isEmpty {
                selected = Set(model.browser.items.map(\.url.absoluteString))
            }
        }
    }

    private var defaultOut: URL? {
        guard let root = model.browser.rootURL else { return nil }
        return BatchRunner.defaultOutputDirectory(for: root)
    }

    // MARK: 文件列表

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.t("共 %d 张 · 已选 %d", model.browser.items.count, selected.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.t("全选")) { selected = Set(model.browser.items.map(\.url.absoluteString)) }
                    .buttonStyle(.link)
                    .font(.caption)
                Button(L10n.t("全不选")) { selected.removeAll() }
                    .buttonStyle(.link)
                    .font(.caption)
            }
            List(model.browser.items, id: \.url.absoluteString) { item in
                let key = item.url.absoluteString
                HStack {
                    Image(systemName: selected.contains(key) ? "checkmark.square.fill" : "square")
                        .foregroundStyle(selected.contains(key) ? Color.accentColor : .secondary)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    if selected.contains(key) { selected.remove(key) } else { selected.insert(key) }
                }
            }
            .listStyle(.inset)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 配置面板

    private var configPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu {
                    if model.snapshot.batchPresets.isEmpty {
                        Text(L10n.t("暂无预设"))
                    } else {
                        ForEach(model.snapshot.batchPresets.sorted(by: { $0.key < $1.key }),
                                id: \.key) { name, preset in
                            Button(name) { applyBatchPreset(preset, name: name) }
                        }
                        Divider()
                        Menu(L10n.t("删除预设")) {
                            ForEach(model.snapshot.batchPresets.sorted(by: { $0.key < $1.key }),
                                    id: \.key) { name, _ in
                                Button(L10n.t("删除「%@」", name)) {
                                    model.snapshot.batchPresets.removeValue(forKey: name)
                                    model.showToast(L10n.t("已删除批量预设「%@」", name))
                                }
                            }
                        }
                    }
                    Divider()
                    Button(L10n.t("保存当前设置为预设…")) { saveBatchPreset() }
                } label: {
                    Label(L10n.t("预设"), systemImage: "slider.horizontal.3")
                }
                .fixedSize()
                .help(L10n.isEnglish
                      ? "Save / load common batch settings (logo watermark excluded)"
                      : L10n.t("保存 / 载入常用批量设置（Logo 水印不包含在预设中）"))
                Spacer()
            }

            Picker(L10n.t("格式"), selection: $spec.format) {
                ForEach(ImageFormat.exportFormats, id: \.rawValue) { f in
                    Text(f.displayName).tag(f)
                }
            }
            .onChange(of: spec.format) { _, f in
                if !ImageExporter.canExport(f) {
                    spec.format = .jpeg
                }
            }

            if spec.format == .jpeg || spec.format == .heic || spec.format == .webp {
                HStack {
                    Text(L10n.t("质量"))
                    Slider(value: $spec.quality, in: 0.4...1, step: 0.05)
                    Text("\(Int(spec.quality * 100))%").monospacedDigit().frame(width: 40)
                }
            }

            Toggle(L10n.t("限制长边"), isOn: $limitEnabled)
            if limitEnabled {
                HStack {
                    Text(L10n.t("像素"))
                    TextField("2048", text: $limitText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                }
            }

            Toggle(L10n.t("水印"), isOn: $wmEnabled)
            if wmEnabled {
                Picker("", selection: $wmLogoMode) {
                    Text(L10n.t("文字")).tag(false)
                    Text(L10n.t("图片 Logo")).tag(true)
                }
                .pickerStyle(.segmented)
                if wmLogoMode {
                    HStack {
                        Button(L10n.t(wmLogoPicked ? L10n.t("更换 Logo…") : L10n.t("选择 Logo 图片…"))) { pickLogo() }
                            .buttonStyle(.link)
                            .font(.caption)
                        if wmLogoPicked {
                            Button(L10n.t("移除")) { wmLogoData = nil; wmLogoPicked = false }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                    }
                } else {
                    TextField(L10n.t("水印文字"), text: $wmText)
                    Toggle(L10n.t("平铺"), isOn: $wmTiling)
                }
                Picker(L10n.t("位置"), selection: $wmPosition) {
                    ForEach(WatermarkSpec.Position.allCases, id: \.self) { p in
                        Text(L10n.t(p.displayName)).tag(p)
                    }
                }
                .labelsHidden()
            }

            Toggle(L10n.t("保留子目录结构"), isOn: $spec.preserveSubfolders)
                .help(L10n.isEnglish
                      ? "Keep the source folder structure under the output folder"
                      : L10n.t("在输出目录下保留源文件夹的子目录结构"))

            Toggle(L10n.t("重命名"), isOn: $renameEnabled)
            if renameEnabled {
                TextField(L10n.t("模板：{名称} {序号} {日期}"), text: $renameTemplate)
                let sample = BatchRunner.outputName(template: renameTemplate,
                                                    originalName: L10n.isEnglish ? "Photo.jpg" : L10n.t("照片.jpg"),
                                                    index: 3,
                                                    date: Date())
                Text(L10n.t("示例：%@.jpg", sample))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button(L10n.t("选择输出目录…")) { pickOutput() }
                    .buttonStyle(.link)
                if outputDir != nil {
                    Button(L10n.t("恢复默认")) { outputDir = nil }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        }
        .padding(12)
        .frame(width: 280)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var progressBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            if running {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                Text(L10n.t("处理中 %d/%d", progress.done, progress.total))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                let ok = results.filter(\.success).count
                let failed = results.count - ok
                Text(L10n.t("完成：成功 %d · 失败 %d", ok, failed))
                    .font(.caption)
                    .foregroundStyle(failed > 0 ? .orange : .green)
                if failed > 0 {
                    ForEach(results.filter { !$0.success }.prefix(3)) { r in
                        Text("✘ \(r.source.lastPathComponent): \(r.error ?? "")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: 动作

    private func pickOutput() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url {
            outputDir = url
        }
    }

    private func pickLogo() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.png, .jpeg, .image]
        if panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) {
            wmLogoData = data
            wmLogoPicked = true
        }
    }

    private var selectedURLs: [URL] {
        model.browser.items
            .map(\.url)
            .filter { selected.contains($0.absoluteString) }
    }

    /// 当前 UI 上的水印配置（Logo 模式：空 text + logoData）
    private var currentWatermark: WatermarkSpec? {
        guard wmEnabled else { return nil }
        var wm = WatermarkSpec()
        if wmLogoMode, let data = wmLogoData {
            wm.text = ""
            wm.logoData = data
        } else {
            wm.text = wmText
            wm.tiling = wmTiling
        }
        wm.position = wmPosition
        return wm
    }

    private func applyBatchPreset(_ preset: BatchPreset, name: String) {
        spec.format = preset.format
        spec.quality = preset.quality
        if let dim = preset.maxDimension, dim.isFinite, dim > 0, dim < 1_000_000 {
            limitEnabled = true
            limitText = String(Int(dim))
        } else {
            limitEnabled = false
        }
        spec.preserveSubfolders = preset.preserveSubfolders
        if let wm = preset.watermark {
            wmEnabled = true
            wmLogoMode = false
            wmText = wm.text
            wmPosition = wm.position
            wmTiling = wm.tiling
            wmLogoData = nil
            wmLogoPicked = false
        } else {
            wmEnabled = false
        }
        if let template = preset.renameTemplate {
            renameEnabled = true
            renameTemplate = template
        } else {
            renameEnabled = false
        }
        if let path = preset.outputDirectory {
            outputDir = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            outputDir = nil
        }
        model.showToast(L10n.t("已载入批量预设「%@」", name))
    }

    private func saveBatchPreset() {
        let alert = NSAlert()
        alert.messageText = L10n.t("保存批量预设")
        alert.informativeText = L10n.t("为当前批量设置命名（Logo 水印不包含在预设中）")
        let input = NSTextField(frame: CGRect(x: 0, y: 0, width: 220, height: 24))
        alert.accessoryView = input
        alert.addButton(withTitle: L10n.t("保存"))
        alert.addButton(withTitle: L10n.t("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = input.stringValue.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        var preset = BatchPreset()
        preset.format = spec.format
        preset.quality = spec.quality
        if limitEnabled, let d = Double(limitText), d > 0 {
            preset.maxDimension = CGFloat(d)
        }
        if wmEnabled, !wmLogoMode {
            preset.watermark = currentWatermark
        }
        if renameEnabled {
            preset.renameTemplate = renameTemplate
        }
        preset.outputDirectory = outputDir?.path
        preset.preserveSubfolders = spec.preserveSubfolders
        model.snapshot.batchPresets[name] = preset
        let skippedLogo = wmEnabled && wmLogoMode
        model.showToast(L10n.isEnglish
                        ? (skippedLogo
                           ? "Preset \"\(name)\" saved (logo watermark excluded)"
                           : "Batch preset \"\(name)\" saved")
                        : (skippedLogo
                           ? L10n.t("已保存预设「%@」（Logo 水印未保存）", name)
                           : L10n.t("已保存批量预设「%@」", name)))
    }

    private func exportSelectedPDF() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = L10n.t("合并-%d.pdf", Int(Date().timeIntervalSince1970))
        panel.canCreateDirectories = true
        if let dir = outputDir
            ?? model.snapshot.lastExportDirectory.map({ URL(fileURLWithPath: $0, isDirectory: true) }) {
            panel.directoryURL = dir
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        exportingPDF = true
        let watermark = currentWatermark
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> (URL?, String?) in
                do {
                    // 流式：逐页解码/水印/绘制/释放，避免一次性把几十张大图读进内存
                    try PDFExporter.exportPages(
                        pageCount: urls.count, to: url, pageMode: .a4,
                        title: url.deletingPathExtension().lastPathComponent
                    ) { index in
                        var image = try BatchRunner.loadOrientedImage(url: urls[index])
                        if let watermark,
                           watermark.usesLogo || !watermark.text.trimmingCharacters(in: .whitespaces).isEmpty {
                            image = WatermarkRenderer.flattened(base: image, spec: watermark)
                        }
                        return image
                    }
                    return (url, nil)
                } catch {
                    return (nil, error.localizedDescription)
                }
            }.value
            await MainActor.run {
                exportingPDF = false
                if let out = outcome.0 {
                    model.snapshot.lastExportDirectory = out.deletingLastPathComponent().path
                    model.showToast(L10n.t("已导出 PDF：%@（%d 页）", out.lastPathComponent, urls.count))
                } else {
                    model.errorMessage = L10n.t("PDF 导出失败：%@", outcome.1 ?? L10n.t("未知错误"))
                }
            }
        }
    }

    private func start() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }

        var s = spec
        if limitEnabled, let d = Double(limitText), d > 0 {
            s.maxDimension = CGFloat(d)
        }
        if let wm = currentWatermark {
            s.watermark = wm
        }
        if renameEnabled {
            s.renameTemplate = renameTemplate
        }
        // 显式落定输出目录：此前默认 nil 时 Runner 按「每个文件所在目录」计算，
        // 子文件夹模式下输出散落各处，与 UI 展示的 <根目录>-processed 不一致
        s.outputDirectory = outputDir ?? defaultOut
        // 保留子目录结构时，需要相对源根目录计算；在主线程先取值，避免跨线程读 model
        let sourceRoot = model.browser.rootURL

        running = true
        cancelRequested = false
        cancelBox = CancelBox()
        let box = cancelBox
        results = []
        Task {
            let done = await Task.detached(priority: .userInitiated) {
                BatchRunner.process(urls: urls, spec: s, sourceRoot: sourceRoot,
                                    isCancelled: { box.isCancelled }) { done, total in
                    Task { @MainActor in
                        progress = (done, total)
                    }
                }
            }.value
            await MainActor.run {
                results = done
                running = false
            }
        }
    }
}
