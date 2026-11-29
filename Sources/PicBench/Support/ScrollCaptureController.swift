import AppKit
import CoreGraphics
import PicCore

/// 手动分段滚动截图：选区 → 抓首屏 → 用户滚动 → 「追加一屏」→ 重叠匹配拼接 → 完成。
/// 使用手动追加而非定时抓帧，避免用户未滚动时产生重复内容，也便于控制节奏。
final class ScrollCaptureController {
    private var region: CGRect = .zero
    private var screenFrame: CGRect = .zero
    private var firstFrame: CGImage?
    private var lastFrame: CGImage?
    private var appended: [CGImage] = []
    private var totalHeight = 0
    private var capturing = false
    private var finished = false
    private var onFinish: ((CGImage?) -> Void)?
    /// 最近一次失败原因（成功/用户取消时为 nil）
    private(set) var lastError: String?
    private var showCursor = false

    private let hud = ScrollCaptureHUD()
    private let maxHeight = 12_000

    var isActive: Bool { onFinish != nil }

    func start(region: CGRect, screenFrame: CGRect, showCursor: Bool = false,
               onFinish: @escaping (CGImage?) -> Void) {
        guard self.onFinish == nil else { return }
        self.region = region
        self.screenFrame = screenFrame
        self.showCursor = showCursor
        self.onFinish = onFinish
        firstFrame = nil
        lastFrame = nil
        appended = []
        totalHeight = 0
        capturing = true
        finished = false
        lastError = nil

        hud.onAppend = { [weak self] in self?.append() }
        hud.onFinish = { [weak self] in self?.finish() }
        hud.onCancel = { [weak self] in self?.cancel() }

        // 先抓首屏，再显示 HUD（HUD 也不会被拍入：sharingType=.none）
        Task { @MainActor in
            do {
                let image = try await CaptureGrabber.grab(selection: region, onScreen: screenFrame,
                                                          showCursor: self.showCursor)
                guard !self.finished else { return }
                self.firstFrame = image
                self.lastFrame = image
                self.totalHeight = image.height
                self.capturing = false
                self.hud.show(near: region)
                self.hud.update(status: L10n.t("滚动页面后点「追加一屏」"),
                                detail: L10n.isEnglish
                                    ? "First screen height \(image.height)px; scroll less than one screen each time"
                                    : L10n.t("首屏高度 %d px；每次滚动幅度不要超过一屏", image.height),
                                canAppend: true)
            } catch {
                self.capturing = false
                self.lastError = L10n.t("长截图首屏抓取失败：%@", error.localizedDescription)
                let callback = self.onFinish
                self.onFinish = nil
                self.hud.dismiss()
                callback?(nil)
            }
        }
    }

    private func append() {
        guard !capturing, !finished, let last = lastFrame else { return }
        capturing = true
        hud.update(status: L10n.t("正在抓取…"),
                   detail: L10n.t("请保持页面静止"), canAppend: false)

        Task { @MainActor in
            defer { self.capturing = false }
            do {
                let next = try await CaptureGrabber.grab(selection: self.region,
                                                         onScreen: self.screenFrame,
                                                         showCursor: self.showCursor)
                guard !self.finished else { return }
                if let match = ScrollStitcher.matchOffset(previous: last, next: next),
                   let rows = ScrollStitcher.newRowsImage(from: next, match: match) {
                    self.appended.append(rows)
                    self.totalHeight += rows.height
                    self.lastFrame = next
                    if self.totalHeight >= self.maxHeight {
                        self.hud.update(status: L10n.t("已达长图上限"),
                                        detail: L10n.isEnglish
                                            ? "Total height \(self.totalHeight)px"
                                            : L10n.t("总高度 %d px", self.totalHeight),
                                        canAppend: false)
                        self.finish()
                    } else {
                        self.hud.update(status: L10n.isEnglish
                                            ? "Appended \(rows.height)px"
                                            : L10n.t("已追加 %d px", rows.height),
                                        detail: L10n.isEnglish
                                            ? "Total height \(self.totalHeight)px; scroll and append again"
                                            : L10n.t("总高度 %d px；继续滚动后点「追加一屏」", self.totalHeight),
                                        canAppend: true)
                    }
                } else {
                    self.hud.update(status: L10n.t("未检测到新内容"),
                                    detail: L10n.t("请先滚动页面（幅度不超过一屏）再追加"),
                                    canAppend: true)
                }
            } catch {
                self.hud.update(status: L10n.t("抓取失败"),
                                detail: error.localizedDescription,
                                canAppend: true)
            }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        hud.dismiss()
        let image = firstFrame.flatMap { ScrollStitcher.compose(first: $0, appended: appended) }
        if image == nil { lastError = L10n.t("长截图合成失败（请确保每次滚动幅度小于一屏）") }
        let callback = onFinish
        onFinish = nil
        firstFrame = nil
        lastFrame = nil
        appended = []
        totalHeight = 0
        callback?(image)
    }

    private func cancel() {
        guard !finished else { return }
        finished = true
        lastError = nil
        hud.dismiss()
        let callback = onFinish
        onFinish = nil
        firstFrame = nil
        lastFrame = nil
        appended = []
        totalHeight = 0
        callback?(nil)
    }
}
