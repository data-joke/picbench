import AppKit
import SwiftUI

/// 滚动长截图浮动控制条（非激活面板；sharingType=.none 避免被拍进长图）
final class ScrollCaptureHUD {
    private var panel: NSPanel?
    private var hosting: NSHostingView<ScrollCaptureHUDView>?

    var onAppend: (() -> Void)?
    var onFinish: (() -> Void)?
    var onCancel: (() -> Void)?

    func show(near region: CGRect) {
        if panel == nil { createPanel() }
        update(status: L10n.t("准备中…"), detail: "", canAppend: false)
        position(near: region)
        panel?.orderFrontRegardless()
    }

    func update(status: String, detail: String, canAppend: Bool) {
        let view = ScrollCaptureHUDView(status: status, detail: detail, canAppend: canAppend,
                                        onAppend: { [weak self] in self?.onAppend?() },
                                        onFinish: { [weak self] in self?.onFinish?() },
                                        onCancel: { [weak self] in self?.onCancel?() })
        if let hosting {
            hosting.rootView = view
        } else if let panel {
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: 0, width: 280, height: 120)
            host.autoresizingMask = [.width, .height]
            panel.contentView = host
            hosting = host
        }
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
        onAppend = nil
        onFinish = nil
        onCancel = nil
    }

    private func createPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 150),
                            styleMask: [.titled, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = L10n.t("滚动长截图")
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.sharingType = .none
        self.panel = panel
    }

    private func position(near region: CGRect) {
        guard let panel else { return }
        let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: region.midX, y: region.midY)) })
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        let size = panel.frame.size
        var x = region.maxX + 16
        var y = region.midY - size.height / 2
        if x + size.width > visible.maxX {
            x = region.minX - size.width - 16
        }
        if x < visible.minX { x = visible.maxX - size.width - 16 }
        if y + size.height > visible.maxY { y = visible.maxY - size.height - 16 }
        if y < visible.minY { y = visible.minY + 16 }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }
}

private struct ScrollCaptureHUDView: View {
    let status: String
    let detail: String
    let canAppend: Bool
    let onAppend: () -> Void
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.t(status))
                .font(.callout.weight(.medium))
            if !detail.isEmpty {
                Text(L10n.t(detail))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(L10n.t("追加一屏")) { onAppend() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canAppend)
                Button(L10n.t("完成")) { onFinish() }
                    .controlSize(.small)
                Spacer()
                Button(L10n.t("取消")) { onCancel() }
                    .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }
}
