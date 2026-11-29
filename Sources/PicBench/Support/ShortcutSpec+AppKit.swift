import AppKit
import Carbon.HIToolbox
import PicCore
import SwiftUI

// MARK: - 纯数据快捷键 ⇄ AppKit / Carbon / SwiftUI

extension ShortcutSpec {

    /// Carbon `RegisterEventHotKey` 使用的修饰键位掩码（与 NSEvent 的 rawValue 不同）。
    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if modifiers.contains(.command) { value |= UInt32(cmdKey) }
        if modifiers.contains(.shift)   { value |= UInt32(shiftKey) }
        if modifiers.contains(.option)  { value |= UInt32(optionKey) }
        if modifiers.contains(.control) { value |= UInt32(controlKey) }
        return value
    }

    /// SwiftUI 菜单 `.keyboardShortcut` 使用。
    var swiftUIModifiers: SwiftUI.EventModifiers {
        var value: SwiftUI.EventModifiers = []
        if modifiers.contains(.command) { value.insert(.command) }
        if modifiers.contains(.shift)   { value.insert(.shift) }
        if modifiers.contains(.option)  { value.insert(.option) }
        if modifiers.contains(.control) { value.insert(.control) }
        return value
    }

    /// 能映射成 SwiftUI 菜单快捷键时返回；功能键等无法表示的组合返回 nil
    /// （Carbon 全局热键仍然生效，只是菜单项不显示快捷键提示）。
    var keyEquivalent: KeyEquivalent? {
        switch Int(keyCode) {
        case 36: return .return
        case 48: return .tab
        case 49: return .space
        case 51: return .delete
        case 53: return .escape
        case 115: return .home
        case 116: return .pageUp
        case 117: return .deleteForward
        case 119: return .end
        case 121: return .pageDown
        case 123: return .leftArrow
        case 124: return .rightArrow
        case 125: return .downArrow
        case 126: return .upArrow
        default: break
        }
        // F1–F15 无法用 KeyEquivalent 表达；否则 "F1" 会退化成字符 "F"
        guard !isFunctionKey else { return nil }
        guard let first = keyLabel.first else { return nil }
        return KeyEquivalent(Character(String(first).lowercased()))
    }

    /// 键盘事件 → 快捷键描述。`event.keyCode` 与 Carbon 虚拟键码一致。
    static func from(event: NSEvent) -> ShortcutSpec {
        var modifiers: Modifier = []
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.shift)   { modifiers.insert(.shift) }
        if flags.contains(.option)  { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        return ShortcutSpec(keyCode: event.keyCode,
                            modifiers: modifiers,
                            keyLabel: ShortcutKeyNames.label(for: event.keyCode))
    }
}

// MARK: - 虚拟键码 → 显示键名（ANSI，避免 Shift 把 "1" 变成 "!"）

enum ShortcutKeyNames {

    private static let names: [Int: String] = [
        // 字母
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
        31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 45: "N", 46: "M",
        // 数字与符号
        18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 33: "[", 39: "'", 41: ";",
        42: "\\", 43: ",", 44: "/", 47: ".", 50: "`",
        // 特殊键
        36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Esc",
        115: "Home", 116: "PageUp", 117: "ForwardDelete", 119: "End", 121: "PageDown",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        // 功能键
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        105: "F13", 107: "F14", 113: "F15"
    ]

    static func label(for keyCode: UInt16) -> String {
        names[Int(keyCode)] ?? "Key\(keyCode)"
    }
}
