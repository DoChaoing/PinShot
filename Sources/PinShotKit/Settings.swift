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
        alert.informativeText = "请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 PinShot，然后退出并重新打开应用。\n\nPinShot 只在你触发截图时读取鼠标所在的屏幕，不录音。剪贴板贴图无需此权限。"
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

    package init(login: LoginItem) {
        self.login = login
        let view = NSHostingView(rootView: SettingsView(keys: HotKeys.shared, login: login))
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
    @Environment(\.colorScheme) private var appearance
    private var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0" }
    private var surface: Color { appearance == .dark ? .white.opacity(0.055) : .white.opacity(0.94) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 62, height: 62)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("PinShot").font(.system(size: 24, weight: .bold, design: .rounded))
                        Text(version).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    }
                    Text("本地截图与贴图").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    keys.cancelRecording()
                    ScreenAccess.ensure(showSuccess: true)
                } label: {
                    Label("录屏权限…", systemImage: "lock.shield")
                        .padding(.horizontal, 4).padding(.vertical, 3)
                }
                .help("检查或申请截图所需的录屏权限")
            }
            .padding(.leading, -6)

            LoginItemRow(login: login, endRecording: keys.cancelRecording)
                .background(surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.08), lineWidth: 0.7))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("全局快捷键").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button { keys.apply(Shortcut.defaults) } label: {
                        Label("恢复默认", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.link).font(.system(size: 12))
                    .disabled(keys.shortcuts == Shortcut.defaults && keys.recording == nil)
                    .help("⌃⇧S 截图，⌃⇧V 贴图，⌃⇧H 隐藏或显示")
                }
                VStack(spacing: 0) {
                    ForEach(Command.allCases) { command in
                        if command != .capture { Divider().padding(.leading, 60) }
                        ShortcutRow(command: command, keys: keys)
                    }
                }
                .background(surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.08), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.035), radius: 4, y: 2)
                Group {
                    if let warning = keys.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if keys.recording != nil {
                        Text("按下新组合键，Esc 取消，⌫ 清除。").foregroundStyle(.tint)
                    } else {
                        Text("点击按键即可修改。⌃ 是 Control，⇧ 是 Shift。")
                    }
                }
                .font(.system(size: 12)).foregroundStyle(.secondary).frame(minHeight: 17)
                .padding(.leading, 2)
            }

            HStack(alignment: .top, spacing: 22) {
                guide("框选后", [("复制", "回车"), ("编辑图片", "⌘ E"), ("置顶贴图", "⌘ T"), ("保存 PNG", "⌘ S")])
                Divider()
                guide("操作贴图", [("缩放", "滚动或捏合"), ("不透明度", "⌥ + 滚动"), ("编辑与保存", "右键"), ("关闭", "双击")])
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 2)
            .padding(.top, 4)
            Divider()
            Label("仅在操作时读取屏幕或剪贴板，不保留历史记录。", systemImage: "lock")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 26)
        .padding(.top, 2)
        .padding(.bottom, 20)
        .frame(width: 524, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func guide(_ title: String, _ entries: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.system(size: 14, weight: .semibold)).padding(.bottom, 2)
            ForEach(entries.indices, id: \.self) { i in
                HStack {
                    Text(entries[i].0).foregroundStyle(.secondary)
                    Spacer()
                    Text(entries[i].1).fontWeight(.medium)
                }
                .font(.system(size: 12))
            }
        }
        .frame(maxWidth: .infinity)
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
                Text(command.title).font(.system(size: 13, weight: .medium))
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
            .frame(height: 56)
            .background(tint.opacity(listening ? 0.12 : hover.active ? 0.06 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hover.active = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover.active)
        .accessibilityLabel("修改\(command.title)快捷键")
        .accessibilityValue(keys.shortcuts[command]?.label ?? "未设置")
        .help("点击后录制快捷键，Esc 取消，⌫ 清除")
    }
}
