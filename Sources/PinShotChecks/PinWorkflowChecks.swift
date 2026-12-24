import AppKit
import Carbon.HIToolbox
import PinShotKit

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
        press(kVK_ANSI_6, "6")
        guard let cover = pin.editor else { throw CheckFailure("按数字直接进入标注") }
        draw(cover, from: CGPoint(x: 30, y: 60), to: CGPoint(x: 90, y: 90))
        pins.toggle()
        try check(pin.toolsView?.window?.isVisible == false, "隐藏时工具不残留")
        pins.toggle()
        try check(pin.toolsView?.window?.isVisible == true, "恢复时继续编辑")
        press(kVK_Return, "\r")
        await pin.waitForRender()
        let pixel = NSBitmapImageRep(cgImage: pin.shot.image).colorAt(x: 140, y: 200)?.usingColorSpace(.deviceRGB)
        try check(pin.editor == nil && pin.shot.id == shot.id && pixel?.redComponent == 0, "按原像素合成遮挡并保留记录标识")
        try check(pin.frame == frame && abs(pin.alphaValue - 0.7) < 0.01, "完成后保留缩放和透明度")

        let textShot = try gradient(size: CGSize(width: 600, height: 400))
        let textPin = pins.add(textShot, frame: frame.offsetBy(dx: -400, dy: 0))
        _ = textPin.performKeyEquivalent(with: key(kVK_ANSI_4, "4"))
        guard let textEditor = textPin.editor else { throw CheckFailure("贴图文字工具") }
        try check(textEditor.tool == .text, "贴图内按数字进入文字工具")
        textEditor.mouseDown(with: mouse(.leftMouseDown, textEditor.convert(CGPoint(x: 150, y: 120), to: nil)))
        guard let input = textEditor.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw CheckFailure("直接在贴图上输入文字")
        }
        try check(textPin.firstResponder is NSTextView, "贴图文字输入获取键盘焦点")
        try check(textPin.performKeyEquivalent(with: key(kVK_ANSI_V, "v", .command)) && textEditor.isTyping,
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
        var picked: Shot?
        let shelf = HistoryPanel(history: reopened) { image, _ in picked = image }
        defer { shelf.close() }
        if let view = shelf.contentView { try renderIfRequested(view, name: "history") }
        _ = shelf.handle(key(kVK_RightArrow, "\u{f703}"))
        _ = shelf.handle(key(kVK_DownArrow, "\u{f701}"))
        try check(shelf.selectedIndex == 6, "键盘选择下一行")
        _ = shelf.handle(key(kVK_ANSI_0, "0"))
        await shelf.waitForSelection()
        try check(picked?.id == inputs[1].id && picked?.image.width == 640 && picked?.size == sample.size,
                  "0 键取出第十张原图及倍率")
        let id = inputs[1].id
        let updated = try self.sample()
        reopened.remember(Shot(updated.image, size: updated.size, id: id))
        await reopened.flush()
        let restored = try await reopened.image(id)
        try check(restored.image.width == 1200 && reopened.entries.first?.id == id && reopened.entries.count == 10,
                  "更新标注替换原记录并置顶")
        reopened.remove(id)
        await reopened.flush()
        try check(reopened.entries.count == 9 && !FileManager.default.fileExists(atPath: folder.appending(path: id.uuidString + ".png").path),
                  "删除单条并清理文件")
        reopened.remember(sample)
        reopened.setEnabled(false)
        reopened.remember(updated)
        await reopened.flush()
        try check(try reopened.entries.isEmpty && FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty,
                  "关闭时清空，排队写入不会复活")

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
        let maskedFile = gatedFolder.appending(path: masked.id.uuidString + ".png")
        let mode = (try FileManager.default.attributesOfItem(atPath: maskedFile.path)[.posixPermissions] as? Int) ?? 0
        let folderMode = (try FileManager.default.attributesOfItem(atPath: gatedFolder.path)[.posixPermissions] as? Int) ?? 0
        let excluded = try gatedFolder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup
        try check(mode == 0o600 && folderMode == 0o700 && excluded == true, "历史目录与文件仅当前用户可读并排除备份")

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
