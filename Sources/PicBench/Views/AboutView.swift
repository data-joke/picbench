import SwiftUI
import AppKit

/// 关于窗口：版本 / 协议 / 版权（accessory 应用没有系统「关于」菜单）
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }
    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
    }

    var body: some View {
        VStack(spacing: 14) {
            if let icon = NSImage(named: NSImage.applicationIconName) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 96, height: 96)
            }
            Text("PicBench")
                .font(.title2.bold())
            Text(L10n.t("版本 %@（%@）", version, build))
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(L10n.t("开源免费的 Mac 图片工作台：看图 · 标注 · 批量 · 采集"))
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider().padding(.horizontal, 40)
            VStack(spacing: 4) {
                Text(L10n.t("许可证：MIT License"))
                Text("Copyright © 2026 data-joke")
                Text(L10n.t("原生 Swift / SwiftUI + AppKit，零第三方依赖"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Button(L10n.t("关闭")) { dismiss() }
                .keyboardShortcut(.defaultAction)
                .padding(.top, 4)
        }
        .padding(28)
        .frame(width: 380, height: 380)
    }
}
