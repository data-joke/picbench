import AppKit
import Carbon.HIToolbox
import PicCore
import os

private let hotKeyLogger = Logger(subsystem: "cn.datajoke.PicBench", category: "hotkey")

// MARK: - 注册状态（设置页可见）

enum HotKeyStatus: Equatable {
    case registered
    case conflict(OSStatus)
    case failed(OSStatus)
    case handlerFailed(OSStatus)
    case suspended

    var isOK: Bool {
        if case .registered = self { return true }
        return false
    }

    var displayMessage: String {
        switch self {
        case .registered:
            return L10n.t("已生效，应用在后台时也可用")
        case .conflict:
            return L10n.t("该快捷键已被其他应用独占，请换一个组合")
        case .failed(let code):
            return L10n.t("注册失败（状态码 %d）", Int(code))
        case .handlerFailed(let code):
            return L10n.t("内部事件处理器安装失败（状态码 %d），请重启应用", Int(code))
        case .suspended:
            return L10n.t("录制中，快捷键已暂停")
        }
    }
}

// MARK: - 系统级全局快捷键

/// 系统级全局快捷键（Carbon RegisterEventHotKey，无需辅助功能权限）。
/// 应用运行期间生效，即使主窗口不在前台。
///
/// 关键点：使用 `kEventHotKeyExclusive` 独占注册。
/// Carbon 语义是「独占注册会压制同一组合的非独占注册者」；反过来，如果别的进程
/// 已经独占注册了同一组合，非独占注册虽然返回 noErr，却永远收不到按键事件——
/// 这正是此前“菜单能截图、快捷键无反应”的静默失效原因。
final class GlobalHotKeys {
    static let shared = GlobalHotKeys()

    private enum ActionID: UInt32 {
        case capture = 1
        case gif = 2
        case delayedCapture = 3
        case scroll = 4
        case pinClipboard = 5
        case quickOCR = 6

        var name: String {
            switch self {
            case .capture: return "capture"
            case .gif: return "gif"
            case .delayedCapture: return "delayedCapture"
            case .scroll: return "scroll"
            case .pinClipboard: return "pinClipboard"
            case .quickOCR: return "quickOCR"
            }
        }
    }

    private var refs: [ActionID: EventHotKeyRef] = [:]
    private var handlerRef: EventHandlerRef?
    private var handlerStatus: OSStatus = noErr
    private(set) var isRecording = false
    private var currentCapture: ShortcutSpec = .defaultCapture
    /// 截图快捷键最近一次注册结果（设置页展示）
    private(set) var captureStatus: HotKeyStatus = .suspended
    /// 固定全局快捷键的注册结果（此前直接丢弃，冲突静默）
    private(set) var actionStatuses: [String: HotKeyStatus] = [:]

    /// 设置页展示用：固定快捷键 + 当前状态
    var fixedStatuses: [(name: String, spec: ShortcutSpec, status: HotKeyStatus)] {
        [
            (L10n.t("截屏识别文字"), .defaultQuickOCR, actionStatuses["quickOCR"] ?? .suspended),
            (L10n.t("GIF 录制"), .defaultGIF, actionStatuses["gif"] ?? .suspended),
            (L10n.t("滚动长截图"), .defaultScroll, actionStatuses["scroll"] ?? .suspended),
            (L10n.t("延时截图"), .defaultDelayedCapture, actionStatuses["delayedCapture"] ?? .suspended),
            (L10n.t("贴图剪贴板"), .defaultPinClipboard, actionStatuses["pinClipboard"] ?? .suspended),
        ]
    }

    /// 'PWBK'
    private static let signature: OSType = 0x5057424B

    // MARK: 生命周期

    /// 应用启动时调用一次：安装 Carbon 事件处理器并注册全部全局快捷键。
    func start(capture: ShortcutSpec) {
        installHandlerIfNeeded()
        registerAll(capture: capture)
    }

