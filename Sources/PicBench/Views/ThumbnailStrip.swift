import SwiftUI
import UniformTypeIdentifiers
import PicCore

// MARK: - 缩略图异步加载

final class ThumbnailProvider {
    static let shared = ThumbnailProvider()

    private let cache = NSCache<NSString, NSImage>()
    /// 并发上限 2（此前无上限：快速滚动缩略图条会同时发起几十个全图解码，单张瞬时 ~100-160MB）
    private let queue = OperationQueue()

    init() {
        cache.countLimit = 600
        cache.totalCostLimit = 64 * 1024 * 1024
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
    }

    /// 缓存 key 含修改时间（此前仅路径：文件被外部替换后缩略图一直显示旧图）
    private func cacheKey(for url: URL) -> NSString {
        let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(Int(mtime))" as NSString
    }

    func thumbnail(for url: URL) -> NSImage? {
        let key = cacheKey(for: url)
        if let hit = cache.object(forKey: key) { return hit }
        guard let cg = ImageLoader.createThumbnail(url: url, maxPixel: 160, preferEmbedded: true) else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key, cost: cg.width * cg.height * 4)
        return img
    }

    func load(url: URL, completion: @escaping (NSImage?) -> Void) {
        queue.addOperation { [weak self] in
            let img = self?.thumbnail(for: url)
            DispatchQueue.main.async { completion(img) }
        }
    }
}

// MARK: - 底部缩略图条

struct ThumbnailStrip: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 6) {
                    // id 用 url（offset 在删除/排序后会导致 cell 复用错位，A5）
                    ForEach(Array(model.browser.items.enumerated()), id: \.element.url.absoluteString) { index, item in
                        thumbCell(item: item, index: index)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .frame(height: 76)
            .background(.bar)
            .onChange(of: model.folderIndex) { _, newValue in
                if let idx = newValue, model.browser.items.indices.contains(idx) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(model.browser.items[idx].url.absoluteString, anchor: .center)
                    }
                }
            }
            .onAppear {
                if let idx = model.folderIndex, model.browser.items.indices.contains(idx) {
                    proxy.scrollTo(model.browser.items[idx].url.absoluteString, anchor: .center)
                }
            }
        }
    }

    /// 单个缩略图 cell（提取子方法避免长表达式类型检查超时；onDrag 支持拖出文件）
    private func thumbCell(item: FolderItem, index: Int) -> some View {
        ThumbCell(url: item.url, isSelected: index == model.folderIndex)
            .id(item.url.absoluteString)
            .onTapGesture { model.jump(to: index) }
            .onDrag {
                if let provider = NSItemProvider(contentsOf: item.url) {
                    return provider
                }
                let fallback = NSItemProvider()
                fallback.suggestedName = item.url.lastPathComponent
                return fallback
            }
    }
}

private struct ThumbCell: View {
    let url: URL
    let isSelected: Bool
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .controlBackgroundColor))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "photo")
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 64, height: 64)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isSelected ? Color.accentColor : .clear, lineWidth: 2.5)
        )
        .onAppear {
            guard image == nil else { return }
            ThumbnailProvider.shared.load(url: url) { img in
                image = img
            }
        }
    }
}
