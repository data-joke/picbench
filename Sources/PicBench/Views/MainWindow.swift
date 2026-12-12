import SwiftUI
import PicCore

struct MainWindow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                // 视口常驻视图树：空状态时也承接拖放/粘贴后的渲染（A1）
                ViewportView(model: model)
                if model.document != nil {
                    viewerOverlays
                } else if !model.isProcessing {
                    EmptyStateView(model: model)
                }
                if model.isProcessing {
                    Color.black.opacity(0.15)
                    ProgressView()
                        .controlSize(.large)
                }
                // 操作反馈 toast（取色复制等）
                if let toast = model.toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
                            .padding(.bottom, model.bottomChromeHeight + 52)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if model.showExif, let doc = model.document {
                ExifPanel(doc: doc)
            }
        }
        // 640pt 下限：保证精简后的工具栏在旋转/裁剪导致窗口收窄时仍完整显示
        .frame(minWidth: 640, minHeight: 400)
        .navigationTitle(model.document?.url?.lastPathComponent ?? "PicBench")
        .toolbar { viewerToolbar }
        .alert(L10n.t("出错了"), isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })) {
            Button(L10n.t("好"), role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $model.showExportSheet) { ExportSheet(model: model) }
        .sheet(isPresented: $model.showResizeSheet) { ResizeSheet(model: model) }
        .sheet(isPresented: $model.showOnboarding) { OnboardingView(model: model) }
        .sheet(isPresented: $model.showAdjustSheet) { AdjustSheet(model: model) }
        .sheet(isPresented: $model.showWatermarkSheet) { WatermarkSheet(model: model) }
        .sheet(isPresented: $model.showBatchWindow) { BatchSheet(model: model) }
        .sheet(isPresented: $model.showOCRSheet) { OCRSheet(model: model) }
        .sheet(isPresented: $model.showCompareSheet) { CompareSheet(model: model) }
    }

    /// 有文档时的覆盖层（标注画布/裁剪框 + 底部条 + 高度上报）
    @ViewBuilder
    private var viewerOverlays: some View {
        ZStack {
            AnnotationCanvasView(model: model)
            OCRSelectionOverlayView(model: model)
            if model.isCropMode {
                CropOverlay(model: model)
            }
            if model.isAnnotateMode {
                AnnotationToolbar(model: model)
            }
            if model.isOCRSelectionMode {
                OCRSelectionBar(model: model)
            }
            VStack(spacing: 0) {
                Spacer()
                // A7：测量挂在内层真实条容器上（外层 VStack 因 Spacer 会占满全高，导致误报）
                VStack(spacing: 0) {
                    // 标注模式隐藏缩略图条：翻页会清空标注，同时给左侧工具栏腾出高度
                    if model.showThumbnails && model.folderCount > 1 && !model.isAnnotateMode {
                        ThumbnailStrip(model: model)
                            .padding(.bottom, 2)
                    }
                    InfoBar(model: model)
                }
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { model.bottomChromeHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, h in
                                model.bottomChromeHeight = h
                            }
                    }
                )
            }
        }
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var viewerToolbar: some ToolbarContent {
        // 导航放到标题栏左侧：不与右侧高频编辑操作争抢空间
        ToolbarItemGroup(placement: .navigation) {
            Button { model.navigate(-1) } label: { Image(systemName: "chevron.left") }
                .help(L10n.t("上一张（←）"))
                .accessibilityLabel(L10n.t("上一张"))
                .disabled(model.folderCount == 0 || (model.folderIndex ?? 0) <= 0)
            Button { model.navigate(1) } label: { Image(systemName: "chevron.right") }
                .help(L10n.t("下一张（→）"))
                .accessibilityLabel(L10n.t("下一张"))
                .disabled(model.folderCount == 0 || (model.folderIndex ?? 0) >= model.folderCount - 1)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            // 缩放（适应窗口/实际大小/长图模式收进百分比菜单）
            Button { model.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .help(L10n.t("缩小（- / ↓）"))
                .accessibilityLabel(L10n.t("缩小"))
                .disabled(model.document == nil)
            ZoomPercentMenu(model: model)
                .help(L10n.t("缩放比例（含适应窗口 / 实际大小 / 长图模式）"))
                .disabled(model.document == nil)
            Button { model.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .help(L10n.t("放大（+ / ↑）"))
                .accessibilityLabel(L10n.t("放大"))
                .disabled(model.document == nil)

            Divider()

            // 高频编辑：旋转/裁剪/标注始终可见，避免旋转后收进 » 溢出菜单
            Button { model.rotate(left: true) } label: { Image(systemName: "rotate.left") }
                .help(L10n.t("向左旋转（L）"))
                .accessibilityLabel(L10n.t("向左旋转"))
                .disabled(model.document == nil)
            Button { model.rotate(left: false) } label: { Image(systemName: "rotate.right") }
                .help(L10n.t("向右旋转（R）"))
                .accessibilityLabel(L10n.t("向右旋转"))
                .disabled(model.document == nil)
            Button {
                if model.isCropMode { model.cancelCrop() } else { model.enterCropMode() }
            } label: {
                Image(systemName: model.isCropMode ? "xmark.circle" : "crop")
            }
            .help(L10n.t(model.isCropMode ? L10n.t("取消裁剪（Esc）") : L10n.t("裁剪（⇧⌘K）")))
            .accessibilityLabel(L10n.t("裁剪"))
            .disabled(model.document == nil)

            Button {
                model.toggleAnnotateMode()
            } label: {
                Image(systemName: model.isAnnotateMode ? "pencil.and.list.clipboard" : "pencil.tip.crop.circle")
            }
            .help(L10n.t(model.isAnnotateMode ? L10n.t("退出标注（Esc）") : L10n.t("标注（箭头/文字/马赛克…）")))
            .accessibilityLabel(L10n.t("标注"))
            .disabled(model.composedImage == nil)

            Button {
                model.toggleOCRSelectionMode()
            } label: {
                Image(systemName: "text.viewfinder")
                    .foregroundStyle(model.isOCRSelectionMode ? Color.accentColor : Color.primary)
            }
            .help(model.isOCRSelectionMode ? L10n.t("退出划选文字（Esc）") : L10n.t("划选图片文字（⇧⌘T）"))
            .accessibilityLabel(L10n.t("划选图片文字"))
            .disabled(model.composedImage == nil)

            Divider()

            // 输出
            Button { model.showExportSheet = true } label: { Image(systemName: "square.and.arrow.up") }
                .help(L10n.t("导出为…（⇧⌘E）"))
                .accessibilityLabel(L10n.t("导出"))
                .disabled(model.composedImage == nil)

            // 低频操作收进「更多」，保证窄窗口下不折叠
            Menu {
                moreMenuItems
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .help(L10n.t("更多操作（翻转 / 调整大小 / 调整 / 水印 / 分享 / 查看）"))
            .accessibilityLabel(L10n.t("更多操作"))
            .disabled(model.document == nil)
        }
    }

    @ViewBuilder
    private var moreMenuItems: some View {
        Section(L10n.t("图像")) {
            Button(L10n.t("水平翻转（⇧X）")) { model.flip(horizontal: true) }
                .disabled(model.composedImage == nil)
            Button(L10n.t("垂直翻转（⇧Y）")) { model.flip(horizontal: false) }
                .disabled(model.composedImage == nil)
            Button(L10n.t("调整大小…（⇧⌘R）")) { model.showResizeSheet = true }
                .disabled(model.composedImage == nil)
        }
        Section(L10n.t("输出")) {
            Button(L10n.t("图像调整…")) { model.showAdjustSheet = true }
                .disabled(model.composedImage == nil)
            Button(L10n.t("水印…")) { model.showWatermarkSheet = true }
                .disabled(model.composedImage == nil)
            Button(L10n.t("分享…")) { model.shareCurrentImage() }
                .disabled(model.composedImage == nil)
        }
        Section(L10n.t("查看")) {
            Button(L10n.t("对比原图…（⌥⌘B）")) { model.showCompareSheet = true }
                .disabled(model.composedImage == nil)
            Button(L10n.t(model.showExif ? L10n.t("隐藏元数据面板（⌘I）") : L10n.t("显示元数据面板（⌘I）"))) {
                model.showExif.toggle()
            }
            .disabled(model.document == nil)
            Button(L10n.t(model.showThumbnails ? L10n.t("隐藏缩略图条") : L10n.t("显示缩略图条"))) {
                model.showThumbnails.toggle()
                model.snapshot.showThumbnails = model.showThumbnails
            }
            .disabled(model.folderCount == 0)
            Button(L10n.t(model.isSlideshowActive ? L10n.t("停止幻灯片") : L10n.t("幻灯片播放"))) {
                model.toggleSlideshow()
            }
            .disabled(model.folderCount == 0)
        }
    }

}

/// 缩放百分比菜单（直接订阅高频 status 对象，实时刷新）
private struct ZoomPercentMenu: View {
    @ObservedObject var model: AppModel
    @ObservedObject var status: ViewportStatus

    init(model: AppModel) {
        self.model = model
        self.status = model.status
    }

    var body: some View {
        Menu {
            Button(L10n.t("适应窗口（0）")) { model.fitToWindow() }
            Button(L10n.t("实际大小 100%（1）")) { model.actualSize() }
            Button(L10n.t(status.isFitWidthMode ? L10n.t("退出长图模式（W / Esc）") : L10n.t("长图模式：适应宽度+滚轮滚动（W）"))) {
                model.sendViewportCommand(.fitWidthToggle)
            }
            Divider()
            ForEach([25, 50, 100, 200, 400, 800], id: \.self) { p in
                Button("\(p)%") { model.setZoomPercent(p) }
            }
        } label: {
            Text("\(status.percent)%")
                .monospacedDigit()
                .frame(minWidth: 48)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .padding(.horizontal, 2)
    }
}

/// OCR 结果面板（可编辑 + 复制）
struct OCRSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.t("识别文字"))
                    .font(.headline)
                Spacer()
                Text(L10n.t("%d 字", model.ocrText.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Picker(L10n.t("语言"), selection: Binding(
                    get: { model.snapshot.ocrLanguage },
                    set: { model.snapshot.ocrLanguage = $0 }
                )) {
                    ForEach(OCRLanguage.allCases, id: \.self) { lang in
                        Text(L10n.t(lang.displayName)).tag(lang)
                    }
                }
                .frame(width: 180)
                Toggle(L10n.t("识别后自动复制"), isOn: Binding(
                    get: { model.snapshot.ocrAutoCopy },
                    set: { model.snapshot.ocrAutoCopy = $0 }
                ))
                Spacer()
                Button(L10n.t("重新识别")) { model.runOCR() }
                    .disabled(model.isRunningOCR)
            }
            .font(.caption)
            TextEditor(text: $model.ocrText)
                .font(.system(size: 13))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .border(Color(nsColor: .separatorColor))
            HStack {
                Button(L10n.t("全部复制")) {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(model.ocrText, forType: .string)
                    model.showToast(L10n.t("已复制 %d 字", model.ocrText.count))
                }
                Spacer()
                Button(L10n.t("关闭")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520, height: 480)
    }
}
