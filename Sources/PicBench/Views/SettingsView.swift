import SwiftUI
import PicCore

/// 设置窗口
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @State private var shortcutMessage: String?
    @State private var shortcutMessageIsError = false
    @State private var isRecordingShortcut = false

    var body: some View {
        TabView {
            Form {
                Picker(L10n.t("交互预设"), selection: binding(\.preset)) {
                    ForEach(InteractionPreset.allCases, id: \.rawValue) { p in
                        Text(L10n.t(p.displayName)).tag(p)
                    }
                }
                Text(model.snapshot.preset.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle(L10n.t("平移惯性（松手滑动）"), isOn: binding(\.inertiaPanning))
                Toggle(L10n.t("重启后恢复贴图"), isOn: binding(\.restorePinsOnLaunch))
                Toggle(L10n.t("开机自动启动"), isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }))
                Picker(L10n.t("双击行为"), selection: binding(\.doubleClick)) {
                    ForEach(DoubleClickAction.allCases, id: \.rawValue) { a in
                        Text(L10n.t(a.displayName)).tag(a)
                    }
                }
                Picker(L10n.t("窗口策略"), selection: binding(\.windowPolicy)) {
                    ForEach(WindowPolicy.allCases, id: \.rawValue) { w in
                        Text(L10n.t(w.displayName)).tag(w)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L10n.t("交互"), systemImage: "hand.point.up.left") }
            .padding()

            Form {
                Picker(L10n.t("排序"), selection: binding(\.sortKey)) {
                    ForEach(SortKey.allCases, id: \.rawValue) { k in
                        Text(L10n.t(k.displayName)).tag(k)
                    }
                }
                Toggle(L10n.t("升序"), isOn: binding(\.sortAscending))
                Toggle(L10n.t("穿透子文件夹"), isOn: binding(\.includeSubfolders))
                Toggle(L10n.t("显示缩略图条"), isOn: binding(\.showThumbnails))
                Picker(L10n.t("幻灯片间隔"), selection: binding(\.slideshowInterval)) {
                    ForEach(SlideshowInterval.allCases, id: \.rawValue) { i in
                        Text(L10n.t(i.displayName)).tag(i)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L10n.t("浏览"), systemImage: "rectangle.stack") }
            .padding()

            Form {
                Picker(L10n.t("外观"), selection: binding(\.theme)) {
                    ForEach(ThemeMode.allCases, id: \.rawValue) { t in
                        Text(L10n.t(t.displayName)).tag(t)
                    }
                }
                Picker(L10n.t("界面语言"), selection: Binding(
                    get: { model.snapshot.appLanguage },
                    set: { model.setAppLanguage($0) }
                )) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(L10n.t(language.displayName)).tag(language)
                    }
                }
                Text(L10n.t("核心界面立即切换；系统菜单重启后生效"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker(L10n.t("截图默认动作（双击选区 / ⏎ / 完成）"), selection: binding(\.captureDefaultAction)) {
                    ForEach(CaptureAction.allCases, id: \.rawValue) { a in
                        Text(L10n.t(a.rawValue)).tag(a)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L10n.t("外观"), systemImage: "paintbrush") }
            .padding()

            Form {
                HStack {
                    Label(model.screenRecordingAuthorized
                          ? L10n.t("屏幕录制权限：已授权") : L10n.t("屏幕录制权限：未授权"),
                          systemImage: model.screenRecordingAuthorized ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.screenRecordingAuthorized ? Color.secondary : Color.orange)
                    Spacer()
                    Button(L10n.t("打开系统设置")) { ScreenRecordingPermissionController.shared.openSystemSettings() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    // 从系统设置切回来时刷新状态
                    model.screenRecordingAuthorized = CGPreflightScreenCaptureAccess()
                }
                Toggle(L10n.t("截图后显示快速访问浮层"), isOn: binding(\.showQuickAccess))
                Picker(L10n.t("快速访问停留"), selection: binding(\.quickAccessDuration)) {
                    Text(L10n.t("2 秒")).tag(2.0)
                    Text(L10n.t("4 秒")).tag(4.0)
                    Text(L10n.t("6 秒")).tag(6.0)
                    Text(L10n.t("10 秒")).tag(10.0)
                }
                Picker(L10n.t("延时截图"), selection: binding(\.captureDelay)) {
                    Text(L10n.t("不延时")).tag(0)
                    Text(L10n.t("3 秒")).tag(3)
                    Text(L10n.t("5 秒")).tag(5)
                    Text(L10n.t("10 秒")).tag(10)
                }
                Toggle(L10n.t("截图包含鼠标指针"), isOn: binding(\.showCursorInCaptures))
                Picker(L10n.t("GIF 录制帧率"), selection: binding(\.gifFrameRate)) {
                    ForEach(GifFrameRate.allCases, id: \.rawValue) { rate in
                        Text(L10n.t(rate.displayName)).tag(rate)
                    }
                }
                Picker(L10n.t("GIF 最大宽度"), selection: binding(\.gifMaxWidth)) {
                    ForEach(GifMaxWidth.allCases, id: \.rawValue) { width in
                        Text(L10n.t(width.displayName)).tag(width)
                    }
                }
                Text(L10n.t("帧率 / 宽度越大，GIF 文件越大；小选区按原生尺寸录制，不会放大。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker(L10n.t("OCR 语言"), selection: binding(\.ocrLanguage)) {
                    ForEach(OCRLanguage.allCases, id: \.self) { lang in
                        Text(L10n.t(lang.displayName)).tag(lang)
                    }
                }
                Toggle(L10n.t("OCR 识别后自动复制"), isOn: binding(\.ocrAutoCopy))
                Text(L10n.t("快速访问只保留当前一次截图结果，不写入历史。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .tabItem { Label(L10n.t("截图"), systemImage: "camera.viewfinder") }
            .padding()

            Form {
                HStack {
                    Text(L10n.t("屏幕截图快捷键"))
                    Spacer()
                    ShortcutRecorderView(
                        spec: model.snapshot.captureShortcut,
                        onStart: {
                            isRecordingShortcut = true
                            shortcutMessage = nil
                            GlobalHotKeys.shared.beginRecording()
                        },
                        onCommit: { spec in
                            let message = commitShortcut(spec)
                            if message == nil { isRecordingShortcut = false }
                            return message
                        },
                        onCancel: {
                            isRecordingShortcut = false
                            _ = GlobalHotKeys.shared.endRecording(capture: model.snapshot.captureShortcut)
                            shortcutMessage = nil
                        }
                    )
                    .frame(width: 150, height: 28)

                    Button(L10n.t("恢复默认")) { resetShortcut() }
                        .controlSize(.small)
                        .disabled(isRecordingShortcut)
                }

                if let message = shortcutMessage {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(shortcutMessageIsError ? Color.red : Color.secondary)
                } else {
                    Text(GlobalHotKeys.shared.captureStatus.displayMessage)
                        .font(.caption)
                        .foregroundStyle(GlobalHotKeys.shared.captureStatus.isOK
                                         ? Color.secondary : Color.red)
                }

                Text(L10n.t("点击后按下新的组合键，需包含 ⌘ / ⌃ / ⌥；Esc 取消"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(GlobalHotKeys.shared.fixedStatuses.enumerated()), id: \.offset) { _, item in
                    HStack {
                        Text(L10n.t(item.name)).font(.caption)
                        Spacer()
                        Text(item.spec.displayString).font(.caption.monospaced())
                        Text(item.status.isOK ? L10n.t("已生效") : item.status.displayMessage)
                            .font(.caption)
                            .foregroundStyle(item.status.isOK ? Color.secondary : Color.red)
                    }
                }
            }
            .formStyle(.grouped)
            .tabItem { Label(L10n.t("快捷键"), systemImage: "keyboard") }
            .padding()
        }
        .frame(width: 480, height: 440)
    }

    // MARK: - 快捷键

    private func commitShortcut(_ spec: ShortcutSpec) -> String? {
        switch ShortcutValidation.check(spec) {
        case .ok:
            break
        case .missingModifier:
            return reportShortcutError(L10n.t("快捷键需包含 ⌘ / ⌃ / ⌥ 至少一个修饰键"))
        case .reservedSystem:
            return reportShortcutError(L10n.t("该组合是系统保留快捷键，请换一个"))
        case .duplicateFixed:
            return reportShortcutError(L10n.t("该组合已被 GIF / 长截图 / 延时截图 / 贴图剪贴板使用"))
        }

        let status = GlobalHotKeys.shared.endRecording(capture: spec)
        guard status.isOK else {
            // 注册失败：继续保持录制暂停态，等用户换一个组合或取消
            _ = GlobalHotKeys.shared.beginRecording()
            return reportShortcutError(status.displayMessage)
        }
        model.snapshot.captureShortcut = spec
        shortcutMessage = L10n.t("已生效，应用在后台时也可用")
        shortcutMessageIsError = false
        return nil
    }

    private func resetShortcut() {
        if let error = model.setCaptureShortcut(.defaultCapture) {
            _ = reportShortcutError(L10n.t("恢复默认失败：%@（当前仍使用 %@）",
                                           error,
                                           model.snapshot.captureShortcut.displayString))
        } else {
            shortcutMessage = L10n.t("已恢复默认快捷键")
            shortcutMessageIsError = false
        }
    }

    @discardableResult
    private func reportShortcutError(_ message: String) -> String {
        shortcutMessage = message
        shortcutMessageIsError = true
        return message
    }

    /// 通用双向绑定（写穿到 UserDefaults）
    private func binding<T: Equatable>(_ keyPath: WritableKeyPath<SettingsSnapshot, T>) -> Binding<T> {
        Binding(
            get: { model.snapshot[keyPath: keyPath] },
            set: { model.snapshot[keyPath: keyPath] = $0 }
        )
    }
}

/// 首次启动引导：选择交互习惯
struct OnboardingView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)
            Text(L10n.t("欢迎使用 PicBench"))
                .font(.title2.bold())
            Text(L10n.t("先选择你的看图习惯（之后可在设置中随时更改）"))
                .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                ForEach(InteractionPreset.allCases, id: \.rawValue) { preset in
                    Button {
                        model.snapshot.preset = preset
                        finish()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.t(preset.displayName)).font(.headline)
                                Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: model.snapshot.preset == preset ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(.tint)
                        }
                        .padding(12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(model.snapshot.preset == preset ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(model.snapshot.preset == preset ? Color.accentColor : .clear, lineWidth: 1)
                    )
                }
            }
            .padding(.horizontal, 8)

            Button(L10n.t("跳过")) { finish() }
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 460, height: 420)
    }

    private func finish() {
        model.snapshot.onboardingDone = true
        model.showOnboarding = false
    }
}
