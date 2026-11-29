import SwiftUI
import AppKit
import PicCore

/// A/B 对比：原图 vs 编辑后（含标注合成）。
/// 尺寸一致时用可拖拽分割线；几何编辑导致尺寸不同时退回并排对比。
struct CompareSheet: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var split: CGFloat = 0.5

    /// 两侧图像只在面板出现时准备一次（此前每次界面求值都整图合成 4~5 遍，
    /// 拖分割线时每个事件都触发，主线程跑满）。面板是模态的，打开期间文档不会变。
    /// 图按显示需要降采样到长边 1800px；尺寸文案仍用原始像素尺寸。
    @State private var originalImage: CGImage?
    @State private var editedImage: CGImage?
    @State private var originalSize: CGSize?
    @State private var editedSize: CGSize?

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n.t("对比原图"))
                    .font(.headline)
                Spacer()
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button(L10n.t("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if sameSize, let original = originalImage, let edited = editedImage {
                splitCompare(original: original, edited: edited)
            } else {
                HStack(spacing: 14) {
                    pane(title: L10n.t("原图"), image: originalImage)
                    pane(title: L10n.t("编辑后"), image: editedImage)
                }
            }

            HStack {
                Text(L10n.t("原图：%@", sizeText(originalSize)))
                Spacer()
                Text(L10n.t("编辑后：%@", sizeText(editedSize)))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 880, height: 580)
        .onAppear(perform: prepare)
    }

    /// 「编辑后」需要把标注合成进图，整图合成只在这里做一次
    private func prepare() {
        let original = model.originalForCompare
        let edited = model.editedForCompare
        originalSize = original.map { CGSize(width: $0.width, height: $0.height) }
        editedSize = edited.map { CGSize(width: $0.width, height: $0.height) }
        originalImage = original.map { ImageOps.resize($0, maxDimension: 1800) }
        editedImage = edited.map { ImageOps.resize($0, maxDimension: 1800) }
    }

    private var sameSize: Bool {
        guard let a = originalSize, let b = editedSize else { return false }
        return a.width == b.width && a.height == b.height
    }

    private var hint: String {
        if !model.hasPixelEdits && model.annotations.isEmpty {
            return L10n.t("当前没有编辑或标注，两侧内容相同")
        }
        return sameSize
            ? L10n.t("拖动分割线对比原图与编辑后")
            : L10n.t("几何编辑后尺寸不同，已切换为并排对比")
    }

    /// 可拖拽分割线：左原图、右编辑后，共用同一显示矩形
    private func splitCompare(original: CGImage, edited: CGImage) -> some View {
        GeometryReader { geo in
            let size = CGSize(width: edited.width, height: edited.height)
            let scale = min(geo.size.width / max(size.width, 1),
                            geo.size.height / max(size.height, 1))
            let drawSize = CGSize(width: size.width * scale, height: size.height * scale)
            let x = max(0, min(geo.size.width, geo.size.width * split))
            // mask 相对于图片自身 frame（drawSize），而不是 GeometryReader 全宽
            let imageInset = max(0, (geo.size.width - drawSize.width) / 2)
            let localSplit = max(0, min(drawSize.width, x - imageInset))
            ZStack {
                Rectangle().fill(Color(nsColor: .controlBackgroundColor))
                Image(nsImage: NSImage(cgImage: original,
                                       size: NSSize(width: original.width, height: original.height)))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: drawSize.width, height: drawSize.height)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: localSplit)
                    }
                Image(nsImage: NSImage(cgImage: edited,
                                       size: NSSize(width: edited.width, height: edited.height)))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: drawSize.width, height: drawSize.height)
                    .mask(alignment: .trailing) {
                        Rectangle().frame(width: max(0, drawSize.width - localSplit))
                    }
                // 分割线 + 拖拽手柄
                Rectangle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 2)
                    .shadow(color: .black.opacity(0.4), radius: 2)
                    .position(x: x, y: geo.size.height / 2)
                Circle()
                    .fill(Color.white)
                    .overlay(Circle().stroke(Color.black.opacity(0.25), lineWidth: 1))
                    .frame(width: 18, height: 18)
                    .position(x: x, y: geo.size.height / 2)
                HStack {
                    Text(L10n.t("原图"))
                    Spacer()
                    Text(L10n.t("编辑后"))
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity, alignment: .top)
                .padding(.top, 8)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                split = max(0, min(1, value.location.x / max(geo.size.width, 1)))
            })
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1))
        }
    }

    private func pane(title: String, image: CGImage?) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            ZStack {
                Rectangle().fill(Color(nsColor: .controlBackgroundColor))
                if let image {
                    Image(nsImage: NSImage(cgImage: image,
                                           size: NSSize(width: image.width, height: image.height)))
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                } else {
                    Text(L10n.t("无图像")).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sizeText(_ size: CGSize?) -> String {
        guard let size else { return L10n.t("无") }
        return "\(Int(size.width)) × \(Int(size.height))"
    }
}
