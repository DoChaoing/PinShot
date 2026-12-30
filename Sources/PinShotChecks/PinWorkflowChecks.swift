import AppKit
import Carbon.HIToolbox
import PinShotKit

// Exercise the real responder chain without reading the user's pasteboard.
private final class TestFieldEditor: NSTextView, NSWindowDelegate {
    var didPaste = false
    override func pasteAsPlainText(_ sender: Any?) { didPaste = true }
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? { self }
}

extension Checks {
    static func swipe() throws {
        var swipe = StatusSwipe()
        func move(_ y: CGFloat, _ phase: NSEvent.Phase = .changed, over: Bool = true, natural: Bool = true,
                  x: CGFloat = 0, momentum: Bool = false, precise: Bool = true) -> Bool {
            swipe.accept(x: x, y: y, inverted: natural, phase: phase, precise: precise, momentum: momentum, overIcon: over)
        }
        try check(!move(8, .began) && move(24) && !move(56), "一次滑动只触发一次截图")
        try check(!move(42, .began, over: false) && !move(40), "从图标外滑入不触发")
        try check(!move(39, .began, momentum: true) && !move(70, .began, precise: false), "忽略惯性和滚轮")
        try check(!move(40, .began, x: 30) && !move(-42, .began), "忽略横向和反向手势")
        try check(move(-32, .began, natural: false), "关闭自然滚动时仍可双指下滑")
    }

