import AppKit
import SwiftUI

@MainActor
enum ScreenAccess {
    // Called only for an explicit screenshot or the permission button in Settings.
    @discardableResult static func ensure(showSuccess: Bool = false) -> Bool {
        if CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() {
            if showSuccess {
                let alert = NSAlert()
                alert.messageText = "已允许屏幕录制"
                alert.informativeText = "现在可以从菜单栏或使用快捷键截图。"
                alert.addButton(withTitle: "好")
                alert.runModal()
            }
            return true
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "截图需要屏幕录制权限"
        alert.informativeText = """
        请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 PinShot，然后退出并重新打开应用。

        如果升级后开关已打开却仍然提示，请移除列表中的旧条目，再用「＋」添加当前应用：
        \(Bundle.main.bundleURL.path)

        PinShot 只在你触发截图时读取屏幕，不录音。剪贴板贴图无需此权限。
        """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        return false
    }
}

@MainActor
package final class SettingsWindow: NSWindow {
    private let keys = HotKeys.shared
    private let login: LoginItem

    package init(login: LoginItem, history: ShotHistory, preferences: Bool = false) {
        self.login = login
        let view = NSHostingView(rootView: SettingsView(keys: HotKeys.shared, login: login, history: history,
                                                        preferences: preferences))
        super.init(contentRect: CGRect(origin: .zero, size: view.fittingSize),
                   styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        title = "PinShot 设置"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        contentView = view
        center()
    }

    package override func becomeKey() {
        super.becomeKey()
        login.refresh()
    }

    func present() {
        keys.recheckConflicts()
        NSApp.activate()
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
    }

    package override func resignKey() {
        super.resignKey()
        keys.cancelRecording()
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if keys.recording != nil {
            keys.record(event)
            return true
        }
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "w" {
            close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    package override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, keys.recording != nil {
            keys.record(event)
        } else {
            super.sendEvent(event)
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var keys: HotKeys
    let login: LoginItem
    @ObservedObject var history: ShotHistory
    @AppStorage("swipeToCapture") private var swipe = true
    @AppStorage(PinCollection.alwaysOnTopKey) private var alwaysOnTop = true
    @StateObject private var page: SettingsPage
    @Environment(\.colorScheme) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.6.6" }

    init(keys: HotKeys, login: LoginItem, history: ShotHistory, preferences: Bool = false) {
        _keys = ObservedObject(wrappedValue: keys)
        self.login = login
        _history = ObservedObject(wrappedValue: history)
        _page = StateObject(wrappedValue: SettingsPage(preferences: preferences))
    }
    private var backdrop: Color {
        appearance == .dark ? Color(red: 0.105, green: 0.115, blue: 0.145) : Color(red: 0.949, green: 0.958, blue: 0.976)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("PinShot").font(.system(size: 25, weight: .bold, design: .rounded))
                        Text("v\(version)").font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.blue).padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.blue.opacity(0.1), in: Capsule())
                    }
                    Text("截图  ·  标注  ·  贴图").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    keys.cancelRecording()
                    ScreenAccess.ensure(showSuccess: true)
                } label: {
                    Label("录屏权限…", systemImage: "lock.shield")
                        .font(.system(size: 12, weight: .medium)).padding(.horizontal, 3)
                }
                .controlSize(.large)
                .help("检查或申请截图所需的录屏权限")
            }
            .padding(.leading, -6)

            Picker("设置页面", selection: $page.preferences) {
                Text("快捷操作").tag(false)
                Text("偏好与隐私").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.large)
            .onChange(of: page.preferences) { keys.cancelRecording() }

            Group {
                if page.preferences {
                    preferences.transition(.opacity)
                } else {
                    shortcuts.transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: page.preferences)
            Spacer(minLength: 0)
            Label(history.enabled ? "最近 10 张仅保存在本机，不监听剪贴板" : "最近贴图已关闭，不监听剪贴板", systemImage: "lock")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24)
        .padding(.top, 5)
        .padding(.bottom, 17)
        .frame(width: 550, height: 652, alignment: .topLeading)
        .background(alignment: .top) {
            LinearGradient(colors: [.blue.opacity(0.12), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 225)
        }
        .background(backdrop)
    }

    @ViewBuilder private var shortcuts: some View {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    heading("全局快捷键", symbol: "keyboard", tint: .blue)
                    Spacer()
                    Menu {
                        Button("默认 · ⌘1 / ⌘2 / ⇧⌘X") { keys.apply(Shortcut.defaults) }
                        Button("字母 · ⌥⇧ A / S / D") { keys.apply(Shortcut.homeRow) }
                        Button("单手 · ⇧⌘ 1 / 2 / X") { keys.apply(Shortcut.shifted) }
                    } label: {
                        Text(keys.shortcuts == Shortcut.defaults ? "默认方案" : keys.shortcuts == Shortcut.homeRow ? "字母方案" :
                             keys.shortcuts == Shortcut.shifted ? "单手方案" : "自定义")
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 3)
                card {
                    VStack(spacing: 0) {
                        ForEach(Command.allCases.filter { $0 != .history || keys.shortcuts[$0] != nil }) { command in
                            if command != .capture { Divider().padding(.leading, 60) }
                            ShortcutRow(command: command, keys: keys)
                        }
                    }
                }
                Group {
                    if let warning = keys.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if keys.recording != nil {
                        Text("按下新组合键，Esc 取消，⌫ 清除。").foregroundStyle(.tint)
                    } else {
                        Text(keys.shortcuts == Shortcut.defaults ? "轻按 ⌘2 贴剪贴板图片。没有图片时贴出最近一张，Esc 取消。可切换字母方案。" :
                              keys.shortcuts == Shortcut.homeRow ? "按住 ⌥⇧，用 A 截图、S 贴图、D 批量显隐。连按 S 切换图片。" :
                              "点按一行即可修改。⌘ Command    ⇧ Shift    ⌥ Option    ⌃ Control")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(minHeight: 17)
                .padding(.leading, 2)
            }

            HStack(alignment: .top, spacing: 12) {
                guide("截图标注", symbol: "pencil.tip", tint: .blue,
                      [("全选屏幕", "⌘A"), ("箭头 / 矩形 / 文字", "A / R / T"), ("调整选区", "V"), ("显隐工具栏", "Tab"),
                       ("撤销 / 重做", "⌘Z / ⇧⌘Z"), ("复制 / 贴图", "回车 / 空格")])
                guide("操作贴图", symbol: "pin.fill", tint: .teal,
                      [("始终置顶", "右键切换"), ("缩放", "滚动或捏合"), ("不透明度", "⌥ + 滚动"),
                       ("原位标注", "悬停 / ⌘E"), ("完成 / 取消", "回车 / Esc"), ("关闭贴图", "双击")])
            }
    }

    @ViewBuilder private var preferences: some View {
        card {
            VStack(spacing: 0) {
                LoginItemRow(login: login, endRecording: keys.cancelRecording)
                Divider().padding(.leading, 60)
                option("新贴图默认置顶", detail: "关闭后新贴图可被其他窗口遮挡，右键贴图可单独切换", icon: "pin.fill",
                       tint: .orange, binding: $alwaysOnTop)
                Divider().padding(.leading, 60)
                option("双指下滑截图", detail: "将指针放在菜单栏图钉上，双指向下滑动", icon: "hand.draw.fill",
                       tint: .blue, binding: $swipe)
            }
        }
        card {
            VStack(spacing: 0) {
                option("保留最近 10 张贴图", detail: "截图或贴图完成后保存到本机，重启后仍可选择", icon: "photo.stack.fill",
                       tint: .teal, binding: Binding(get: { history.enabled }, set: { value in
                    if value || confirmClear(disabling: true) { history.setEnabled(value) }
                }))
                Divider().padding(.leading, 60)
                HStack {
                    Text("本机记录  \(history.entries.count) / 10").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("清空记录…") { if confirmClear(disabling: false) { history.clear() } }
                        .disabled(history.entries.isEmpty && !history.busy)
                }
                .padding(.leading, 60).padding(.trailing, 17).frame(height: 44)
                if let failure = history.failure {
                    Text(failure).font(.caption).foregroundStyle(.orange).lineLimit(1).help(failure)
                        .padding(.horizontal, 17).padding(.bottom, 6)
                }
            }
        }
        guide("触控板操作", symbol: "hand.tap", tint: .indigo,
              [("菜单栏图钉上双指下滑", "区域截图"), ("贴图上双指轻点两下", "原位标注"),
               ("贴图上双指捏合", "缩放"), ("按住 ⌥ 双指滚动", "调整不透明度")])
    }

    private func option(_ title: String, detail: String, icon: String, tint: Color, binding: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30).background(tint.gradient, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle(title, isOn: binding).labelsHidden().toggleStyle(.switch)
        }
        .padding(.horizontal, 17).frame(height: 56)
    }

    private func confirmClear(disabling: Bool) -> Bool {
        if history.entries.isEmpty && !history.busy { return true }
        let alert = NSAlert()
        alert.messageText = disabling ? "关闭并清空最近贴图？" : "清空最近贴图？"
        alert.informativeText = "会删除本机的历史记录。已打开的贴图和另存的图片不受影响。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: disabling ? "关闭并清空" : "清空记录").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return content()
            .background(Color.white.opacity(appearance == .dark ? 0.065 : 0.94), in: shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.075), lineWidth: 0.8))
            .shadow(color: .black.opacity(appearance == .dark ? 0.11 : 0.045), radius: 6, y: 2)
    }

    private func heading(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(title)
        }
        .font(.system(size: 14, weight: .semibold))
    }

    private func guide(_ title: String, symbol: String, tint: Color, _ entries: [(String, String)]) -> some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                heading(title, symbol: symbol, tint: tint).padding(.bottom, 4)
                ForEach(entries.indices, id: \.self) { i in
                    HStack {
                        Text(entries[i].0).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(entries[i].1).fontWeight(.medium)
                    }
                    .font(.system(size: 12))
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
        }
    }
}

