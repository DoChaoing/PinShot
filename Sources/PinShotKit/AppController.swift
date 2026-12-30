import AppKit
import UniformTypeIdentifiers

@MainActor
package final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let keys = HotKeys.shared
    private let pins: PinCollection
    private var editors: [EditorWindow] = []
    private var statusItem: NSStatusItem?
    private var overlay: CapturePanel?
    private var capturing = false
    private lazy var history = ShotHistory.application()
    private lazy var settings = SettingsWindow(login: .system(), history: history)
    private var swipe = StatusSwipe()
    private var monitor: Any?
    private var shelf: HistoryPanel?
    private var switcher: PasteSwitcher?
    private var pendingCopy: Task<Shot, Error>?
    private var updates: UpdateMonitor?
    private var restarting = false
    private var openingImages = 0
    private var trackingMenu = false

    package init(pins: PinCollection = PinCollection()) {
        self.pins = pins
        super.init()
    }

    package func applicationDidFinishLaunching(_ notification: Notification) {
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = status.button { StatusGlyph.configure(button) }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        status.menu = menu
        statusItem = status
        ImageActions.history = history
        UserDefaults.standard.register(defaults: ["swipeToCapture": true])
        // Only events delivered to PinShot. Do not observe gestures in other apps.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let button = self.statusItem?.button,
                  UserDefaults.standard.bool(forKey: "swipeToCapture") else { return event }
            let iconFrame = button.window?.convertToScreen(button.convert(button.bounds, to: nil))
            let over = event.window === button.window
                ? button.bounds.contains(button.convert(event.locationInWindow, from: nil))
                : (iconFrame?.contains(NSEvent.mouseLocation) ?? false)
            if self.swipe.accept(x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                 inverted: event.isDirectionInvertedFromDevice, phase: event.phase,
                                 precise: event.hasPreciseScrollingDeltas, momentum: !event.momentumPhase.isEmpty,
                                 overIcon: over) {
                self.perform(.capture)
                return nil
            }
            return event
        }
        pins.onChange = { [weak self] image in self?.history.remember(image) }
        pins.onEdit = { [weak self] panel in
            self?.edit(panel.shot, pin: panel)
        }
        startShortcuts()
        updates = UpdateMonitor()
        updates?.canRestart = { [weak self] in self?.readyForUpdate == true }
        updates?.restart = { [weak self] url in self?.restart(at: url) }
        menuNeedsUpdate(menu)
    }

    private func startShortcuts() {
        keys.start { [weak self] command in self?.perform(command) }
    }

    // Even hidden pins can be the only copy if history is off or was cleared.
    package var readyForUpdate: Bool {
        !restarting && !trackingMenu && !capturing && overlay == nil && pendingCopy == nil &&
        openingImages == 0 && switcher == nil && shelf?.isVisible != true && editors.isEmpty &&
        pins.panels.isEmpty && keys.recording == nil && NSApp.modalWindow == nil &&
        !NSApp.windows.contains { $0 is SettingsWindow && $0.isVisible } && !ImageActions.busy
    }

    private func restart(at url: URL) {
        guard readyForUpdate else { return }
        restarting = true
        keys.stop()
        statusItem?.button?.isEnabled = false
        Task {
            // A normal open would send a reopen event to this old process.
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            config.activates = false
            config.addsToRecentItems = false
            let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            if let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
               app.bundleURL?.standardizedFileURL == url, app.bundleIdentifier == Bundle.main.bundleIdentifier {
                for _ in 0..<100 where !app.isFinishedLaunching && !app.isTerminated {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if app.isFinishedLaunching && !app.isTerminated {
                    NSApp.terminate(nil)
                    return
                }
            }
            restarting = false
            statusItem?.button?.isEnabled = true
            startShortcuts()
            Feedback.show("新版启动失败，已保留当前版本", symbol: "exclamationmark.triangle")
        }
    }

    package func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // `brew upgrade && open ...` can reach the old process while the new
        // signature is being checked. Don't open a window that delays restart.
        if restarting || updates?.checking == true || updates?.pending == true { return false }
        openSettings()
        return true
    }

    package func applicationDidChangeScreenParameters(_ notification: Notification) {
        switcher?.cancelOperation(nil)
        overlay?.canvas.finish(.cancel)
        pins.recoverOffscreenPins()
    }

    package func applicationDidBecomeActive(_ notification: Notification) {
        keys.recheckConflicts()
    }

    package func applicationWillTerminate(_ notification: Notification) {
        updates?.stop()
        switcher?.cancelOperation(nil)
        if let monitor { NSEvent.removeMonitor(monitor) }
        keys.stop()
    }

    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ImageActions.shouldTerminate()
    }

    package func menuWillOpen(_ menu: NSMenu) { trackingMenu = true }
    package func menuDidClose(_ menu: NSMenu) { trackingMenu = false }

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
        if updates?.pending == true {
            let title = count > 0 ? "新版已安装，关闭贴图和窗口后自动重启" : "新版已安装，空闲后自动重启"
            menu.addItem(.sectionHeader(title: title))
        }
        add("区域截图", "viewfinder", #selector(capture), command: .capture, enabled: available)
        add("剪贴板贴图", "pin", #selector(paste), command: .paste, enabled: available)
        add("最近贴图…", "clock.arrow.circlepath", #selector(recent), command: .history, enabled: available)
        add("打开图片编辑…", "square.and.pencil", #selector(openImage), enabled: available)
        menu.addItem(.separator())
        if !pins.visibleNormalPanels.isEmpty {
            add("将贴图移到前面", "square.on.square", #selector(bringPinsForward), enabled: available)
        }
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
    @objc private func paste() { perform(.paste, fromMenu: true) }
    @objc private func recent() { perform(.history) }
    @objc private func toggle() { perform(.toggle) }
    @objc private func bringPinsForward() { pins.bringForward() }
    @objc private func openSettings() {
        guard !restarting, overlay == nil, !capturing else { return }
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
        openingImages += 1
        Task {
            defer { openingImages -= 1 }
            do {
                let shot = try await Task.detached(priority: .userInitiated) {
                    try Shot.decode(Data(contentsOf: url, options: .mappedIfSafe))
                }.value
                edit(shot)
            } catch { ImageActions.showError(error) }
        }
    }

    private func edit(_ shot: Shot, pin: PinPanel? = nil, sourceFrame: CGRect? = nil) {
        if let current = pin?.editorWindow {
            current.present()
            return
        }
        let editor = EditorWindow(shot: shot, originalPin: pin) { [weak self, weak pin] result, visible in
            guard let self else { return }
            if let pin, pins.panels.contains(where: { $0 === pin }) {
                pin.replace(with: result, visible: visible)
            } else if let sourceFrame, let screen = NSScreen.screens.first(where: { $0.frame.intersects(sourceFrame) }) {
                let frame = CGRect(x: sourceFrame.minX + visible.minX, y: sourceFrame.maxY - visible.maxY,
                                   width: result.size.width, height: result.size.height)
                pins.add(result, frame: frame, in: screen.visibleFrame)
                history.remember(result)
            } else if let screen = NSScreen.atPointer {
                pins.add(result, near: NSEvent.mouseLocation, in: screen.visibleFrame)
                history.remember(result)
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
        alert.informativeText = "未完成的编辑将丢失。关闭窗口不会清空最近贴图。"
        alert.addButton(withTitle: "关闭全部")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn { pins.closeAll() }
    }

    private func showHistory(at point: CGPoint, screen: NSScreen) {
        if shelf?.isVisible == true { shelf?.orderOut(nil); return }
        let panel = HistoryPanel(history: history) { [weak self] output in
            switch output {
            case .copy(let png): ImageActions.copy(png)
            case .save(let png): ImageActions.save(png)
            case .pin(let image, let edit):
                let pin = self?.pins.add(image, near: point, in: screen.visibleFrame)
                if edit { pin?.beginEditing() }
            }
        }
        shelf = panel
        panel.present(at: point, in: screen.visibleFrame)
    }

    private func perform(_ command: Command, fromMenu: Bool = false) {
        guard !restarting else { return }
        if let switcher {
            if command == .paste && !fromMenu { switcher.advance(); return }
            switcher.cancelOperation(nil)
        }
        if command == .paste, let overlay {
            if !(overlay.firstResponder is NSTextView) { overlay.canvas.finish(.pin) }
            return
        }
        let pending = pendingCopy
        guard overlay == nil, !capturing || (command == .paste && pending != nil), NSApp.modalWindow == nil else { return }
        let dismissedShelf = shelf?.isVisible == true
        if command != .history { shelf?.orderOut(nil) }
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
                // Let the menu or recent shelf disappear before freezing the display.
                if fromMenu || dismissedShelf { try? await Task.sleep(for: .milliseconds(160)) }
                guard ScreenAccess.ensure() else { return }
                do {
                    let shot = try await ScreenSource.snapshot(of: screen)
                    let frame = screen.frame
                    let panel = CapturePanel(shot: shot, frame: frame) { [weak self] action, edits in
                        self?.finish(action, edits: edits, frame: frame)
                    }
                    overlay = panel
                    panel.makeKeyAndOrderFront(nil)
                } catch { ImageActions.showError(error) }
            }
        case .paste:
            guard let screen = NSScreen.atPointer else { return }
            let location = NSEvent.mouseLocation
            if !fromMenu, let shortcut = keys.shortcuts[.paste], !shortcut.flags.isEmpty {
                let panel = PasteSwitcher(history: history, shortcut: shortcut) { [weak self] shot in
                    guard let self else { return }
                    switcher = nil
                    guard let shot else { return }
                    pins.add(shot, near: location, in: screen.visibleFrame)
                    if !history.entries.contains(where: { $0.id == shot.id }) { history.remember(shot) }
                }
                switcher = panel
                panel.present(in: screen.visibleFrame, read: {
                    // ⌘2 immediately after Return must not read the preceding clipboard.
                    if let pending { return try? await pending.value }
                    return try? await ImageActions.paste()
                })
                return
            }
            capturing = true
            Task {
                defer { capturing = false }
                do {
                    let shot: Shot
                    if let pending { shot = try await pending.value }
                    else { shot = try await ImageActions.paste() }
                    pins.add(shot, near: location, in: screen.visibleFrame)
                    if !history.entries.contains(where: { $0.id == shot.id }) { history.remember(shot) }
                } catch ShotError.clipboardEmpty {
                    if history.enabled && (!history.entries.isEmpty || history.busy) {
                        showHistory(at: location, screen: screen)
                    } else { Feedback.show("请先复制一张图片", symbol: "photo") }
                } catch { ImageActions.showError(error) }
            }
        case .history:
            if let screen = NSScreen.atPointer { showHistory(at: NSEvent.mouseLocation, screen: screen) }
        case .toggle:
            pins.toggle()
        }
    }

    private func finish(_ action: CaptureAction, edits: ImageEdits?, frame: CGRect) {
        overlay?.close()
        overlay = nil
        Feedback.capturing = false
        guard let edits, action != .cancel else { return }
        let render = Task.detached(priority: .userInitiated) { try edits.render() }
        if action == .copy { pendingCopy = render }
        capturing = true
        Task {
            defer { capturing = false; pendingCopy = nil }
            do {
                let result = try await render.value
                switch action {
                case .copy:
                    ImageActions.copy(result)
                case .save: ImageActions.save(result)
                case .pin, .edit:
                    let source = edits.source.image
                    let geometry = CaptureGeometry(screen: frame, pixels: CGSize(width: source.width, height: source.height))
                    let position = geometry.pinFrame(edits.visible)
                    if action == .edit { edit(result, sourceFrame: position) }
                    else { pins.add(result, frame: position); history.remember(result) }
                case .cancel: break
                }
            } catch { ImageActions.showError(error) }
        }
    }
}