    static func pinEditing() async throws {
        let shot = try gradient(size: CGSize(width: 600, height: 400))
        let frame = CGRect(x: -90000, y: -90000, width: 450, height: 300)
        let pins = PinCollection()
        let pin = pins.add(shot, frame: frame)
        defer { pins.closeAll() }
        pin.setOpacity(0.7)
        func press(_ code: Int, _ text: String, _ flags: NSEvent.ModifierFlags = []) {
            _ = pin.performKeyEquivalent(with: key(code, text, flags))
        }
        func draw(_ editor: EditorCanvas, from: CGPoint, to: CGPoint) {
            editor.mouseDown(with: mouse(.leftMouseDown, editor.convert(from, to: nil)))
            editor.mouseDragged(with: mouse(.leftMouseDragged, editor.convert(to, to: nil)))
            editor.mouseUp(with: mouse(.leftMouseUp, editor.convert(to, to: nil)))
        }
        press(kVK_ANSI_E, "e", .command)
        guard let editor = pin.editor, let tools = pin.toolsView else { throw CheckFailure("直接在贴图上编辑") }
        _ = pin.performKeyEquivalent(with: key(kVK_ANSI_E, "e", .command, repeatKey: true))
        try check(pin.editor === editor, "按住 ⌘E 不反复进入和退出标注")
        try check(editor.window === pin && editor.frame.size == frame.size && editor.tool == .arrow, "贴图复用原窗口")
        try check(tools.window?.parent === pin && tools.window?.canBecomeKey == false, "标注工具浮在贴图旁且不抢焦点")
        draw(editor, from: CGPoint(x: 320, y: 60), to: CGPoint(x: 165, y: 140))
        press(kVK_ANSI_3, "3")
        draw(editor, from: CGPoint(x: 90, y: 105), to: CGPoint(x: 180, y: 195))
        try renderIfRequested(editor, name: "pin-edit")
        try renderIfRequested(tools, name: "pin-tools")
        press(kVK_ANSI_7, "7")
        draw(editor, from: CGPoint(x: 30, y: 15), to: CGPoint(x: 360, y: 240))
        try check(pin.frame == CGRect(x: frame.minX + 30, y: frame.minY + 60, width: 330, height: 225), "缩放贴图就地裁剪")
        press(kVK_ANSI_Z, "z", .command)
        try check(pin.frame == frame && editor.edits.canRedo, "撤销还原贴图位置")
        press(kVK_ANSI_Z, "z", [.command, .shift])
        press(kVK_Escape, "\u{1b}")
        try check(pin.editor == nil && pin.frame == frame && pin.shot.image === shot.image, "取消保留原贴图")
        guard let menu = pin.contentView?.menu(for: mouse(.rightMouseDown, .zero)),
              let toggle = menu.item(withTitle: "始终置顶") else { throw CheckFailure("贴图置顶开关") }
        menu.performActionForItem(at: menu.index(of: toggle))
        press(kVK_ANSI_6, "6")
        try check(pin.editor == nil, "普通贴图不响应数字键")
        press(kVK_ANSI_X, "x")
        guard let cover = pin.editor else { throw CheckFailure("按 X 直接进入遮挡标注") }
        draw(cover, from: CGPoint(x: 30, y: 60), to: CGPoint(x: 90, y: 90))
        pins.toggle()
        try check(pin.toolsView?.window?.isVisible == false, "隐藏时工具不残留")
        pins.toggle()
        try check(pin.toolsView?.window?.isVisible == true, "恢复时继续编辑")
        try check(pin.level == .normal && pin.toolsView?.window?.level == .normal, "普通贴图的标注栏不会单独置顶")
        press(kVK_Return, "\r")
        await pin.waitForRender()
        let pixel = NSBitmapImageRep(cgImage: pin.shot.image).colorAt(x: 140, y: 200)?.usingColorSpace(.deviceRGB)
        try check(pin.editor == nil && pin.shot.id == shot.id && pixel?.redComponent == 0, "按原像素合成遮挡并保留记录标识")
        try check(pin.frame == frame && abs(pin.alphaValue - 0.7) < 0.01, "完成后保留缩放和透明度")

        let before = pin.shot
        let separate = EditorWindow(shot: before, originalPin: pin) { result, area in
            pin.replace(with: result, visible: area)
        }
        separate.setFrameOrigin(frame.origin)
        separate.contentView?.layoutSubtreeIfNeeded()
        press(kVK_ANSI_R, "r")
        try check(pin.editor == nil && separate.canvas.tool == .rectangle, "R 继续在同一编辑窗口标注")
        for (code, letter, tool) in [(kVK_ANSI_B, "b", EditTool.pen), (kVK_ANSI_A, "a", .arrow),
                                     (kVK_ANSI_T, "t", .text), (kVK_ANSI_M, "m", .mosaic),
                                     (kVK_ANSI_X, "x", .cover), (kVK_ANSI_C, "c", .crop), (kVK_ANSI_R, "r", .rectangle)] {
            separate.sendEvent(key(code, letter))
            try check(separate.canvas.tool == tool, "独立编辑器按 \(letter) 切换到\(tool.rawValue)")
        }
        let imageFrame = separate.canvas.imageFrame
        draw(separate.canvas, from: CGPoint(x: imageFrame.midX, y: imageFrame.midY),
             to: CGPoint(x: imageFrame.midX + 40, y: imageFrame.midY + 20))
        press(kVK_ANSI_E, "e", .command)
        try check(pin.editor == nil && separate.canvas.edits.canUndo && separate.canvas.tool == .rectangle,
                  "再次编辑保留独立窗口的工具和草稿")
        await withCheckedContinuation { continuation in
            separate.onClose = { _ in continuation.resume() }
            _ = separate.performKeyEquivalent(with: key(kVK_ANSI_T, "t", .command))
        }
        try check(pin.shot.image !== before.image && pin.shot.id == before.id, "独立窗口更新实际应用到原贴图")
        try check(pin.level == .normal, "原位标注和独立编辑后仍保留普通窗口层级")
        press(kVK_ANSI_E, "e", .command)
        try check(pin.editor != nil, "独立窗口关闭后恢复原位标注")
        press(kVK_Escape, "\u{1b}")

        let textShot = try gradient(size: CGSize(width: 600, height: 400))
        let textPin = pins.add(textShot, frame: frame.offsetBy(dx: -400, dy: 0))
        let fieldEditor = TestFieldEditor(frame: .zero)
        fieldEditor.isFieldEditor = true
        textPin.delegate = fieldEditor
        defer { textPin.delegate = nil }
        _ = textPin.performKeyEquivalent(with: key(kVK_ANSI_T, "t"))
        guard let textEditor = textPin.editor else { throw CheckFailure("贴图文字工具") }
        try check(textEditor.tool == .text, "贴图内按 T 进入文字工具")
        textEditor.mouseDown(with: mouse(.leftMouseDown, textEditor.convert(CGPoint(x: 150, y: 120), to: nil)))
        guard let input = textEditor.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw CheckFailure("直接在贴图上输入文字")
        }
        try check(textPin.firstResponder === fieldEditor, "贴图文字输入获取键盘焦点")
        try check(textPin.performKeyEquivalent(with: key(kVK_ANSI_V, "v", .command)) && fieldEditor.didPaste && textEditor.isTyping,
                  "贴图文字焦点优先处理粘贴命令")
        input.stringValue = "原位标注"
        try check(textEditor.control(input, textView: NSTextView(),
                                     doCommandBy: #selector(NSResponder.insertNewline(_:))) && !textEditor.isTyping,
                  "回车确认贴图文字")
        try check(textEditor.edits.canUndo && textEditor.subviews.compactMap({ $0 as? NSTextField }).isEmpty,
                  "贴图文字已合并为标注")
        _ = textPin.performKeyEquivalent(with: key(kVK_Escape, "\u{1b}"))
        try check(textPin.editor == nil && textPin.shot.image === textShot.image,
                  "取消贴图文字保留原始图片")
    }

