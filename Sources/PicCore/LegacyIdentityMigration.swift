import Foundation

/// 旧版身份（PicWorkbench → PicBench 改名）的一次性数据迁移：设置与贴图目录。
/// 静默、尽力而为：成功不打扰用户，失败只记日志（用户回到默认设置，重新设几项偏好即可）。
/// 旧版字符串有意保留（标有 legacy-identity），它们是找到旧数据的唯一线索；升级窗口结束后可整文件删除。
public enum LegacyIdentityMigration {
    // legacy-identity: 旧 bundle id 域（正式版）与裸跑二进制的域（swift run 时的进程名）
    public static let legacyDomains = ["cn.datajoke.PicWorkbench", "PicWorkbench"]
    // legacy-identity: 旧设置键（全小写）
    public static let legacySettingsKey = "cn.datajoke.picworkbench.settings"
    // legacy-identity: 旧贴图容器目录（Application Support 下）
    public static let legacyPinsContainer = "PicWorkbench"

    /// 迁移哨兵：做过一次（无论成败）就不再尝试，避免每次启动都去查旧域
    public static let doneKey = "cn.datajoke.picbench.migration.done"

    public struct Outcome: Equatable {
        public var settingsMigratedFrom: String? = nil
        public var appleLanguagesCopied = false
        public var pinsDirectoryMoved = false
        public var errors: [String] = []
        public init() {}
    }

    /// - Parameters:
    ///   - defaults: 新域（通常 `UserDefaults.standard`）
    ///   - newPinsDirectory: 新贴图目录（只取路径，不创建）
    ///   - legacyDomains: 旧域列表，按优先级排列（测试可注入）
    ///   - applicationSupport: Application Support 根目录（测试可注入）
    @discardableResult
    public static func run(defaults: UserDefaults = .standard,
                           newPinsDirectory: URL,
                           legacyDomains: [String] = legacyDomains,
                           applicationSupport: URL? = nil,
                           fileManager: FileManager = .default) -> Outcome {
        var outcome = Outcome()
        let alreadyDone = defaults.bool(forKey: doneKey)
        // 新键已有数据说明用户已在用新版：永不覆盖
        let hasNewSettings = defaults.data(forKey: SettingsSnapshot.storageKey) != nil
        if !alreadyDone, !hasNewSettings {
            for domain in legacyDomains {
                // 经 cfprefsd 读取，与旧应用看到的一致（旧实例可能仍在运行、plist 尚未落盘）
                guard let legacy = UserDefaults(suiteName: domain),
                      let blob = legacy.data(forKey: legacySettingsKey) else { continue }
                defaults.set(blob, forKey: SettingsSnapshot.storageKey)
                outcome.settingsMigratedFrom = domain
                if let languages = legacy.array(forKey: "AppleLanguages") {
                    defaults.set(languages, forKey: "AppleLanguages")
                    outcome.appleLanguagesCopied = true
                }
                break
            }
        }
        if !alreadyDone {
            migratePins(&outcome, to: newPinsDirectory, applicationSupport: applicationSupport,
                        fileManager: fileManager)
            defaults.set(true, forKey: doneKey)
        }
        return outcome
    }

    private static func migratePins(_ outcome: inout Outcome, to newPins: URL,
                                    applicationSupport: URL?, fileManager: FileManager) {
        let base = applicationSupport
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let oldContainer = base.appendingPathComponent(legacyPinsContainer, isDirectory: true)
        let oldPins = oldContainer.appendingPathComponent("pins", isDirectory: true)
        // 新目录已有清单 = 新版数据，不合并；旧目录不存在则无事可做
        guard fileManager.fileExists(atPath: oldPins.path),
              !fileManager.fileExists(atPath: newPins.appendingPathComponent("manifest.json").path) else { return }
        do {
            try fileManager.createDirectory(at: newPins.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 新目录存在但没有清单：多半是上次迁移中途失败留下的空壳，直接替换
            if fileManager.fileExists(atPath: newPins.path) {
                try fileManager.removeItem(at: newPins)
            }
            try fileManager.moveItem(at: oldPins, to: newPins)
            outcome.pinsDirectoryMoved = true
            if (try? fileManager.contentsOfDirectory(atPath: oldContainer.path).isEmpty) == true {
                try? fileManager.removeItem(at: oldContainer)
            }
        } catch {
            // moveItem 是原子操作：失败时旧目录完好；哨兵仍会置位，不重试
            outcome.errors.append("pins: \(error.localizedDescription)")
        }
    }
}
