import Foundation

// MARK: - 设置枚举（Codable，存 UserDefaults）

public enum InteractionPreset: String, CaseIterable, Codable, Sendable {
    /// Windows 经典（ACDSee 式）：滚轮直接缩放
    case windowsClassic
    /// 浏览器式：Cmd/Ctrl+滚轮缩放，裸滚轮翻页/滚动
    case browserStyle

    public var displayName: String {
        switch self {
        case .windowsClassic: return "Windows 经典（滚轮缩放）"
        case .browserStyle: return "浏览器式（⌘+滚轮缩放）"
        }
    }

    public var detail: String {
        switch self {
        case .windowsClassic: return "滚轮以鼠标位置为中心缩放，左键拖动平移"
        case .browserStyle: return "⌘/⌃ + 滚轮缩放，裸滚轮翻页（放大后为滚动）"
        }
    }
}

public enum DoubleClickAction: String, CaseIterable, Codable, Sendable {
    case toggle100 = "100% ↔ 适应窗口"
    case toggle2x = "2× ↔ 适应窗口"
    case noneAction = "无操作"

    public var displayName: String { rawValue }
}

public enum WindowPolicy: String, CaseIterable, Codable, Sendable {
    /// 窗口适应图片
    case fitToImage
    /// 固定窗口
    case fixed

    public var displayName: String {
        switch self {
        case .fitToImage: return "窗口适应图片"
        case .fixed: return "固定窗口大小"
        }
    }
}

public enum ThemeMode: String, CaseIterable, Codable, Sendable {
    case system, light, dark

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public enum SlideshowInterval: Double, CaseIterable, Codable, Sendable {
    case three = 3
    case five = 5
    case ten = 10

    public var displayName: String { "\(Int(rawValue)) 秒" }
}

/// GIF 录制帧率预设（档位即采集帧率；默认 15，1.1.0 及更早为 10）
public enum GifFrameRate: Int, CaseIterable, Codable, Sendable {
    case fps5 = 5
    case fps10 = 10
    case fps15 = 15
    case fps20 = 20
    case fps30 = 30

    public var displayName: String { "\(rawValue) fps" }
}

/// GIF 最大宽度预设（输出像素宽度；只缩不放）
public enum GifMaxWidth: Int, CaseIterable, Codable, Sendable {
    case w480 = 480
    case w720 = 720
    case w1080 = 1080
    case w1440 = 1440

    public var displayName: String { "\(rawValue) px" }
}

// MARK: - 设置快照

/// 截图完成后的默认动作（双击选区触发；工具条可随时显式选择其它）
public enum CaptureAction: String, Codable, CaseIterable, Sendable {
    case pin = "贴图"
    case edit = "编辑标注"
    case copy = "复制到剪贴板"
}

public enum AppLanguage: String, Codable, CaseIterable, Sendable {
    case system, chinese, english

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .chinese: return "简体中文"
        case .english: return "English"
        }
    }
}