    private static func checkCycling(_ history: ShotHistory) async throws {
        let shortcut = Shortcut.defaults[.paste]!
        let ids = history.entries.map(\.id)
        var pinned: [UUID] = []
        func make(_ clipboard: Shot?) -> PasteSwitcher {
            let panel = PasteSwitcher(history: history, shortcut: shortcut) {
                if let shot = $0 { pinned.append(shot.id) }
            }
            panel.start { clipboard }
            return panel
        }
        func modifiers(_ panel: PasteSwitcher, _ flags: NSEvent.ModifierFlags) {
            panel.sendEvent(NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags,
                                             timestamp: 0, windowNumber: panel.windowNumber, context: nil,
                                             characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                                             keyCode: UInt16(kVK_Command))!)
        }
        let clip = try sample()
        let tap = make(clip)
        modifiers(tap, [])
        await tap.waitForSelection()
        try check(pinned == [clip.id], "轻按 ⌘2 松开，剪贴板优先，即使图片还在解码")
        let panel = make(clip)
        await panel.waitForSelection()
        try check(panel.count == 11 && panel.selectedIndex == 0, "剪贴板图片与最近十张均可选择")
        for index in 1...12 {
            panel.advance()
            modifiers(panel, [.command, .shift])
            modifiers(panel, .command)
            try check(panel.selectedIndex == index % 11 && pinned.count == 1, "按住 ⌘ 连按 2 循环，其他修饰键变化不贴图")
        }
        if let view = panel.contentView { try renderIfRequested(view, name: "paste-switcher") }
        modifiers(panel, [])
        modifiers(panel, [])
        await panel.waitForSelection()
        try check(pinned == [clip.id, ids[0]] && history.entries.map(\.id) == ids, "松开只贴出当前记录，不改顺序")
        let repeated = make(try await history.image(ids[0]))
        repeated.advance()
        modifiers(repeated, [])
        await repeated.waitForSelection()
        try check(repeated.count == 10 && pinned.last == ids[1], "跳过剪贴板重复项，保留解码时的连按")
        let fallback = make(nil)
        modifiers(fallback, [])
        await fallback.waitForSelection()
        try check(pinned.last == ids[0], "剪贴板没有图片时从最新记录开始")
        let cancelled = make(clip)
        cancelled.sendEvent(key(kVK_Escape, "\u{1b}", .command))
        modifiers(cancelled, [])
        await cancelled.waitForSelection()
        try check(pinned.count == 4, "按住 ⌘ 时 Esc 取消，不误贴")
        let quick = PasteSwitcher(history: history, shortcut: shortcut) {
            if let shot = $0 { pinned.append(shot.id) }
        }
        let area = CGRect(x: -90000, y: -90000, width: 700, height: 450)
        quick.present(in: area, read: { clip }, modifiers: { [] })
        await quick.waitForSelection()
        await Task.yield()
        try check(pinned.count == 5 && pinned.last == clip.id && !quick.isVisible,
                  "窗口接管焦点前已松开 ⌘ 也能贴出，轻按不留预览窗口")
        let lostFocus = PasteSwitcher(history: history, shortcut: shortcut) {
            if let shot = $0 { pinned.append(shot.id) }
        }
        lostFocus.present(in: area, read: { clip }, modifiers: { .command })
        lostFocus.advance()
        lostFocus.resignKey()
        modifiers(lostFocus, [])
        await lostFocus.waitForSelection()
        try check(!lostFocus.isVisible && pinned.count == 5, "失焦取消，松开后不再贴图")
    }

    static func recentShots() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PinShotTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = ShotHistory(directory: folder)
        let sample = try gradient(size: CGSize(width: 320, height: 200))
        var inputs: [Shot] = []
        for index in 0...10 {
            var edits = ImageEdits(sample)
            edits.add(.rectangle, [CGPoint(x: 10 + 7 * index, y: 20), CGPoint(x: 188, y: 142)],
                      color: InkColor.allCases[index % 6])
            edits.add(.arrow, [CGPoint(x: 222, y: 25 + 10 * index), CGPoint(x: 139, y: 78)], color: .white)
            let shot = try edits.render()
            inputs.append(shot)
            history.remember(shot)
        }
        await history.flush()
        try check(history.failure == nil && history.entries.map(\.id) == inputs.dropFirst().reversed().map(\.id),
                  "最近十张按时间排列并淘汰最旧记录：\(history.failure ?? "")")
        try check(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 10, "磁盘最多十份")
        let reopened = ShotHistory(directory: folder)
        await reopened.flush()
        try check(history.entries.map(\.id) == reopened.entries.map(\.id), "重启恢复最近十张")
        try await checkCycling(reopened)
        var outputs: [HistoryPanel.Output] = []
        let shelf = HistoryPanel(history: reopened) { outputs.append($0) }
        defer { shelf.close() }
        func checkDigits() throws {
            let before = shelf.selectedIndex
            let codes = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                         kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
            for (digit, code) in codes.enumerated() {
                try check(!shelf.handle(key(code, String(digit))) &&
                          !shelf.handle(key(code, String(digit), .command)) && shelf.selectedIndex == before,
                          "最近贴图不绑定数字 \(digit) 或 ⌘\(digit)")
            }
        }
        try checkDigits()
        if let view = shelf.contentView { try renderIfRequested(view, name: "history") }
        _ = shelf.handle(key(kVK_RightArrow, "\u{f703}"))
        _ = shelf.handle(key(kVK_DownArrow, "\u{f701}"))
        try check(shelf.selectedIndex == 6, "键盘选择下一行")
        let selected = reopened.entries[6].id
        let grid = shelf.frame
        shelf.preview(selected)
        try checkDigits()
        shelf.sendEvent(key(kVK_DownArrow, "\u{f701}"))
        try check(shelf.selectedIndex == 7, "大图预览向下只走一张")
        shelf.sendEvent(key(kVK_UpArrow, "\u{f700}"))
        try check(shelf.selectedIndex == 6, "大图预览向上只走一张")
        try check(shelf.previewing && shelf.frame.width > grid.width && outputs.isEmpty, "点击记录进入大图预览，不创建贴图")
        let preview = try await reopened.preview(reopened.entries[6])
        try check(preview.width == 640, "从本机 PNG 读取清晰预览")
        if let view = shelf.contentView { try renderIfRequested(view, name: "history-preview") }
        shelf.sendEvent(key(kVK_RightArrow, "\u{f703}"))
        try check(shelf.previewing && shelf.selectedIndex == 7, "预览向右切换")
        shelf.sendEvent(key(kVK_LeftArrow, "\u{f702}"))
        shelf.sendEvent(key(kVK_Escape, "\u{1b}"))
        try check(!shelf.previewing && shelf.frame == grid && shelf.selectedIndex == 6 && outputs.isEmpty,
                  "预览向左切换，Esc 恢复列表和选择")
        shelf.sendEvent(key(kVK_Space, " "))
        try check(shelf.previewing && outputs.isEmpty, "空格预览")
        shelf.sendEvent(key(kVK_Return, "\r"))
        await shelf.waitForSelection()
        guard case .pin(let pinned, edit: false) = outputs.first else { throw CheckFailure("预览回车贴图") }
        try check(pinned.id == selected && !shelf.previewing, "回车贴出正在预览的图片")
        outputs.removeAll()
        shelf.preview(selected)
        let original = try Data(contentsOf: folder.appending(path: selected.uuidString + ".png"))
        let copyKey = key(kVK_ANSI_C, "c", .command)
        try check(!shelf.handle(key(kVK_ANSI_V, "v", .command)) &&
                  !shelf.handle(key(kVK_ANSI_C, "c", [.shift, .command])), "历史面板不拦截粘贴和其他组合键")
        try check(shelf.performKeyEquivalent(with: copyKey), "最近贴图响应 ⌘C")
        _ = shelf.handle(key(kVK_Return, "\r"))
        await shelf.waitForSelection()
        guard outputs.count == 1, case .copy(let copied) = outputs.removeFirst() else { throw CheckFailure("复制不置顶") }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try copied.copy(to: board)
        try check(copied.id == selected && board.data(forType: .png) == original, "最近贴图直接复制已存 PNG，不重新编码")
        let pasted = try await Shot.read(from: board)
        try check(pasted.image.width == 640 && pasted.size == sample.size, "历史复制保留原图像素与显示倍率")
        try check(shelf.performKeyEquivalent(with: key(kVK_ANSI_S, "s", .command)), "最近贴图响应 ⌘S")
        await shelf.waitForSelection()
        guard outputs.count == 1, case .save(let saved) = outputs.removeFirst() else { throw CheckFailure("另存不置顶") }
        try check(saved.id == selected && saved.data == original && reopened.entries.map(\.id) == history.entries.map(\.id),
                  "另存使用原始 PNG，记录内容与顺序不变")
        _ = shelf.handle(copyKey)
        _ = shelf.handle(key(kVK_Escape, "\u{1b}"))
        _ = shelf.handle(key(kVK_ANSI_E, "e", .command))
        await shelf.waitForSelection()
        guard outputs.count == 1, case .pin(let editing, edit: true) = outputs.removeFirst() else {
            throw CheckFailure("Esc 取消读取后只交付 ⌘E 标注")
        }
        try check(editing.id == selected, "最近贴图 ⌘E 使用当前选中项")
        for _ in 0..<3 { shelf.sendEvent(key(kVK_RightArrow, "\u{f703}")) }
        shelf.sendEvent(key(kVK_ANSI_T, "t", .command))
        await shelf.waitForSelection()
        guard case .pin(let picked, edit: false) = outputs.first else { throw CheckFailure("方向键选择普通贴图") }
        try check(picked.id == inputs[1].id && picked.image.width == 640 && picked.size == sample.size,
                  "方向键选择后 ⌘T 取出第十张原图及倍率")
        let id = inputs[1].id
        let updated = try self.sample()
        reopened.remember(Shot(updated.image, size: updated.size, id: id))
        await reopened.flush()
        let restored = try await reopened.image(id)
        try check(restored.image.width == 1200 && reopened.entries.first?.id == id && reopened.entries.count == 10,
                  "更新标注替换原记录并置顶")
        try check(shelf.selectedIndex == 0, "记录重排时跟随选中图片")
        _ = shelf.handle(key(kVK_Delete, "\u{7f}"))
        await reopened.flush()
        try check(reopened.entries.count == 9 && !FileManager.default.fileExists(atPath: folder.appending(path: id.uuidString + ".png").path),
                  "删除单条并清理文件")
        _ = shelf.handle(key(kVK_Delete, "\u{7f}", repeatKey: true))
        await reopened.flush()
        try check(reopened.entries.count == 9 && shelf.selectedIndex == 0, "按住删除键不连续删除记录")
        for _ in 0..<4 { _ = shelf.handle(key(kVK_RightArrow, "\u{f703}")) }
        _ = shelf.handle(key(kVK_DownArrow, "\u{f701}"))
        try check(shelf.selectedIndex == 8, "向下移动到未填满的末行")
        shelf.preview(reopened.entries[8].id)
        _ = shelf.handle(key(kVK_RightArrow, "\u{f703}"))
        try check(shelf.selectedIndex == 8, "预览最后一张时向右停在末尾")
        _ = shelf.handle(key(kVK_ForwardDelete, "\u{f728}"))
        await reopened.flush()
        try check(shelf.previewing && shelf.selectedIndex == 7 && reopened.entries.count == 8, "删除末条后继续预览前一张")
        _ = shelf.handle(key(kVK_Space, " "))
        try check(!shelf.previewing && shelf.selectedIndex == 7, "空格返回列表时保留选择")
        outputs.removeAll()
        reopened.remember(sample)
        _ = shelf.handle(copyKey)
        reopened.setEnabled(false)
        reopened.remember(updated)
        await shelf.waitForSelection()
        await reopened.flush()
        try check(try outputs.isEmpty && reopened.entries.isEmpty && FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty,
                  "关闭时清空，取消排队的复制和写入")

        let suite = "PinShotChecks.history.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CheckFailure("历史设置域") }
        defer { defaults.removePersistentDomain(forName: suite) }
        let gatedFolder = FileManager.default.temporaryDirectory.appending(path: "PinShotGated-\(UUID())")
        defer { try? FileManager.default.removeItem(at: gatedFolder) }
        let gated = ShotHistory(directory: gatedFolder, preferences: defaults)
        gated.remember(sample)
        await gated.flush()
        try check(gated.entries.count == 1 && defaults.object(forKey: "history.enabled") == nil,
                  "默认保留最近贴图但未改写偏好")
        gated.setEnabled(false)
        await gated.flush()
        gated.remember(sample)
        await gated.flush()
        let reloaded = ShotHistory(directory: gatedFolder, preferences: defaults)
        await reloaded.flush()
        try check(reloaded.enabled == false && reloaded.entries.isEmpty && defaults.bool(forKey: "history.enabled") == false,
                  "关闭偏好被记住且不会恢复或写入")
        reloaded.setEnabled(true)
        var maskedEdits = ImageEdits(sample)
        maskedEdits.add(.cover, [CGPoint(x: 60, y: 60), CGPoint(x: 140, y: 140)], width: 4)
        let masked = try maskedEdits.render()
        reloaded.remember(masked)
        await reloaded.flush()
        let maskedBack = try await reloaded.image(masked.id)
        let hidden = NSBitmapImageRep(cgImage: maskedBack.image).colorAt(x: 200, y: 200)?.usingColorSpace(.deviceRGB)
        try check(reloaded.entries.count == 1 && hidden?.redComponent == 0 && hidden?.blueComponent == 0,
                  "历史保存最终遮挡像素")
        let maskedPNG = try await reloaded.png(masked.id)
        try maskedPNG.copy(to: board)
        let flattened = try await Shot.read(from: board)
        let pixel = NSBitmapImageRep(cgImage: flattened.image).colorAt(x: 200, y: 200)?.usingColorSpace(.deviceRGB)
        try check(pixel?.redComponent == 0 && pixel?.greenComponent == 0 && pixel?.blueComponent == 0 &&
                  pixel?.alphaComponent == 1, "从记录直接复制的 PNG 已合入不透明遮挡")
        let maskedFile = gatedFolder.appending(path: masked.id.uuidString + ".png")
        let mode = (try FileManager.default.attributesOfItem(atPath: maskedFile.path)[.posixPermissions] as? Int) ?? 0
        let folderMode = (try FileManager.default.attributesOfItem(atPath: gatedFolder.path)[.posixPermissions] as? Int) ?? 0
        let excluded = try gatedFolder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        try check(mode == 0o600 && folderMode == 0o700 && excluded == true, "历史目录与文件仅当前用户可读并排除备份")
        try Data("broken".utf8).write(to: maskedFile)
        let corrupted = try? await reloaded.png(masked.id)
        try check(corrupted == nil, "历史文件损坏后不交付无效的复制或另存数据")

        let cleanup = FileManager.default.temporaryDirectory.appending(path: "PinShotCleanup-\(UUID())")
        defer { try? FileManager.default.removeItem(at: cleanup) }
        try FileManager.default.createDirectory(at: cleanup, withIntermediateDirectories: true)
        let png = try sample.png()
        for _ in 0..<11 { try png.write(to: cleanup.appending(path: "\(UUID().uuidString).png")) }
        let bad = UUID()
        try Data("not a png".utf8).write(to: cleanup.appending(path: "\(bad.uuidString).png"))
        let pruned = ShotHistory(directory: cleanup)
        await pruned.flush()
        let remaining = try FileManager.default.contentsOfDirectory(atPath: cleanup.path)
        try check(pruned.entries.count == 10 && remaining.count == 10 && !remaining.contains(bad.uuidString + ".png"),
                  "启动时清理损坏文件并限制为十条")
    }
}
