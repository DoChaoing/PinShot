import AppKit
import Carbon.HIToolbox
import PinShotKit

extension Checks {
    // Events go directly to our own offscreen views. Never post a system event.
    static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                           windowNumber: 0, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    static func key(_ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                         windowNumber: 0, context: nil, characters: text, charactersIgnoringModifiers: text,
                         isARepeat: repeatKey, keyCode: UInt16(code))!
    }

    static func overlay() throws {
        let shot = try gradient(size: CGSize(width: 600, height: 400))
        let frame = CGRect(origin: CGPoint(x: -90000, y: -90000), size: shot.size)
        let commands: [(NSEvent, CaptureAction)] = [
            (key(kVK_Return, "\r"), .copy), (key(kVK_ANSI_C, "c", .command), .copy),
            (key(kVK_ANSI_T, "t", .command), .pin), (key(kVK_ANSI_S, "s", .command), .save),
            (key(kVK_Space, " "), .pin),
            (key(kVK_ANSI_E, "e", .command), .edit),
            (key(kVK_Escape, "\u{1b}"), .cancel),
        ]
        for (index, pair) in commands.enumerated() {
            var events: [CaptureAction] = []
            var selected: CGRect?
            let panel = CapturePanel(shot: shot, frame: frame) { action, edits in
                events.append(action)
                selected = edits?.visible
            }
            defer { panel.close() }
            let view = panel.canvas
            view.keyDown(with: key(kVK_Return, "\r"))
            try check(events.isEmpty, "无选区时忽略复制")
            view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 40, y: 340)))
            view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 400, y: 100)))
            view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 450, y: 100)))
            guard let toolbar = try captureButton(in: view, named: "复制").superview else { throw CheckFailure("创建工具栏") }
            try check(!toolbar.isHidden && toolbar.frame.width > 180 && view.bounds.contains(toolbar.frame),
                      "工具栏可见并位于屏内")
            if index == 0 {
                try check(!panel.performKeyEquivalent(with: key(kVK_ANSI_V, "v", .command)) &&
                          events.isEmpty, "截图选区不抢占 ⌘V")
                try renderIfRequested(view, name: "selection")
                _ = panel.performKeyEquivalent(with: key(kVK_RightArrow, "\u{f703}"))
                _ = panel.performKeyEquivalent(with: key(kVK_UpArrow, "\u{f700}", .shift))
            }
            _ = panel.performKeyEquivalent(with: pair.0)
            panel.cancelOperation(nil)
            try check(events == [pair.1], "选区键盘命令只执行一次：\(pair.1)")
            let expected = CGRect(x: index == 0 ? 40.5 : 40, y: index == 0 ? 55 : 60, width: 410, height: 240)
            try check(selected == (pair.1 == .cancel ? nil : expected), "应用窗口至裁剪坐标")
        }
        for (action, name) in [(CaptureAction.cancel, "取消"), (.edit, "独立编辑窗口"), (.save, "保存"),
                               (.pin, "贴图"), (.copy, "复制")] {
            var result: CaptureAction?
            let panel = CapturePanel(shot: shot, frame: frame) { command, _ in result = command }
            defer { panel.close() }
            let view = panel.canvas
            view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 25, y: 300)))
            view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 565, y: 6)))
            let button = try captureButton(in: view, named: name)
            guard let bar = button.superview else { throw CheckFailure("工具栏操作按钮") }
            try check(view.bounds.contains(bar.frame) && bar.frame.maxY <= 100, "靠近下边缘时上移工具栏")
            _ = button.sendAction(button.action, to: button.target)
            try check(result == action, "点击工具栏 \(action)")
        }
        try adjustSelection(shot: shot, frame: frame)
    }

    private static func adjustSelection(shot: Shot, frame: CGRect) throws {
        let selectAll = key(kVK_ANSI_A, "a", .command)
        var results: [CGRect?] = []
        let panel = CapturePanel(shot: shot, frame: frame) { _, edits in results.append(edits?.visible) }
        defer { panel.close() }
        let view = panel.canvas
        view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 40, y: 340)))
        view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 450, y: 100)))
        for start in [CGPoint(x: 230, y: 210), CGPoint(x: 450, y: 155), CGPoint(x: 500, y: 380)] {
            view.mouseDown(with: mouse(.leftMouseDown, start))
            view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 520, y: 130)))
            panel.cancelOperation(nil)
            view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 530, y: 140)))
            try check(results.isEmpty && (try captureButton(in: view, named: "复制")).isEnabled,
                      "Esc 撤回本次拖动，松手后继续框选")
        }
        try check(panel.performKeyEquivalent(with: selectAll) && results.isEmpty, "⌘A 扩大到当前屏幕，等待确认")
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_Z, "z", .command))
        _ = panel.performKeyEquivalent(with: key(kVK_Return, "\r"))
        try check(results == [CGRect(x: 40, y: 60, width: 410, height: 240)], "撤销全选后保留原选区")
        let full = CapturePanel(shot: shot, frame: frame) { _, edits in results.append(edits?.visible) }
        defer { full.close() }
        try check(full.performKeyEquivalent(with: selectAll), "未框选时 ⌘A 选择当前显示器")
        _ = full.performKeyEquivalent(with: key(kVK_Return, "\r"))
        try check(results.last == CGRect(origin: .zero, size: shot.size), "全屏范围不受副屏坐标影响")
    }

    static func pins() throws {
        let shot = try gradient(size: CGSize(width: 600, height: 400))
        let frame = CGRect(x: -90000, y: -90000, width: 600, height: 400)
        let pins = PinCollection()
        defer { pins.closeAll() }
        pins.add(shot, frame: frame)
        pins.add(shot, frame: frame.offsetBy(dx: 100, dy: 100))
        try check(pins.panels.count == 2 && pins.panels.allSatisfy { $0.isVisible && $0.level == .floating },
                  "合成贴图窗口置顶")
        let first = pins.panels[0]
        first.zoom(to: 1.5)
        try check(first.frame.width == 900 && first.frame.height == 600 && first.frame.midX == frame.midX, "等比缩放")
        if let content = first.contentView {
            try renderIfRequested(content, name: "pin")
            try check(content.layer?.contents as AnyObject? === shot.image, "缩放复用原始图层内容")
        }
        _ = first.performKeyEquivalent(with: key(kVK_ANSI_0, "0", .command))
        try check(first.frame == frame, "恢复原始尺寸")
        let anchor = CGPoint(x: frame.midX, y: frame.midY)
        first.queueZoom(by: 1.1, anchor: anchor)
        let initial = first.scale
        first.queueZoom(by: 1.2, anchor: anchor)
        first.queueZoom(by: 1.05, anchor: anchor)
        try check(abs(initial - 1.1) < 0.001 && first.scale == initial, "缩放立即响应并合并同帧输入")
        first.flushZoom()
        try check(abs(first.scale - 1.1 * 1.2 * 1.05) < 0.002, "同帧合并保留缩放增量")
        first.flushZoom()
        _ = first.performKeyEquivalent(with: key(kVK_ANSI_0, "0", .command))
        try check(!first.performKeyEquivalent(with: key(kVK_ANSI_W, "w", [.command, .shift])),
                  "不将 ⇧⌘W 当成关闭贴图")
        first.setOpacity(0.05)
        try check(abs(first.alphaValue - 0.2) < 0.001, "不透明度下限")
        first.setOpacity(1.2)
        try check(first.alphaValue == 1, "不透明度上限")
        let menu = first.contentView?.menu(for: mouse(.rightMouseDown, .zero))
        try check(menu?.item(withTitle: "原位标注")?.keyEquivalent == "e", "贴图右键编辑")
        let cropped = CGRect(x: 40, y: 80, width: 210, height: 160)
        first.setOpacity(0.6)
        first.zoom(to: 1.5)
        let original = first.frame
        first.replace(with: try shot.cropped(to: cropped), visible: cropped)
        try check(first.shot.image.width == 420 && first.scale == 1.5 && abs(first.alphaValue - 0.6) < 0.001,
                  "更新贴图保留缩放和不透明度")
        try check(first.frame.minX == original.minX + 60 && first.frame.maxY == original.maxY - 120,
                  "更新贴图保留裁剪位置")
        try check(menu?.items.contains(where: { $0.submenu?.items.count == 9 }) == true, "右键不透明度菜单")
        pins.toggle()
        try check(pins.hidden && pins.panels.allSatisfy { !$0.isVisible }, "批量隐藏")
        pins.toggle()
        try check(!pins.hidden && pins.panels.allSatisfy { $0.isVisible }, "批量恢复")
        first.contentView?.mouseDown(with: mouse(.leftMouseDown, .zero, clicks: 2))
        try check(pins.panels.count == 1 && !first.isVisible, "双击关闭一张")
        pins.toggle()
        pins.add(shot, frame: frame)
        try check(!pins.panels[0].isVisible && pins.panels[1].isVisible, "新增贴图不会暴露隐藏的图片")
        pins.toggle()
        try check(pins.panels.allSatisfy { $0.isVisible }, "再次显式显示所有贴图")
        pins.toggle()
        pins.closeAll()
        try check(pins.panels.isEmpty && !pins.hidden, "关闭已隐藏的全部贴图")
        try repeatedPins(shot)
        try pinLevels(shot: shot, frame: frame)
    }

    private static func repeatedPins(_ shot: Shot) throws {
        let bounds = CGRect(x: -90000, y: -90000, width: 1440, height: 900)
        let point = CGPoint(x: bounds.midX, y: bounds.midY)
        let base = PinGeometry.fitted(shot.size, near: point, in: bounds)
        let pins = PinCollection()
        defer { pins.closeAll() }
        let first = pins.add(shot, near: point, in: bounds)
        let second = pins.add(shot, near: point, in: bounds)
        let third = pins.add(shot, near: point, in: bounds)
        try check(first.frame == base && second.frame == base.offsetBy(dx: 36, dy: -36) &&
                  third.frame == base.offsetBy(dx: 72, dy: -72), "重复贴图依次向右下错开，原窗口保持不动")
        try check(pins.panels.allSatisfy { $0.shot.id == shot.id && $0.shot.image === shot.image && $0.scale == 1 },
                  "错开仅改变位置，保留图片、记录标识和倍率")
        second.close()
        let decoded = Shot(try Shot.decode(shot.png()).image, size: shot.size, id: shot.id)
        let again = pins.add(decoded, near: point, in: bounds)
        try check(again.frame == base.offsetBy(dx: 36, dy: -36), "历史重解码后仍识别同一张图，复用空位")
        first.setFrameOrigin(bounds.origin)
        let returned = pins.add(shot, near: point, in: bounds)
        try check(returned.frame == base && first.frame.origin == bounds.origin, "拖走旧图后原位置可再次使用")
        let other = pins.add(Shot(shot.image, size: shot.size), near: point, in: bounds)
        try check(other.frame == base, "不同记录保持原定位")
        let secondScreen = bounds.offsetBy(dx: -bounds.width, dy: 0)
        let another = pins.add(shot, near: CGPoint(x: secondScreen.midX, y: secondScreen.midY), in: secondScreen)
        try check(another.frame == base.offsetBy(dx: -bounds.width, dy: 0), "另一块屏幕上的副本不影响落点")
        pins.toggle()
        let visible = pins.add(shot, near: point, in: bounds)
        try check(visible.frame != base && !returned.isVisible && visible.isVisible, "隐藏的同图保留位置，新增时不唤醒")

        let large = CGSize(width: 3600, height: 2250)
        for x in [bounds.minX, bounds.maxX] {
            for y in [bounds.minY, bounds.maxY] {
                let start = PinGeometry.fitted(large, near: CGPoint(x: x, y: y), in: bounds)
                var occupied = [start]
                for _ in 1..<12 {
                    let next = PinGeometry.staggered(start, avoiding: occupied, in: bounds)
                    try check(bounds.contains(next) && next.size == start.size &&
                              occupied.allSatisfy { max(abs($0.minX - next.minX), abs($0.minY - next.minY)) >= 35 },
                              "屏幕角落连续贴大图仍在可见范围内并有独立落点")
                    occupied.append(next)
                }
            }
        }
        let reduced = base.insetBy(dx: 150, dy: 100)
        let shifted = PinGeometry.staggered(base, avoiding: [reduced], in: bounds)
        try check(!shifted.contains(reduced) && shifted.size == base.size && bounds.contains(shifted),
                  "新贴图不完全遮住已经缩小的旧图")
        let left = CGRect(x: -2230, y: 37, width: 1591, height: 937)
        let edge = CGPoint(x: left.maxX, y: left.maxY)
        try check((10...1600).allSatisfy { i in
            let size = CGSize(width: CGFloat(i) * 0.8, height: CGFloat(i) * 0.6)
            let original = PinGeometry.fitted(size, near: edge, in: left)
            let next = PinGeometry.staggered(original, avoiding: [original], in: left)
            return next.minX < original.minX && next.minY < original.minY
        }, "负坐标副屏右上角的小数尺寸不会跳过错位")
    }

    private static func pinLevels(shot: Shot, frame: CGRect) throws {
        let suite = "PinShotChecks.pins.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckFailure("贴图设置域") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let pins = PinCollection(preferences: defaults)
        defer { pins.closeAll() }
        let controller = AppController(pins: pins)
        let menu = NSMenu()
        func bringForward() -> NSMenuItem? {
            controller.menuNeedsUpdate(menu)
            return menu.item(withTitle: "将贴图移到前面")
        }
        // Only compare windows in this test process, in front-to-back order.
        func above(_ pin: NSWindow, _ other: NSWindow) -> Bool {
            let order = NSWindow.windowNumbers(options: []) ?? []
            guard let a = order.firstIndex(of: NSNumber(value: pin.windowNumber)),
                  let b = order.firstIndex(of: NSNumber(value: other.windowNumber)) else { return false }
            return a < b
        }
        let other = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        defer { other.close() }
        let pin = pins.add(shot, frame: frame)
        other.orderFrontRegardless()
        try check(pin.level == .floating && above(pin, other) && bringForward() == nil, "初始贴图始终在普通窗口之上")
        func toggle(_ state: NSControl.StateValue) throws {
            guard let context = pin.contentView?.menu(for: mouse(.rightMouseDown, .zero)),
                  let item = context.item(withTitle: "始终置顶") else { throw CheckFailure("右键切换置顶") }
            try check(item.state == state && item.target === pin, "始终置顶勾选状态与当前贴图一致")
            context.performActionForItem(at: context.index(of: item))
        }
        pin.setOpacity(0.7)
        try toggle(.on)
        try check(pin.level == .normal && pin.frame == frame && abs(pin.alphaValue - 0.7) < 0.01 && pin.shot.image === shot.image,
                  "取消置顶保留图片、位置和透明度")
        other.orderFrontRegardless()
        try check(above(other, pin) && pin.isVisible, "普通贴图可被其他窗口遮住")
        guard let action = bringForward(), action.isEnabled else { throw CheckFailure("找回普通贴图的菜单项") }
        menu.performActionForItem(at: menu.index(of: action))
        try check(above(pin, other) && pin.level == .normal, "移到前面只改变顺序，不重新置顶")
        let next = pins.add(shot, frame: frame)
        try check(next.level == .floating && pin.level == .normal, "同一图片的单张设置互不影响，也不改默认值")
        try toggle(.off)
        try check(pin.level == .floating && bringForward() == nil, "重新勾选后恢复置顶")

        defaults.set(false, forKey: PinCollection.alwaysOnTopKey)
        let normal = pins.add(shot, frame: frame)
        try check(normal.level == .normal && pin.level == .floating, "关闭默认置顶只影响新贴图")
        let reopened = PinCollection(preferences: defaults)
        defer { reopened.closeAll() }
        try check(reopened.add(shot, frame: frame).level == .normal, "重新创建贴图集合后仍读取普通窗口偏好")
        pins.toggle()
        try check(bringForward() == nil, "隐藏贴图后不显示移到前面的入口")
        let visible = pins.add(shot, frame: frame)
        guard let forward = bringForward() else { throw CheckFailure("新普通贴图可移到前面") }
        menu.performActionForItem(at: menu.index(of: forward))
        try check(visible.isVisible && !normal.isVisible && !pin.isVisible, "移到前面不暴露已隐藏贴图")
        pins.toggle()
        normal.orderFrontRegardless()
        other.orderFrontRegardless()
        menu.performActionForItem(at: menu.index(of: forward))
        try check(above(normal, visible) && above(visible, other), "移到前面保留重叠贴图之间的前后顺序")
        defaults.set(true, forKey: PinCollection.alwaysOnTopKey)
        try check(pins.add(shot, frame: frame).level == .floating && normal.level == .normal && pin.level == .floating,
                  "批量显隐与恢复默认置顶不改已有贴图层级")
    }

    static func shortcuts() async throws {
        try check(Shortcut.defaults[.capture]?.label == "⌘1", "默认截图键")
        try check(Shortcut.defaults[.paste]?.label == "⌘2", "默认贴图键")
        try check(Shortcut.defaults[.history] == nil && Shortcut.defaults.count == 3, "最近贴图合入 ⌘2，释放 ⌘3")
        var prior = Shortcut.defaults
        prior[.history] = Shortcut(kVK_ANSI_3, flags: .command)
        let previousData = try JSONEncoder().encode(prior)
        try check(Shortcut.load(previousData, legacy: false, migrateHistory: true) == Shortcut.defaults &&
                  Shortcut.load(previousData, legacy: false) == prior, "移除旧版默认 ⌘3，保留用户重新录制的组合")
        prior[.history] = Shortcut(kVK_ANSI_H, flags: [.option, .command])
        let customHistory = try JSONEncoder().encode(prior)
        try check(Shortcut.load(customHistory, legacy: false, migrateHistory: true) == prior, "保留独立自定义历史快捷键")
        for scheme in [Shortcut.shifted, prior.filter { $0.key != .history }] {
            let data = try JSONEncoder().encode(scheme)
            try check(Shortcut.load(data, legacy: false, migrateHistory: true) == scheme, "保留单手方案或已清除的最近贴图快捷键")
        }
        try check(Shortcut.defaults[.toggle]?.label == "⇧⌘X", "默认显隐键")
        try check(Shortcut.shifted[.paste]?.label == "⇧⌘2" && Shortcut.shifted[.capture]?.label == "⇧⌘1", "单手三键方案")
        try check(Shortcut(kVK_ANSI_V, flags: .command) == nil, "不拦截正常粘贴")
        try check(Shortcut.defaults.values.allSatisfy { !$0.reserved }, "默认键避开功能键和系统截屏")
        try check(Shortcut(kVK_ANSI_X) == nil && Shortcut(kVK_ANSI_C, flags: .command) == nil,
                  "不接受单字母和普通 ⌘ 字母键")
        try check(Shortcut(kVK_F1, flags: .function)?.reserved == true, "保留亮度键")
        let custom = Shortcut(kVK_ANSI_R, flags: [.control, .shift])!
        let legacy: [Command: Shortcut] = [.capture: Shortcut(kVK_F1)!, .paste: custom]
        let migrated = Shortcut.load(try JSONEncoder().encode(legacy))
        try check(migrated[.capture] == Shortcut.defaults[.capture], "迁移旧默认键")
        try check(migrated[.paste] == custom && migrated[.toggle] == nil, "保留自定义及用户清除的快捷键")
        let oldBindings: [Command: Shortcut] = [.capture: Shortcut(kVK_ANSI_S, flags: [.control, .shift])!,
                                                .paste: Shortcut(kVK_ANSI_V, flags: [.control, .shift])!,
                                                .toggle: Shortcut(kVK_ANSI_H, flags: [.control, .shift])!]
        let oldData = try JSONEncoder().encode(oldBindings)
        try check(Shortcut.load(oldData) == Shortcut.defaults, "旧版默认组合升级到 Command")
        try check(Shortcut.load(oldData, legacy: false) == oldBindings, "新方案不复写用户自定义及清除的历史快捷键")
        let reserved = Shortcut.systemBindings()
        try check(Command.allCases.compactMap { Shortcut.homeRow[$0]?.label } == ["⌥⇧A", "⌥⇧S", "⌥⇧D"],
                  "字母方案三个相邻按键与设置行顺序一致")
        let layout = try JSONEncoder().encode(Shortcut.homeRow)
        try check(Shortcut.load(layout, legacy: false) == Shortcut.homeRow, "字母方案保存后可恢复")
        print("默认组合与已启用的系统快捷键重叠：\(reserved.intersection(Shortcut.defaults.values).count)")
        if let icon = NSImage(contentsOfFile: "dist/Development.noindex/PinShot.app/Contents/Resources/PinShot.icns")
            ?? NSImage(contentsOfFile: "/Applications/PinShot.app/Contents/Resources/PinShot.icns") {
            NSApp.applicationIconImage = icon
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "PinShotSettings-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = ShotHistory(directory: folder)
        for (index, size) in [CGSize(width: 900, height: 560), CGSize(width: 640, height: 400), CGSize(width: 420, height: 640)].enumerated() {
            let base = try gradient(size: size)
            var edits = ImageEdits(base)
            edits.add(.arrow, [CGPoint(x: size.width * 0.62, y: size.height * 0.32),
                               CGPoint(x: size.width * 0.32, y: size.height * 0.64)], color: InkColor.allCases[index])
            history.remember(try edits.render())
        }
        await history.flush()
        let login = LoginItem(read: { .notRegistered }, change: { _ in })
        let settings = SettingsWindow(login: login, history: history)
        defer { settings.close() }
        try check(settings.frame.width >= 490 && settings.frame.height > 400, "创建中文设置窗口")
        if let view = settings.contentView {
            settings.appearance = NSAppearance(named: .aqua)
            try renderIfRequested(view, name: "settings")
            settings.appearance = NSAppearance(named: .darkAqua)
            try renderIfRequested(view, name: "settings-dark")
        }
        try check(history.entries.count == 3, "设置页显示本机记录数量")
        let preferences = SettingsWindow(login: login, history: history, preferences: true)
        defer { preferences.close() }
        if let view = preferences.contentView {
            preferences.appearance = NSAppearance(named: .aqua)
            try renderIfRequested(view, name: "settings-preferences")
            preferences.appearance = NSAppearance(named: .darkAqua)
            try renderIfRequested(view, name: "settings-preferences-dark")
        }

        let keys = HotKeys.shared
        var received: [Command] = []
        keys.start { received.append($0) }
        defer { keys.stop() }
        print("本机快捷键注册：\(keys.shortcuts.count - keys.unavailable.count)/\(keys.shortcuts.count)")
        for (command, binding) in keys.shortcuts where reserved.contains(binding) {
            try check(keys.unavailable.contains(command), "不注册已启用的系统快捷键")
        }
        func sendHotKey(_ action: Command, _ kind: Int) throws {
            // A private Carbon event targeting our test callback, never the PinShot app.
            var event: EventRef?
            let result = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind),
                                     0, 0, &event)
            guard result == noErr, let event else { throw CheckFailure("创建测试快捷键事件") }
            defer { ReleaseEvent(event) }
            var id = EventHotKeyID(signature: 0x50534854, id: action.rawValue)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(event, GetApplicationEventTarget())
        }
        for action in keys.shortcuts.keys where !keys.unavailable.contains(action) {
            received.removeAll()
            try sendHotKey(action, kEventHotKeyPressed)
            if action == .paste { try sendHotKey(action, kEventHotKeyPressed) }
            try sendHotKey(action, kEventHotKeyReleased)
            try check(received == [action], "Carbon 单次按下只触发一次，松开主键不执行操作")
            if action == .paste {
                try sendHotKey(action, kEventHotKeyPressed)
                try sendHotKey(action, kEventHotKeyReleased)
                try check(received == [.paste, .paste], "按住修饰键再次点击可继续切换")
            }
        }
        let priorBindings = keys.shortcuts
        var invalid = Shortcut.homeRow
        invalid[.history] = Shortcut(kVK_ANSI_3, flags: [.command, .shift])
        keys.apply(invalid)
        try check(keys.shortcuts == priorBindings && keys.warning != nil, "预设冲突时恢复整套快捷键")
        keys.beginRecording(.capture)
        settings.sendEvent(key(kVK_ANSI_A, "a"))
        try check(keys.recording == .capture && keys.warning != nil, "录制时拒绝无修饰键的字母")
        settings.sendEvent(key(kVK_ANSI_4, "4", [.command, .shift]))
        try check(keys.recording == .capture && keys.warning?.contains("macOS") == true, "不覆盖系统截图")
        let old = keys.shortcuts[.capture]
        var busy: EventHotKeyRef?
        let blocked = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | shiftKey),
                                          EventHotKeyID(signature: 0x54455354, id: 42), GetApplicationEventTarget(),
                                          UInt32(kEventHotKeyExclusive), &busy)
        if blocked == noErr, let busy {
            defer { UnregisterEventHotKey(busy) }
            settings.sendEvent(key(kVK_ANSI_R, "r", [.control, .shift]))
            try check(keys.recording == .capture && keys.warning != nil && keys.shortcuts[.capture] == old,
                      "快捷键已占用时保留旧绑定")
        }
        if let paste = keys.shortcuts[.paste] {
            settings.sendEvent(key(paste.code, paste.equivalent, paste.flags))
            try check(keys.recording == .capture && keys.warning?.contains("贴图与最近贴图") == true, "检测重复快捷键")
        }
        settings.sendEvent(key(kVK_Escape, "\u{1b}"))
        try check(keys.recording == nil && keys.warning == nil, "Esc 取消快捷键录制")
    }

    static func menus() throws {
        let pins = PinCollection()
        let controller = AppController(pins: pins)
        let menu = NSMenu()
        controller.menuNeedsUpdate(menu)
        try check(menu.item(withTitle: "区域截图")?.isEnabled == true, "菜单栏有截图入口")
        try check(menu.item(withTitle: "打开图片编辑…")?.isEnabled == true, "菜单栏有图片编辑入口")
        let paste = menu.item(withTitle: "剪贴板贴图")
        let binding = HotKeys.shared.unavailable.contains(.paste) ? nil : HotKeys.shared.shortcuts[.paste]
        try check(paste?.keyEquivalent == (binding?.equivalent ?? ""), "菜单栏仅展示可用快捷键")
        try check(menu.item(withTitle: "最近贴图…") != nil, "菜单栏选择历史贴图")
        if let binding {
            try check(paste?.keyEquivalentModifierMask == binding.flags, "菜单显示当前方案的修饰键")
        }
        try check(menu.item(withTitle: "隐藏全部贴图")?.isEnabled == false, "无贴图时停用显隐")
        try check(controller.readyForUpdate, "空闲时允许切换新版")
        controller.menuWillOpen(menu)
        try check(!controller.readyForUpdate, "打开菜单时暂缓重启")
        controller.menuDidClose(menu)
        let shot = try gradient(size: CGSize(width: 320, height: 240))
        let pin = pins.add(shot, frame: CGRect(x: -90000, y: -90000, width: 320, height: 240))
        defer { pins.closeAll() }
        try check(!controller.readyForUpdate, "保留仍在使用的贴图")
        pin.beginEditing()
        try check(!controller.readyForUpdate, "标注期间不能自动重启")
        pins.toggle()
        try check(!controller.readyForUpdate, "隐藏贴图也阻止自动重启")
        pin.close()
        try check(controller.readyForUpdate, "关闭所有窗口后允许重启")
    }

    // Optional local previews rasterize only an app-owned view containing synthetic data.
    static func renderIfRequested(_ view: NSView, name: String) throws {
        guard CommandLine.arguments.contains("--render") else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CheckFailure("无法渲染 \(name)")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { throw CheckFailure("预览编码") }
        try png.write(to: URL(fileURLWithPath: ".build/\(name).png"))
    }
}