public struct SettingsSnapshot: Codable, Equatable {
    public var preset: InteractionPreset = .windowsClassic
    public var inertiaPanning: Bool = true
    public var doubleClick: DoubleClickAction = .toggle100
    public var windowPolicy: WindowPolicy = .fitToImage
    public var theme: ThemeMode = .system
    public var sortKey: SortKey = .name
    public var sortAscending: Bool = true
    public var includeSubfolders: Bool = false
    public var showThumbnails: Bool = true
    public var slideshowInterval: SlideshowInterval = .three
    public var onboardingDone: Bool = false
    /// 用户保存的标注样式模板
    public var annotationPresets: [String: AnnotationStyle] = [:]
    /// 截图完成后双击选区 / 确定执行的默认动作（默认复制到剪贴板；保留字段兼容旧配置）
    public var captureDefaultAction: CaptureAction = .copy
    /// 屏幕截图全局快捷键（默认 ⌃⌘S；可在设置中录制修改）
    public var captureShortcut: ShortcutSpec = .defaultCapture
    /// 上次导出目录（新窗口导出时预填）
    public var lastExportDirectory: String? = nil
    /// 上次导出格式（重新打开导出面板时恢复）
    public var lastExportFormat: ExportFormat? = nil
    /// 标注样式按工具跨会话记忆
    public var perToolAnnotationStyles: [String: AnnotationStyle] = [:]
    /// 首次进入标注模式的提示是否已展示
    public var annotationModeTipShown: Bool = false
    /// 用户保存的批量处理预设
    public var batchPresets: [String: BatchPreset] = [:]
    /// 最近打开的文件/文件夹（最新在前，最多 10 条）
    public var recentPaths: [String] = []
    /// 上次浏览的文件夹（菜单「打开上次文件夹」）
    public var lastFolderPath: String? = nil
    /// 界面语言（核心界面即时切换；系统菜单重启后生效）
    public var appLanguage: AppLanguage = .system
    /// 旧版 Quick Access 浮层配置（已下线，保留字段做旧配置容错解码）
    public var showQuickAccess: Bool = false
    /// Quick Access 自动消失秒数
    public var quickAccessDuration: Double = 4
    /// 延时截图秒数（菜单统一入口）
    public var captureDelay: Int = 3
    /// 截图/录制是否包含鼠标指针
    public var showCursorInCaptures: Bool = false
    /// GIF 录制帧率 / 最大宽度（设置→截图；帧率 1.1.0 及更早默认 10，宽度 720 = 原固定值）
    public var gifFrameRate: GifFrameRate = .fps15
    public var gifMaxWidth: GifMaxWidth = .w720
    /// 用户在屏幕录制权限引导窗点过「暂不」：启动时不再自动弹，使用截图类功能时才弹
    public var screenRecordingPromptDismissed: Bool = false
    /// 上次截图选区（全局 AppKit 坐标；用于「重复上次截图」）
    public var lastCaptureRegion: CGRect? = nil
    /// 上次导出的质量 / 长边限制
    public var lastExportQuality: Double = 0.9
    public var lastExportLimitEnabled: Bool = false
    public var lastExportLimitValue: Int = 2048
    /// 上次导出水印（不写入文档，仅导出时合成）
    public var lastExportWatermarkEnabled: Bool = false
    public var lastExportWatermarkText: String = ""
    public var lastExportWatermarkPosition: WatermarkSpec.Position = .bottomRight
    /// 导出文件名模板（{name}/{date}/{time}）
    public var exportNameTemplate: String = "{name}"
    /// 启动后恢复上次的贴图
    public var restorePinsOnLaunch: Bool = false
    /// OCR 识别语言与自动复制
    public var ocrLanguage: OCRLanguage = .auto
    public var ocrAutoCopy: Bool = false

    public init() {}

    public static let storageKey = "cn.datajoke.picbench.settings"