private final class SettingsPage: ObservableObject {
    @Published var preferences: Bool

    init(preferences: Bool) {
        self.preferences = preferences
    }
}

final class HoverState: ObservableObject {
    @Published var active = false
}

private struct ShortcutRow: View {
    let command: Command
    @ObservedObject var keys: HotKeys
    @StateObject private var hover = HoverState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var appearance
    private var listening: Bool { keys.recording == command }
    private var tint: Color {
        switch command {
        case .capture: .blue
        case .paste: .teal
        case .history: .orange
        case .toggle: .indigo
        }
    }

    var body: some View {
        Button { keys.beginRecording(command) } label: {
            HStack(spacing: 12) {
                Image(systemName: command.icon)
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(command.title).font(.system(size: 13, weight: .medium))
                    if command == .paste, let binding = keys.shortcuts[command], !binding.flags.isEmpty {
                        Text("按住 \(binding.keycaps.dropLast().joined())，连按 \(binding.keycaps.last ?? binding.label) 切换，松开贴图")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 2)
                if keys.unavailable.contains(command) && !listening {
                    Text(keys.isSystemKey(command) ? "系统占用" : "注册失败").font(.caption).foregroundStyle(.orange)
                }
                if listening {
                    Text("请按组合键…").foregroundStyle(.tint).fontWeight(.medium)
                } else if let binding = keys.shortcuts[command] {
                    HStack(spacing: 5) {
                        ForEach(binding.keycaps, id: \.self) { part in
                            Text(part).font(.system(size: 13, weight: .medium, design: .rounded))
                                .padding(.horizontal, 4)
                                .frame(minWidth: 27, minHeight: 25)
                                .background(.primary.opacity(appearance == .dark ? 0.09 : 0.035),
                                            in: RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(.primary.opacity(0.13), lineWidth: 0.7))
                        }
                    }
                } else {
                    Text("设置快捷键").foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 17)
            .frame(height: 49)
            .background(tint.opacity(listening ? 0.12 : hover.active ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hover.active = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover.active)
        .accessibilityLabel("修改\(command.title)快捷键")
        .accessibilityValue(keys.shortcuts[command]?.label ?? "未设置")
        .help(command == .paste ? "点击后录制快捷键，Esc 取消，⌫ 清除。从菜单栏打开最近贴图可停留预览。" :
              "点击后录制快捷键，Esc 取消，⌫ 清除")
    }
}
