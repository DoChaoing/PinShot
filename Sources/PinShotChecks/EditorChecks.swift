import AppKit
import Carbon.HIToolbox
import PinShotKit
import ServiceManagement

extension Checks {
    static func loginItems() throws {
        final class Stub {
            var status = SMAppService.Status.notRegistered
            var changes: [Bool] = []
            var fail = false
        }
        let stub = Stub()
        let login = LoginItem(read: { stub.status }) { enable in
            stub.changes.append(enable)
            if stub.fail { throw CheckFailure("模拟系统拒绝") }
            stub.status = enable ? .enabled : .notRegistered
        }
        try check(login.status == .notRegistered && stub.changes.isEmpty, "打开设置不注册登录项")
        login.setEnabled(true)
        login.setEnabled(true)
        try check(login.status == .enabled && stub.changes == [true], "启用登录项及重复点击")
        stub.status = .requiresApproval
        login.refresh()
        login.setEnabled(true)
        try check(login.status == .requiresApproval && stub.changes == [true], "待批准时不重复注册")
        login.setEnabled(false)
        try check(login.status == .notRegistered && stub.changes == [true, false], "移除待批准的登录项")
        stub.fail = true
        login.setEnabled(true)
        try check(login.status == .notRegistered && login.failure != nil, "注册失败不显示为已启用")
        stub.status = .enabled
        login.refresh()
        try check(login.status == .enabled && login.failure == nil, "同步用户从系统设置做出的更改")
        stub.fail = false
        login.setEnabled(false)
        try check(login.status == .notRegistered, "停用登录项")
    }

    static func editRendering() throws {
        let source = try sample()
        var edits = ImageEdits(source)
        try check(try edits.render().image === source.image, "未编辑时无损复用图片")
        edits.add(.rectangle, [CGPoint(x: 30, y: 40), CGPoint(x: 160, y: 130)], color: .green, width: 6)
        edits.add(.pen, [CGPoint(x: 300, y: 80), CGPoint(x: 400, y: 80)], color: .white, width: 5)
        edits.add(.arrow, [CGPoint(x: 310, y: 240), CGPoint(x: 390, y: 240)], color: .red, width: 3)
        edits.add(.text, [CGPoint(x: 24, y: 255)], color: .white, width: 4, text: "中文 PinShot")
        let annotated = try edits.render()
        let bitmap = NSBitmapImageRep(cgImage: annotated.image)
        func color(_ x: Int, _ y: Int) -> NSColor {
            bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
        }
        try check(color(2, 2).redComponent > 0.95 && color(2, 700).blueComponent > 0.95, "导出图片方向")
        try check(color(60, 160).greenComponent > 0.65, "矩形位置")
        try check(color(680, 160).greenComponent > 0.9, "画笔路径")
        try check(color(700, 480).redComponent > 0.9, "箭头位置")
        let whiteText = stride(from: 48, to: 280, by: 3).contains { x in
            stride(from: 510, to: 568, by: 3).contains { color(x, $0).redComponent > 0.95 }
        }
        try check(whiteText, "中英文文字渲染")
        edits.add(.crop, [CGPoint(x: 190, y: 156), CGPoint(x: 20, y: 20)])
        let crop = try edits.render()
        try check(crop.image.width == 340 && crop.image.height == 272, "反向裁剪保留双倍像素")
        let rendered = NSBitmapImageRep(cgImage: crop.image)
        try check(rendered.colorAt(x: 20, y: 90)!.usingColorSpace(.deviceRGB)!.greenComponent > 0.65,
                  "裁剪后标注坐标正确")
        edits.undo()
        try check(edits.canRedo && edits.visible.size == source.size, "撤销裁剪")
        edits.redo()
        try check(edits.visible.size == crop.size, "重做裁剪")
        edits.undo()
        edits.add(.mosaic, [CGPoint(x: 290, y: 50), CGPoint(x: 450, y: 155)])
        let covered = NSBitmapImageRep(cgImage: try edits.render().image)
        try check(covered.colorAt(x: 680, y: 160)!.usingColorSpace(.deviceRGB)!.greenComponent < 0.1,
                  "马赛克覆盖之前的标注")
        try check(!edits.canRedo, "新增操作清空重做分支")
        edits.add(.cover, [CGPoint(x: 30.2, y: 15.2), CGPoint(x: 90, y: 70)])
        edits.add(.mosaic, [.zero, CGPoint(x: 100, y: 100)])
        let export = try Shot.decode(edits.render().png())
        let hidden = NSBitmapImageRep(cgImage: export.image).colorAt(x: 60, y: 30)!.usingColorSpace(.deviceRGB)!
        try check(hidden.redComponent < 0.01 && hidden.alphaComponent == 1, "黑块向外取整，后续马赛克不暴露原图")
        try check(try Shot.decode(annotated.png()).size == source.size, "编辑后 PNG 保留 DPI")
    }

