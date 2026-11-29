import Foundation

// MARK: - 排序

public enum SortKey: String, CaseIterable, Codable, Sendable {
    case name, date, size

    public var displayName: String {
        switch self {
        case .name: return "名称"
        case .date: return "修改时间"
        case .size: return "大小"
        }
    }
}

// MARK: - 条目

public struct FolderItem: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let byteSize: Int64?
    public let modificationDate: Date?

    public init(url: URL) {
        self.url = url
        self.name = url.lastPathComponent
        let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        self.byteSize = vals?.fileSize.map(Int64.init)
        self.modificationDate = vals?.contentModificationDate
    }

    public static func == (lhs: FolderItem, rhs: FolderItem) -> Bool { lhs.url == rhs.url }
}

// MARK: - 浏览器

/// 文件夹内图片清单：排序、筛选、当前索引
public final class FolderBrowser {

    public private(set) var items: [FolderItem] = []
    public private(set) var currentIndex: Int?
    public private(set) var rootURL: URL?

    public var sortKey: SortKey = .name
    public var ascending: Bool = true
    /// 穿透子文件夹
    public var includeSubfolders: Bool = false

    public init() {}

    /// 扫描目录（含子文件夹可选），完成后聚焦指定文件。
    /// 同步版本，小目录与测试用；大目录请走 beginLoading + scan（后台）+ install。
    public func load(folder: URL, focusing file: URL? = nil) {
        install(folder: folder,
                items: Self.scan(folder: folder, recursive: includeSubfolders,
                                 sortKey: sortKey, ascending: ascending),
                focusing: file)
    }

    /// 开始加载：立即切换根目录并清空清单（扫描期间翻页自然禁用），结果稍后由 install 装入
    public func beginLoading(folder: URL) {
        rootURL = folder
        items = []
        currentIndex = nil
    }

    /// 列目录 + 读元数据 + 排序。纯计算，可在后台线程执行。
    public static func scan(folder: URL, recursive: Bool,
                            sortKey: SortKey, ascending: Bool) -> [FolderItem] {
        sorted(listImageFiles(in: folder, recursive: recursive).map(FolderItem.init),
               sortKey: sortKey, ascending: ascending)
    }

    /// 装入一次扫描的结果（主线程）。扫描期间若改过排序设置，按当前设置重排。
    public func install(folder: URL, items scanned: [FolderItem], focusing file: URL? = nil,
                        scanSortKey: SortKey? = nil, scanAscending: Bool? = nil) {
        rootURL = folder
        if let scanSortKey, let scanAscending,
           scanSortKey != sortKey || scanAscending != ascending {
            items = Self.sorted(scanned, sortKey: sortKey, ascending: ascending)
        } else {
            items = scanned
        }
        currentIndex = nil
        if let file = file {
            currentIndex = items.firstIndex { $0.url.standardizedFileURL == file.standardizedFileURL }
        }
    }

    /// 直接以单文件构建（该文件所在目录为浏览范围）
    public func load(focusingSingleFile file: URL) {
        load(folder: file.deletingLastPathComponent(), focusing: file)
    }

    public var currentURL: URL? {
        guard let i = currentIndex, items.indices.contains(i) else { return nil }
        return items[i].url
    }

    /// 相对导航；返回目标 URL。
    /// 越界时吸附到端点；已在端点再按同方向返回 nil（否则重载当前图会静默清空撤销栈与标注）。
    @discardableResult
    public func navigate(_ delta: Int, wrap: Bool = false) -> URL? {
        guard !items.isEmpty else { return nil }
        let cur = currentIndex ?? 0
        var idx = cur + delta
        if wrap {
            idx = ((idx % items.count) + items.count) % items.count
        } else {
            if idx < 0 { idx = 0 }
            if idx >= items.count { idx = items.count - 1 }
            if idx == cur { return nil }   // 端点短路：不触发重载
        }
        currentIndex = idx
        return items[idx].url
    }

    /// 跳到指定 URL（不存在于清单时返回 nil）
    @discardableResult
    public func jump(to url: URL) -> Int? {
        let target = url.standardizedFileURL
        guard let idx = items.firstIndex(where: { $0.url.standardizedFileURL == target }) else { return nil }
        currentIndex = idx
        return idx
    }

    /// 外部直接设置当前索引（越界忽略）
    public func setCurrentIndex(_ index: Int) {
        guard items.indices.contains(index) else { return }
        currentIndex = index
    }

    /// 重新排序（保持当前文件不动）
    public func reSort(key: SortKey, ascending: Bool) {
        sortKey = key
        self.ascending = ascending
        guard let current = currentURL else {
            items = Self.sorted(items, sortKey: key, ascending: ascending)
            return
        }
        items = Self.sorted(items, sortKey: key, ascending: ascending)
        jump(to: current)
    }

    /// 移除一个条目（删除文件后），修正索引
    public func remove(url: URL) {
        guard let idx = items.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { return }
        items.remove(at: idx)
        if items.isEmpty {
            currentIndex = nil
            return
        }
        currentIndex = min(idx, items.count - 1)
    }

    /// 清空浏览上下文（粘贴/拖入的内存位图脱离文件夹，翻页不再跳回旧列表）
    public func clear() {
        items = []
        currentIndex = nil
        rootURL = nil
    }

    // MARK: - Private

    private static func listImageFiles(in folder: URL, recursive: Bool) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        if recursive {
            if let en = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                for case let url as URL in en {
                    var isDir: ObjCBool = false
                    if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue,
                       ImageFormat.isSupported(url: url) {
                        result.append(url)
                    }
                }
            }
        } else {
            guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return [] }
            result = names
                .filter { !($0 as NSString).hasPrefix(".") && ImageFormat.fromExtension(( $0 as NSString).pathExtension) != .unknown }
                .map { folder.appendingPathComponent($0) }
        }
        return result
    }

    /// 排序（基于 FolderItem 已缓存的元数据；此前对 URL 逐次比较做 file stat，O(n log n) 次 IO）
    private static func sorted(_ items: [FolderItem], sortKey: SortKey, ascending: Bool) -> [FolderItem] {
        items.sorted { a, b in
            let result: ComparisonResult
            switch sortKey {
            case .name:
                result = a.name.localizedStandardCompare(b.name)
            case .date:
                let da = a.modificationDate ?? .distantPast
                let db = b.modificationDate ?? .distantPast
                result = da.compare(db)
            case .size:
                let sa = a.byteSize ?? 0
                let sb = b.byteSize ?? 0
                result = sa == sb ? .orderedSame : (sa < sb ? .orderedAscending : .orderedDescending)
            }
            // 严格弱序：相等必须返回 false（此前降序时相等返回 true，结果不稳定）
            return ascending ? result == .orderedAscending : result == .orderedDescending
        }
    }
}
