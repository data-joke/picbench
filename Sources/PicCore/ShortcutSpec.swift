import Foundation

// MARK: - 可持久化的快捷键描述（纯数据，不依赖 AppKit / Carbon）

/// 一个全局快捷键：虚拟键码 + 修饰键位掩码 + 显示用键名。
/// 键码与 `NSEvent.keyCode`、Carbon `kVK_*` 一致；修饰键使用自定义位掩码，
/// 避免把 UI 框架类型写进设置 JSON。
public struct ShortcutSpec: Codable, Equatable, Sendable {

    public struct Modifier: OptionSet, Codable, Equatable, Sendable {
        public let rawValue: UInt32

        public init(rawValue: UInt32) {
            self.rawValue = rawValue
        }

        public static let command = Modifier(rawValue: 1 << 0)
        public static let shift   = Modifier(rawValue: 1 << 1)
        public static let option  = Modifier(rawValue: 1 << 2)
        public static let control = Modifier(rawValue: 1 << 3)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            rawValue = try container.decode(UInt32.self)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    public var keyCode: UInt16
    public var modifiers: Modifier
    /// 显示用键名："S" / "F1" / "Space"
    public var keyLabel: String

    public init(keyCode: UInt16, modifiers: Modifier, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    // MARK: 默认组合（与原有硬编码保持一致）

    /// ⌃⌘S
    public static let defaultCapture = ShortcutSpec(keyCode: 1, modifiers: [.control, .command], keyLabel: "S")
    /// ⌃⌘G
    public static let defaultGIF = ShortcutSpec(keyCode: 5, modifiers: [.control, .command], keyLabel: "G")
    /// ⌃⌘⇧S
    public static let defaultDelayedCapture = ShortcutSpec(keyCode: 1, modifiers: [.control, .command, .shift], keyLabel: "S")
    /// ⌃⌘L
    public static let defaultScroll = ShortcutSpec(keyCode: 37, modifiers: [.control, .command], keyLabel: "L")
    /// ⌃⌘P（贴图剪贴板）
    public static let defaultPinClipboard = ShortcutSpec(keyCode: 35, modifiers: [.control, .command], keyLabel: "P")
    /// ⌃⌘T（截屏识别文字）
    public static let defaultQuickOCR = ShortcutSpec(keyCode: 17, modifiers: [.control, .command], keyLabel: "T")

    // MARK: 容错解码（新增字段/类型异常时逐字段回退，不整包失败）

    private enum CodingKeys: String, CodingKey {
        case keyCode, modifiers, keyLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keyCode = (try? c.decodeIfPresent(UInt16.self, forKey: .keyCode)) ?? 1
        modifiers = (try? c.decodeIfPresent(Modifier.self, forKey: .modifiers)) ?? [.control, .command]
        let label = (try? c.decodeIfPresent(String.self, forKey: .keyLabel)) ?? "S"
        keyLabel = label.isEmpty ? "S" : label
    }

    // MARK: 展示与校验

    /// macOS 约定顺序：⌃⌥⇧⌘ + 键名
    public var displayString: String {
        var result = ""
        if modifiers.contains(.control) { result += "⌃" }
        if modifiers.contains(.option) { result += "⌥" }
        if modifiers.contains(.shift) { result += "⇧" }
        if modifiers.contains(.command) { result += "⌘" }
        return result + keyLabel
    }

    /// 全局快捷键必须至少包含 ⌘ / ⌃ / ⌥ 之一，避免单字符误触。
    public var hasRequiredModifier: Bool {
        !modifiers.intersection([.command, .option, .control]).isEmpty
    }

    public func conflicts(with other: ShortcutSpec) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }

    /// F1–F15 的 Carbon 虚拟键码。SwiftUI 菜单无法用普通字符表达这些键，
    /// 因此 App 层不应为它们注册菜单快捷键（否则 "F1" 会被映射成字符 "F"）。
    public var isFunctionKey: Bool {
        switch Int(keyCode) {
        case 122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113:
            return true
        default:
            return false
        }
    }

    /// 常见系统保留组合（尽量避开，防止设置后系统功能被抢占）。
    public var isReservedSystemShortcut: Bool {
        let key = Int(keyCode)
        // ⌘Q / ⌘W / ⌘H / ⌘M / ⌘, / ⌘Tab / ⌘Space
        if modifiers == .command, [12, 13, 4, 46, 43, 48, 49].contains(key) { return true }
        // ⌃↑ / ⌃↓ / ⌃← / ⌃→（调度中心）
        if modifiers == .control, [126, 125, 123, 124].contains(key) { return true }
        // ⇧⌘3 / ⇧⌘4 / ⇧⌘5（系统截图）
        if modifiers == [.shift, .command], [20, 21, 23].contains(key) { return true }
        // ⌃⌘Q（锁屏）
        if modifiers == [.control, .command], key == 12 { return true }
        return false
    }
}

/// 录制结果的校验（纯逻辑，便于单测）。
public enum ShortcutValidation: Equatable {
    case ok
    case missingModifier
    case reservedSystem
    case duplicateFixed

    public static func check(_ spec: ShortcutSpec) -> ShortcutValidation {
        guard spec.hasRequiredModifier else { return .missingModifier }
        if spec.isReservedSystemShortcut { return .reservedSystem }
        let fixed = [ShortcutSpec.defaultGIF, ShortcutSpec.defaultDelayedCapture,
                     ShortcutSpec.defaultScroll, ShortcutSpec.defaultPinClipboard,
                     ShortcutSpec.defaultQuickOCR]
        if fixed.contains(where: { $0.conflicts(with: spec) }) { return .duplicateFixed }
        return .ok
    }
}
