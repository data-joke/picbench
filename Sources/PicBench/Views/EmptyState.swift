import SwiftUI
import UniformTypeIdentifiers
import PicCore

/// 无文档时的空状态：拖入 / 打开 / 粘贴（支持整面拖放，A1）
struct EmptyStateView: View {
    @ObservedObject var model: AppModel
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 72, weight: .light))
                .foregroundStyle(.tertiary)
            Text(L10n.t(isDropTargeted ? L10n.t("松开即可打开") : L10n.t("把图片或文件夹拖到这里")))
                .font(.title2)
            Text(L10n.t("或"))
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button {
                    model.openFileDialog()
                } label: {
                    Label(L10n.t("打开文件"), systemImage: "photo")
                }
                Button {
                    model.openFolderDialog()
                } label: {
                    Label(L10n.t("打开文件夹"), systemImage: "folder")
                }
                Button {
                    model.pasteFromClipboard()
                } label: {
                    Label(L10n.t("粘贴 ⌘V"), systemImage: "doc.on.clipboard")
                }
                Button {
                    model.captureScreenArea()
                } label: {
                    Label(L10n.t("截图 %@", model.snapshot.captureShortcut.displayString),
                          systemImage: "camera.viewfinder")
                }
            }
            Text("Supports JPG · PNG · GIF · WebP · AVIF · HEIC · TIFF · BMP · SVG")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Text(L10n.isEnglish
                 ? "Shortcuts: ⇧⌘T OCR · ⌥P pin · W long image · ⌘+click color picker (see Help)"
                 : L10n.t("快捷键：⇧⌘T 识别文字 · ⌥P 贴图置顶 · W 长图模式 · ⌘+点击取色（完整列表见帮助菜单）"))
                .font(.caption)
                .foregroundStyle(.tertiary)
            if !model.snapshot.recentPaths.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.t("最近打开"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(Array(model.snapshot.recentPaths.prefix(4)), id: \.self) { path in
                        Button {
                            model.openRecent(path)
                        } label: {
                            Label(URL(fileURLWithPath: path).lastPathComponent,
                                  systemImage: isFolder(path) ? "folder" : "photo")
                                .font(.caption)
                                .lineLimit(1)
                        }
                        .buttonStyle(.link)
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                              style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .padding(24)
        )
        .onDrop(of: [UTType.fileURL, UTType.image], isTargeted: $isDropTargeted) { providers in
            DropSupport.handle(providers: providers, model: model)
        }
    }

    private func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
