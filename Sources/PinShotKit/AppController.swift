import AppKit
import UniformTypeIdentifiers

@MainActor
package final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let keys = HotKeys.shared
    private let pins = PinCollection()
    private var editors: [EditorWindow] = []
    private var statusItem: NSStatusItem?
    private var overlay: CapturePanel?
    private var capturing = false
    private lazy var settings = SettingsWindow(login: .system())

    package override init() { super.init() }

    package func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let symbol = NSImage(systemSymbolName: "pin.square", accessibilityDescription: "PinShot")
        if let symbol {
            symbol.isTemplate = true
            status.button?.image = symbol.withSymbolConfiguration(.init(pointSize: 16, weight: .medium)) ?? symbol
        } else {
            status.button?.title = "P"
        }
        status.button?.toolTip = "PinShot · 截图与贴图"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        status.menu = menu
        statusItem = status
        pins.onEdit = { [weak self] panel in
            self?.edit(panel.shot, pin: panel)
        }
        keys.start { [weak self] command in self?.perform(command) }
        menuNeedsUpdate(menu)
    }

    package func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    package func applicationDidChangeScreenParameters(_ notification: Notification) {
        overlay?.cancelOperation(nil)
        pins.recoverOffscreenPins()
    }

    package func applicationDidBecomeActive(_ notification: Notification) {
        keys.recheckConflicts()
    }

    package func applicationWillTerminate(_ notification: Notification) {
        keys.stop()
    }

    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ImageActions.shouldTerminate()
    }

    package func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String, _ action: Selector, command: Command? = nil,
                 enabled: Bool = true) {
            let shortcut = command.flatMap { keys.unavailable.contains($0) ? nil : keys.shortcuts[$0] }
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: shortcut?.equivalent ?? "")
            item.keyEquivalentModifierMask = shortcut?.flags ?? []
            item.target = self
            item.isEnabled = enabled
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        let available = !capturing && overlay == nil && NSApp.modalWindow == nil
        let count = pins.panels.count
        menu.addItem(.sectionHeader(title: "PinShot"))
        add("区域截图", "viewfinder", #selector(capture), command: .capture, enabled: available)
        add("剪贴板贴图", "pin", #selector(paste), command: .paste, enabled: available)
        add("打开图片编辑…", "square.and.pencil", #selector(openImage), enabled: available)
        menu.addItem(.separator())
        let toggleTitle = pins.hidden ? "显示全部贴图" : "隐藏全部贴图"
        let suffix = count == 0 ? "" : "（\(count)）"
        add(toggleTitle + suffix, pins.hidden ? "eye" : "eye.slash", #selector(toggle),
            command: .toggle, enabled: available && count > 0)
        add("关闭全部贴图…", "rectangle.stack.badge.minus", #selector(closeAll), enabled: available && count > 0)
        menu.addItem(.separator())
        if !keys.unavailable.isEmpty {
            add("快捷键注册失败，点击修改…", "exclamationmark.triangle", #selector(openSettings))
        }
        add("设置与使用帮助…", "gearshape", #selector(openSettings))
        add("退出 PinShot", "power", #selector(quit))
    }

    @objc private func capture() { perform(.capture, fromMenu: true) }
    @objc private func paste() { perform(.paste) }
    @objc private func toggle() { perform(.toggle) }
    @objc private func openSettings() {
        guard overlay == nil, !capturing else { return }
        settings.present()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openImage() {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic, .gif, .webP]
        panel.title = "选择图片"
        panel.prompt = "编辑"
        guard panel.runModal() == .OK, let url = panel.url, url.isFileURL else { return }
        Task {
            do {
                let shot = try await Task.detached(priority: .userInitiated) {
                    try Shot.decode(Data(contentsOf: url, options: .mappedIfSafe))
                }.value
                edit(shot)
            } catch { ImageActions.showError(error) }
        }
    }

    private func edit(_ shot: Shot, pin: PinPanel? = nil, sourceFrame: CGRect? = nil) {
        if let pin, let current = editors.first(where: { $0.originalPin === pin }) {
            current.present()
            return
        }
        let editor = EditorWindow(shot: shot, originalPin: pin) { [weak self, weak pin] result, visible in
            guard let self else { return }
            if let pin, pins.panels.contains(where: { $0 === pin }) {
                pin.replace(with: result, visible: visible)
            } else if let sourceFrame, NSScreen.screens.contains(where: { $0.frame.intersects(sourceFrame) }) {
                let frame = CGRect(x: sourceFrame.minX + visible.minX, y: sourceFrame.maxY - visible.maxY,
                                   width: result.size.width, height: result.size.height)
                pins.add(result, frame: frame)
            } else if let screen = NSScreen.atPointer {
                pins.add(result, frame: PinGeometry.fitted(result.size, near: NSEvent.mouseLocation, in: screen.visibleFrame))
            }
        }
        editor.onClose = { [weak self] closed in self?.editors.removeAll { $0 === closed } }
        editors.append(editor)
        editor.present()
    }

    @objc private func closeAll() {
        guard !pins.panels.isEmpty else { return }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "关闭全部 \(pins.panels.count) 张贴图？"
        alert.informativeText = "未保存的贴图将无法恢复。"
        alert.addButton(withTitle: "关闭全部")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { pins.closeAll() }
    }

    private func perform(_ command: Command, fromMenu: Bool = false) {
        guard overlay == nil, !capturing, NSApp.modalWindow == nil else { return }
        switch command {
        case .capture:
            guard let screen = NSScreen.atPointer else { return }
            capturing = true
            Feedback.capturing = true
            Task { [self] in
                defer {
                    capturing = false
                    Feedback.capturing = overlay != nil
                }
                // Let the menu disappear before freezing the display.
                if fromMenu { try? await Task.sleep(for: .milliseconds(160)) }
                guard ScreenAccess.ensure() else { return }
                do {
                    let shot = try await ScreenSource.snapshot(of: screen)
                    let frame = screen.frame
                    let panel = CapturePanel(shot: shot, frame: frame) { [weak self] action, rect in
                        self?.finish(action, rect: rect, shot: shot, frame: frame)
                    }
                    overlay = panel
                    panel.makeKeyAndOrderFront(nil)
                } catch { ImageActions.showError(error) }
            }
        case .paste:
            guard let screen = NSScreen.atPointer else { return }
            let location = NSEvent.mouseLocation
            capturing = true
            Task {
                defer { capturing = false }
                do {
                    let shot = try await ImageActions.paste()
                    let frame = PinGeometry.fitted(shot.size, near: location, in: screen.visibleFrame)
                    pins.add(shot, frame: frame)
                } catch ShotError.clipboardEmpty {
                    Feedback.show("请先复制一张图片", symbol: "photo")
                } catch { ImageActions.showError(error) }
            }
        case .toggle:
            pins.toggle()
        }
    }

    private func finish(_ action: CaptureAction, rect: CGRect?, shot: Shot, frame: CGRect) {
        overlay?.close()
        overlay = nil
        Feedback.capturing = false
        guard let rect, action != .cancel else { return }
        capturing = true
        Task {
            defer { capturing = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) { try shot.cropped(to: rect) }.value
                switch action {
                case .copy: ImageActions.copy(result)
                case .save: Task { ImageActions.save(result) }
                case .pin, .edit:
                    let geometry = CaptureGeometry(screen: frame, pixels: CGSize(width: shot.image.width, height: shot.image.height))
                    let position = geometry.pinFrame(rect)
                    if action == .edit { edit(result, sourceFrame: position) }
                    else { pins.add(result, frame: position) }
                case .cancel: break
                }
            } catch { ImageActions.showError(error) }
        }
    }
}