    /// 只安装一次；失败时保留 `handlerStatus` 供设置页展示。
    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event,
                                           EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID),
                                           nil,
                                           MemoryLayout<EventHotKeyID>.size,
                                           nil,
                                           &hotKeyID)
            if status == noErr {
                DispatchQueue.main.async {
                    Task { @MainActor in
                        GlobalHotKeys.shared.handle(id: hotKeyID.id)
                    }
                }
            }
            return noErr
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), callback, 1,
                                         &eventType, nil, &handlerRef)
        handlerStatus = status
        hotKeyLogger.notice("[PW-HotKey] InstallEventHandler status=\(status, privacy: .public)")
    }

    /// handler 是否可用；必要时尝试补装一次（不会递归）。
    private func canRegister() -> Bool {
        installHandlerIfNeeded()
        return handlerRef != nil && handlerStatus == noErr
    }

    /// 设置页修改截图快捷键（非录制态）：先注册新组合，成功后再注销旧组合。
    @discardableResult
    func updateCapture(_ spec: ShortcutSpec) -> HotKeyStatus {
        if isRecording {
            currentCapture = spec
            captureStatus = .suspended
            return .suspended
        }
        if currentCapture == spec, refs[.capture] != nil {
            return captureStatus
        }
        guard canRegister() else {
            captureStatus = .handlerFailed(handlerStatus)
            return captureStatus
        }
        let (status, newRef) = registerOnce(.capture, spec: spec)
        guard status.isOK, let newRef else {
            // 新组合注册失败：旧组合仍然有效，状态保持“已生效”；
            // 失败详情由调用方（设置页）即时展示。
            captureStatus = refs[.capture] != nil ? .registered : status
            return status
        }
        if let oldRef = refs[.capture] {
            UnregisterEventHotKey(oldRef)
        }
        refs[.capture] = newRef
        currentCapture = spec
        captureStatus = .registered
        hotKeyLogger.notice("[PW-HotKey] capture updated to \(spec.displayString, privacy: .public)")
        return .registered
    }

    /// 进入快捷键录制：暂停全部全局热键，避免录制时按到旧组合触发动作。
    func beginRecording() {
        isRecording = true
        unregisterAll()
        captureStatus = .suspended
        hotKeyLogger.notice("[PW-HotKey] recording started; all hotkeys suspended")
    }

    /// 结束录制并注册：截图用 `capture`，其余固定组合照常恢复。
    @discardableResult
    func endRecording(capture: ShortcutSpec) -> HotKeyStatus {
        isRecording = false
        registerAll(capture: capture)
        let statusText = String(describing: captureStatus)
        hotKeyLogger.notice("[PW-HotKey] recording ended; capture => \(capture.displayString, privacy: .public), status=\(statusText, privacy: .public)")
        return captureStatus
    }

    // MARK: 注册

    private func registerAll(capture: ShortcutSpec) {
        unregisterAll()
        currentCapture = capture
        guard canRegister() else {
            captureStatus = .handlerFailed(handlerStatus)
            return
        }

        let (status, ref) = registerOnce(.capture, spec: capture)
        if let ref { refs[.capture] = ref }
        captureStatus = status

        _ = registerOnceFixed(.gif, spec: .defaultGIF)
        _ = registerOnceFixed(.delayedCapture, spec: .defaultDelayedCapture)
        _ = registerOnceFixed(.scroll, spec: .defaultScroll)
        _ = registerOnceFixed(.pinClipboard, spec: .defaultPinClipboard)
        _ = registerOnceFixed(.quickOCR, spec: .defaultQuickOCR)
    }

    @discardableResult
    private func registerOnceFixed(_ action: ActionID, spec: ShortcutSpec) -> HotKeyStatus {
        let (status, ref) = registerOnce(action, spec: spec)
        if let ref { refs[action] = ref }
        actionStatuses[action.name] = status
        return status
    }

    private func registerOnce(_ action: ActionID,
                              spec: ShortcutSpec) -> (HotKeyStatus, EventHotKeyRef?) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: action.rawValue)
        let status = RegisterEventHotKey(UInt32(spec.keyCode),
                                         spec.carbonModifiers,
                                         hotKeyID,
                                         GetApplicationEventTarget(),
                                         UInt32(kEventHotKeyExclusive),
                                         &ref)
        hotKeyLogger.notice("[PW-HotKey] register \(action.name, privacy: .public) \(spec.displayString, privacy: .public) status=\(status, privacy: .public)")

        if status == noErr, let ref {
            return (.registered, ref)
        }
        if status == OSStatus(eventHotKeyExistsErr) {
            return (.conflict(status), nil)
        }
        return (.failed(status), nil)
    }

    private func unregisterAll() {
        for (_, ref) in refs {
            UnregisterEventHotKey(ref)
        }
        refs.removeAll()
        for key in actionStatuses.keys { actionStatuses[key] = .suspended }
    }

    // MARK: 触发

    @MainActor
    private func handle(id: UInt32) {
        guard let action = ActionID(rawValue: id) else { return }
        hotKeyLogger.notice("[PW-HotKey] fired \(action.name, privacy: .public)")
        // 快速截屏识字需先记录真实原前台应用，由 CaptureOverlayController.begin 负责激活遮罩
        if action == .quickOCR {
            AppModel.shared.captureScreenOCR()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        switch action {
        case .capture:
            AppModel.shared.captureScreenArea()
        case .gif:
            AppModel.shared.startGifSelection()
        case .delayedCapture:
            AppModel.shared.captureScreenArea(delay: TimeInterval(AppModel.shared.snapshot.captureDelay))
        case .scroll:
            AppModel.shared.captureScrollArea()
        case .pinClipboard:
            AppModel.shared.pinClipboard()
        case .quickOCR:
            break
        }
    }

    deinit {
        unregisterAll()
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
