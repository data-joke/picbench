import SwiftUI
import PicCore

/// 底部信息条：文件名 · 尺寸 · 格式 · 大小 · 缩放 · EXIF 摘要
struct InfoBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var status: ViewportStatus

    init(model: AppModel) {
        self.model = model
        self.status = model.status
    }

    var body: some View {
        HStack(spacing: 10) {
            // 位置
            if model.folderCount > 0, let idx = model.folderIndex {
                Text("\(idx + 1) / \(model.folderCount)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Divider().frame(height: 12)

            if let doc = model.document {
                Text(doc.url?.lastPathComponent ?? L10n.t("剪贴板图像"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(doc.url?.path ?? "")

                Text(sizeText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Text(doc.format.displayName)
                    .foregroundStyle(.secondary)

                if let size = doc.fileSize, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .foregroundStyle(.secondary)
                }

                if doc.isDownsampled {
                    Label(L10n.t("超大图预览"), systemImage: "sparkles")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help(L10n.t("原图超过 36MP，已加载长边 ≤ 8192px 的预览以保持流畅"))
                }

                if doc.isAnimated {
                    Label(L10n.t("动图 %d 帧", doc.frameCount), systemImage: "film")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let summary = model.exifSummary {
                    Text(summary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer()

            // 取色 HUD（悬停像素；RGB 也显示——README 承诺 HEX/RGB/坐标）
            if let px = status.hoverPixel {
                Text("\(px.hex) · \(px.rgb) · \(px.x),\(px.y)")
                    .monospacedDigit()
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(L10n.t("⌘+点击复制颜色值"))
            }

            if model.canUndo || model.canRedo {
                Text(L10n.t("已编辑"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("\(status.percent)%")
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(.bar)
    }

    private var sizeText: String {
        if let doc = model.document {
            let edited = model.composedSize
            if edited != doc.pixelSize && edited != .zero {
                return L10n.t("%d×%d（原 %d×%d）", Int(edited.width), Int(edited.height), Int(doc.pixelSize.width), Int(doc.pixelSize.height))
            }
            if doc.isDownsampled {
                // 超大图预览：显示真实原始尺寸（此前只显示 8192 预览尺寸）
                let o = doc.originalPixelSize
                return L10n.t("%d×%d（原图 %d×%d）", Int(doc.pixelSize.width), Int(doc.pixelSize.height), Int(o.width), Int(o.height))
            }
            return "\(Int(doc.pixelSize.width))×\(Int(doc.pixelSize.height))"
        }
        return ""
    }
}

// MARK: - EXIF 侧栏

struct ExifPanel: View {
    let doc: ImageDocument
    @State private var palette: [String] = []
    @State private var paletteCopied: String?

    var body: some View {
        let entries = ExifReader.entries(for: doc)
        let grouped = Dictionary(grouping: entries, by: { $0.section })
        List {
            ForEach(ExifSection.allCases, id: \.rawValue) { section in
                if let items = grouped[section], !items.isEmpty {
                    Section(section.rawValue) {
                        ForEach(items) { entry in
                            HStack {
                                Text(entry.key).foregroundStyle(.secondary)
                                Spacer()
                                Text(entry.value)
                                    .textSelection(.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(entry.value)
                            }
                        }
                    }
                }
            }
            if !palette.isEmpty {
                Section(L10n.t("主色板")) {
                    HStack(spacing: 8) {
                        ForEach(palette, id: \.self) { hex in
                            VStack(spacing: 3) {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Color(nsColor: NSColor(hex: hex) ?? .gray))
                                    .frame(width: 36, height: 28)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5)
                                            .stroke(paletteCopied == hex ? Color.accentColor : .clear, lineWidth: 2)
                                    )
                                Text(hex)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .onTapGesture {
                                let pb = NSPasteboard.general
                                pb.clearContents()
                                pb.setString(hex, forType: .string)
                                paletteCopied = hex
                            }
                            .help(L10n.t("点击复制 %@", hex))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .listStyle(.inset)
        .frame(minWidth: 260)
        // 切图即重算（此前只在 onAppear 算一次，EXIF 面板开着连续翻页时主色板一直是第一张的）
        .task(id: doc.url?.absoluteString ?? doc.pixelSize.debugDescription) {
            palette = []
            paletteCopied = nil
            let image = doc.image
            // 后台计算（大图全图缩放在主线程会卡）
            let result = await Task.detached(priority: .utility) {
                PixelReader.dominantColors(in: image)
            }.value
            if !Task.isCancelled {
                palette = result
            }
        }
    }
}

extension NSColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}