    static func editor() async throws {
        let shot = try gradient(size: CGSize(width: 720, height: 400))
        var commits = 0
        let window = EditorWindow(shot: shot) { _, _ in commits += 1 }
        guard let root = window.contentView else { throw CheckFailure("创建编辑窗口") }
        window.setFrameOrigin(CGPoint(x: -90000, y: -90000))
        root.layoutSubtreeIfNeeded()
        let canvas = window.canvas
        try check(canvas.window === window && canvas.imageFrame.width > 300, "编辑器画布布局")
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            let local = CGPoint(x: canvas.imageFrame.minX + x * canvas.imageFrame.width,
                                y: canvas.imageFrame.minY + y * canvas.imageFrame.height)
            return mouse(type, canvas.convert(local, to: nil))
        }
        canvas.select(.arrow)
        canvas.mouseDown(with: event(.leftMouseDown, 0.57, 0.22))
        canvas.mouseDragged(with: event(.leftMouseDragged, 0.47, 0.29))
        canvas.mouseUp(with: event(.leftMouseUp, 0.38, 0.35))
        try check(canvas.edits.canUndo, "箭头拖动提交")
        canvas.select(.text)
        canvas.mouseDown(with: event(.leftMouseDown, 0.55, 0.12))
        guard let field = canvas.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw CheckFailure("点击画布输入文字")
        }
        field.stringValue = "落日"
        canvas.select(.arrow)
        try renderIfRequested(root, name: "editor")
        canvas.select(.crop)
        canvas.mouseDown(with: event(.leftMouseDown, 0.1, 0.1))
        canvas.mouseUp(with: event(.leftMouseUp, 0.9, 0.9))
        try check(canvas.edits.visible.size == CGSize(width: 576, height: 320), "缩放画布映射回原始图片")
        _ = window.performKeyEquivalent(with: key(kVK_ANSI_Z, "z", .command))
        try check(canvas.edits.visible.size == shot.size, "编辑器 ⌘Z")
        _ = window.performKeyEquivalent(with: key(kVK_ANSI_Z, "Z", [.command, .shift]))
        try check(canvas.edits.visible.width == 576, "编辑器 ⇧⌘Z")
        let large = try gradient(size: CGSize(width: 1440, height: 900))
        let largeWindow = EditorWindow(shot: large) { _, _ in }
        largeWindow.setFrameOrigin(CGPoint(x: -90000, y: -90000))
        largeWindow.contentView?.layoutSubtreeIfNeeded()
        let largeCanvas = largeWindow.canvas
        let largeFrame = largeCanvas.imageFrame
        let largeBounds = largeCanvas.bounds
        try check(largeFrame.width <= largeBounds.width - 40 && largeFrame.height <= largeBounds.height - 40 &&
                  abs(largeFrame.midX - largeBounds.midX) < 1 &&
                  abs(largeFrame.width / largeFrame.height - 1.6) < 0.01,
                  "独立编辑器大图完整适应窗口")
        largeCanvas.select(.crop)
        func largeEvent(_ type: NSEvent.EventType, _ fx: CGFloat, _ fy: CGFloat) -> NSEvent {
            let local = CGPoint(x: largeFrame.minX + fx * largeFrame.width, y: largeFrame.minY + fy * largeFrame.height)
            return mouse(type, largeCanvas.convert(local, to: nil))
        }
        largeCanvas.mouseDown(with: largeEvent(.leftMouseDown, 0.1, 0.1))
        largeCanvas.mouseDragged(with: largeEvent(.leftMouseDragged, 0.9, 0.9))
        largeCanvas.mouseUp(with: largeEvent(.leftMouseUp, 0.9, 0.9))
        try check(largeCanvas.edits.visible.size == CGSize(width: 1152, height: 720), "缩放显示时大图裁剪仍对应原始坐标")
        largeCanvas.select(.text)
        let center = CGPoint(x: largeCanvas.imageFrame.midX, y: largeCanvas.imageFrame.midY)
        largeCanvas.mouseDown(with: mouse(.leftMouseDown, largeCanvas.convert(center, to: nil)))
        guard let draft = largeCanvas.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw CheckFailure("裁剪后输入文字")
        }
        largeWindow.setContentSize(CGSize(width: 680, height: 450))
        largeWindow.contentView?.layoutSubtreeIfNeeded()
        try check(largeCanvas.isTyping && abs(draft.frame.minX - largeCanvas.imageFrame.midX) < 1 &&
                  abs(draft.frame.minY - largeCanvas.imageFrame.midY) < 1, "窗口缩放时文字输入框跟随原图位置")
        largeWindow.close()

        window.cancelOperation(nil)
        try check(commits == 0, "取消不提交原图")
        let commit = EditorWindow(shot: shot) { _, _ in commits += 1 }
        await withCheckedContinuation { continuation in
            commit.onClose = { _ in continuation.resume() }
            _ = commit.performKeyEquivalent(with: key(kVK_ANSI_T, "t", .command))
        }
        try check(commits == 1, "⌘T 提交后关闭编辑器")
    }
}