    /// 容错解码：缺字段或字段类型/枚举值异常时逐字段回退默认值
    /// （此前仅容忍缺字段：某字段类型变化会让整包 decode 抛错，全部设置被静默重置）
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        preset = (try? c.decodeIfPresent(InteractionPreset.self, forKey: .preset)) ?? .windowsClassic
        inertiaPanning = (try? c.decodeIfPresent(Bool.self, forKey: .inertiaPanning)) ?? true
        doubleClick = (try? c.decodeIfPresent(DoubleClickAction.self, forKey: .doubleClick)) ?? .toggle100
        windowPolicy = (try? c.decodeIfPresent(WindowPolicy.self, forKey: .windowPolicy)) ?? .fitToImage
        theme = (try? c.decodeIfPresent(ThemeMode.self, forKey: .theme)) ?? .system
        sortKey = (try? c.decodeIfPresent(SortKey.self, forKey: .sortKey)) ?? .name
        sortAscending = (try? c.decodeIfPresent(Bool.self, forKey: .sortAscending)) ?? true
        includeSubfolders = (try? c.decodeIfPresent(Bool.self, forKey: .includeSubfolders)) ?? false
        showThumbnails = (try? c.decodeIfPresent(Bool.self, forKey: .showThumbnails)) ?? true
        slideshowInterval = (try? c.decodeIfPresent(SlideshowInterval.self, forKey: .slideshowInterval)) ?? .three
        onboardingDone = (try? c.decodeIfPresent(Bool.self, forKey: .onboardingDone)) ?? false
        annotationPresets = (try? c.decodeIfPresent([String: AnnotationStyle].self, forKey: .annotationPresets)) ?? [:]
        captureDefaultAction = (try? c.decodeIfPresent(CaptureAction.self, forKey: .captureDefaultAction)) ?? .copy
        captureShortcut = (try? c.decodeIfPresent(ShortcutSpec.self, forKey: .captureShortcut)) ?? .defaultCapture
        lastExportDirectory = (try? c.decodeIfPresent(String.self, forKey: .lastExportDirectory)) ?? nil
        lastExportFormat = (try? c.decodeIfPresent(ExportFormat.self, forKey: .lastExportFormat)) ?? nil
        perToolAnnotationStyles = (try? c.decodeIfPresent([String: AnnotationStyle].self, forKey: .perToolAnnotationStyles)) ?? [:]
        annotationModeTipShown = (try? c.decodeIfPresent(Bool.self, forKey: .annotationModeTipShown)) ?? false
        batchPresets = (try? c.decodeIfPresent([String: BatchPreset].self, forKey: .batchPresets)) ?? [:]
        recentPaths = (try? c.decodeIfPresent([String].self, forKey: .recentPaths)) ?? []
        lastFolderPath = (try? c.decodeIfPresent(String.self, forKey: .lastFolderPath)) ?? nil
        appLanguage = (try? c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage)) ?? .system
        showQuickAccess = (try? c.decodeIfPresent(Bool.self, forKey: .showQuickAccess)) ?? false
        quickAccessDuration = (try? c.decodeIfPresent(Double.self, forKey: .quickAccessDuration)) ?? 4
        captureDelay = (try? c.decodeIfPresent(Int.self, forKey: .captureDelay)) ?? 3
        showCursorInCaptures = (try? c.decodeIfPresent(Bool.self, forKey: .showCursorInCaptures)) ?? false
        gifFrameRate = (try? c.decodeIfPresent(GifFrameRate.self, forKey: .gifFrameRate)) ?? .fps15
        gifMaxWidth = (try? c.decodeIfPresent(GifMaxWidth.self, forKey: .gifMaxWidth)) ?? .w720
        screenRecordingPromptDismissed = (try? c.decodeIfPresent(Bool.self, forKey: .screenRecordingPromptDismissed)) ?? false
        lastCaptureRegion = (try? c.decodeIfPresent(CGRect.self, forKey: .lastCaptureRegion)) ?? nil
        lastExportQuality = (try? c.decodeIfPresent(Double.self, forKey: .lastExportQuality)) ?? 0.9
        lastExportLimitEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .lastExportLimitEnabled)) ?? false
        lastExportLimitValue = (try? c.decodeIfPresent(Int.self, forKey: .lastExportLimitValue)) ?? 2048
        lastExportWatermarkEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .lastExportWatermarkEnabled)) ?? false
        lastExportWatermarkText = (try? c.decodeIfPresent(String.self, forKey: .lastExportWatermarkText)) ?? ""
        lastExportWatermarkPosition = (try? c.decodeIfPresent(WatermarkSpec.Position.self, forKey: .lastExportWatermarkPosition)) ?? .bottomRight
        exportNameTemplate = (try? c.decodeIfPresent(String.self, forKey: .exportNameTemplate)) ?? "{name}"
        restorePinsOnLaunch = (try? c.decodeIfPresent(Bool.self, forKey: .restorePinsOnLaunch)) ?? false
        ocrLanguage = (try? c.decodeIfPresent(OCRLanguage.self, forKey: .ocrLanguage)) ?? .auto
        ocrAutoCopy = (try? c.decodeIfPresent(Bool.self, forKey: .ocrAutoCopy)) ?? false
    }

    public static func load(defaults: UserDefaults = .standard) -> SettingsSnapshot {
        guard let data = defaults.data(forKey: storageKey),
              let snapshot = try? JSONDecoder().decode(SettingsSnapshot.self, from: data) else {
            return SettingsSnapshot()
        }
        return snapshot
    }

    public func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }

    /// 当前预设是否「滚轮直接缩放」
    public var wheelZooms: Bool { preset == .windowsClassic }
}

/// 最近打开列表的纯逻辑（去重、置顶、限长，可单测）
public enum RecentItems {
    public static func updated(_ path: String, in list: [String], limit: Int = 10) -> [String] {
        guard !path.isEmpty else { return list }
        var result = list.filter { $0 != path }
        result.insert(path, at: 0)
        return Array(result.prefix(max(limit, 1)))
    }
}
