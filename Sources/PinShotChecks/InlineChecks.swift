import AppKit
import Carbon.HIToolbox
import PinShotKit

extension Checks {
    static func captureButton(in view: CaptureView, named name: String) throws -> NSButton {
        let buttons = view.subviews.filter { !$0.isHidden }.flatMap(\.subviews).compactMap { $0 as? NSButton }
        guard let button = buttons.first(where: { $0.title == name }) else { throw CheckFailure("缺少按钮：\(name)") }
        return button
    }

    static func inlineEditing() throws {
        let shot = try gradient(size: CGSize(width: 930, height: 570))
        let frame = CGRect(origin: CGPoint(x: -90000, y: -90000), size: shot.size)
        var outputs: [(CaptureAction, ImageEdits?)] = []
        let panel = CapturePanel(shot: shot, frame: frame) { outputs.append(($0, $1)) }
        defer { panel.close() }
        let view = panel.canvas
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            mouse(type, view.convert(CGPoint(x: x, y: y), to: nil))
        }
        func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            view.mouseDown(with: event(.leftMouseDown, x, y))
            view.mouseDragged(with: event(.leftMouseDragged, endX, endY))
            view.mouseUp(with: event(.leftMouseUp, endX, endY))
        }
        func click(_ name: String) throws {
            let button = try captureButton(in: view, named: name)
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: view.superview)
            try check(view.hitTest(point) === button, "可直接点击\(name)")
            _ = button.sendAction(button.action, to: button.target)
        }
        drag(90, 62, 820, 410)
        try check(view.subviews.compactMap { $0 as? EditorCanvas }.isEmpty, "框选时不创建标注画布")
        for tool in EditTool.allCases {
            try check(try captureButton(in: view, named: tool.rawValue).image != nil, "直接显示\(tool.rawValue)图标")
        }
        try click("箭头")
        guard let editor = view.subviews.compactMap({ $0 as? EditorCanvas }).first else {
            throw CheckFailure("选区内的编辑画布")
        }
        try check(editor.edits.source.image === shot.image && editor.frame == CGRect(x: 90, y: 62, width: 730, height: 348),
                  "内嵌编辑复用冻结图并对齐选区")
        try click("白色")
        try click("中")
        drag(518, 139, 349, 200)
        try click("文字")
        view.mouseDown(with: event(.leftMouseDown, 506, 98))
        guard let input = view.subviews.compactMap({ $0 as? NSTextField }).first else {
            throw CheckFailure("直接在选区输入文字")
        }
        try check(panel.firstResponder is NSTextView, "文字输入获取键盘焦点")
        try check(!panel.performKeyEquivalent(with: key(kVK_ANSI_1, "1")) && editor.tool == .text, "文字输入不触发工具")
        try check(!panel.performKeyEquivalent(with: key(kVK_ANSI_R, "r")) && editor.tool == .text, "打字时 R 不切换矩形")
        try check(panel.performKeyEquivalent(with: key(kVK_ANSI_A, "a", .command)) && editor.isTyping &&
                  editor.edits.visible == CGRect(x: 90, y: 62, width: 730, height: 348), "文字输入时 ⌘A 只全选文字")
        input.stringValue = "落日余晖"
        try click("矩形")
        try click("橙色")
        try click("细")
        drag(207, 149, 358, 312)
        try check(outputs.isEmpty && editor.edits.canUndo && !editor.edits.canRedo, "原位标注不触发输出")
        try renderIfRequested(view, name: "inline")
        let result = try editor.edits.render()
        try check(result.image.width == 1460 && result.image.height == 696, "选区原始分辨率导出")
        let bitmap = NSBitmapImageRep(cgImage: result.image)
        let edge = bitmap.colorAt(x: 234, y: 300)!.usingColorSpace(.deviceRGB)!
        try check(edge.redComponent > 0.9 && edge.blueComponent < 0.15, "选区偏移后的矩形颜色和位置")
        let text = stride(from: 833, to: 1020, by: 3).contains { x in
            stride(from: 72, to: 134, by: 3).contains {
                (bitmap.colorAt(x: x, y: $0)?.usingColorSpace(.deviceRGB)?.greenComponent ?? 0) > 0.98
            }
        }
        try check(text, "中文标注已合成")
        try click("裁剪")
        drag(665, 342, 154, 85)
        let crop = CGRect(x: 154, y: 85, width: 511, height: 257)
        try check(editor.frame == crop, "原位裁剪更新选区")
        try click("撤销")
        try check(editor.frame.minX == 90 && editor.edits.canRedo, "工具栏撤销")
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_Z, "Z", [.shift, .command]))
        try check(editor.frame == crop, "键盘重做")
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_V, "v"))
        drag(300, 200, 330, 210)
        try check(editor.frame == crop.offsetBy(dx: 30, dy: 10), "标注后移动选区")
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_Z, "z", .command))
        try check(editor.frame == crop, "撤销移动选区")
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_6, "6"))
        try check(editor.tool == .cover, "数字切换工具")
        view.mouseDown(with: event(.leftMouseDown, 170, 140))
        panel.cancelOperation(nil)
        try check(outputs.isEmpty && editor.edits.canRedo, "Esc 取消正在绘制的笔画")
        drag(200, 160, 280, 290)
        try click("贴图")
        guard outputs.count == 1, outputs[0].0 == .pin, let edits = outputs[0].1 else {
            throw CheckFailure("贴图接收完整标注")
        }
        let pin = try edits.render()
        let covered = NSBitmapImageRep(cgImage: pin.image).colorAt(x: 160, y: 210)!.usingColorSpace(.deviceRGB)!
        try check(covered.redComponent == 0 && covered.alphaComponent == 1 && pin.size == crop.size, "贴图导出裁剪和遮挡")
        try inlineOutputs()
        try constrainedDrawing()
        for width: CGFloat in [370, 600, 930] {
            let size = CGSize(width: width, height: 400)
            let small = try gradient(size: size)
            let host = CapturePanel(shot: small, frame: CGRect(origin: frame.origin, size: size)) { _, _ in }
            defer { host.close() }
            let overlay = host.canvas
            overlay.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 2, y: 398)))
            overlay.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: width - 2, y: 2)))
            _ = host.performKeyEquivalent(with: key(kVK_ANSI_1, "1"))
            let main = try captureButton(in: overlay, named: "复制").superview!
            let colors = try captureButton(in: overlay, named: "蓝色").superview!
            try check(overlay.bounds.contains(main.frame) && overlay.bounds.contains(colors.frame) &&
                      !main.frame.intersects(colors.frame), "工具栏和色板不越界 \(width)")
            _ = host.performKeyEquivalent(with: key(kVK_Tab, "\t"))
            try check(main.isHidden && colors.isHidden, "Tab 为贴边标注让出位置")
        }
    }

    private static func constrainedDrawing() throws {
        let source = try sample()
        let frame = CGRect(origin: CGPoint(x: -90000, y: -90000), size: source.size)
        let panel = CapturePanel(shot: source, frame: frame) { _, _ in }
        defer { panel.close() }
        let view = panel.canvas
        func drag(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            view.mouseDown(with: mouse(.leftMouseDown, view.convert(CGPoint(x: x, y: y), to: nil)))
            let end = view.convert(CGPoint(x: endX, y: endY), to: nil)
            view.mouseDragged(with: mouse(.leftMouseDragged, end, flags: .shift))
            view.mouseUp(with: mouse(.leftMouseUp, end, flags: .shift))
        }
        drag(10, 20, 580, 390)
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_A, "a"))
        drag(60, 240, 180, 256)
        drag(300, 340, 240, 390)
        _ = panel.performKeyEquivalent(with: key(kVK_ANSI_3, "3"))
        drag(500, 310, 440, 290)
        guard let editor = view.subviews.compactMap({ $0 as? EditorCanvas }).first else { throw CheckFailure("标注画布") }
        let image = NSBitmapImageRep(cgImage: try editor.edits.render().image)
        func red(_ x: Int, _ y: Int) -> Bool {
            let pixel = image.colorAt(x: (x - 10) * 2, y: (y - 20) * 2)?.usingColorSpace(.deviceRGB)
            return (pixel?.redComponent ?? 0) > 0.9
        }
        try check(red(120, 240) && !red(120, 248), "按住 Shift 画水平箭头")
        try check(red(274, 366) && !red(274, 362), "斜箭头贴近选区边界仍保持 45°")
        try check(red(470, 250) && !red(470, 290), "反向绘制正方形")
    }

    private static func inlineOutputs() throws {
        let source = try sample()
        let frame = CGRect(origin: CGPoint(x: -90000, y: -90000), size: source.size)
        for (command, shortcut) in [(CaptureAction.copy, key(kVK_Return, "\r")),
                                    (.edit, key(kVK_ANSI_E, "e", .command)),
                                    (.save, key(kVK_ANSI_S, "s", .command)),
                                    (.cancel, key(kVK_Escape, "\u{1b}"))] {
            var actions: [CaptureAction] = []
            var output: ImageEdits?
            let panel = CapturePanel(shot: source, frame: frame) { actions.append($0); output = $1 }
            defer { panel.close() }
            let view = panel.canvas
            view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 400, y: 100)))
            view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 100, y: 300)))
            _ = panel.performKeyEquivalent(with: key(kVK_ANSI_1, "1"))
            view.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 160, y: 150)))
            view.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: 240, y: 150)))
            view.mouseUp(with: mouse(.leftMouseUp, CGPoint(x: 270, y: 150)))
            _ = panel.performKeyEquivalent(with: shortcut)
            panel.cancelOperation(nil)
            try check(actions == [command], "标注后命令只执行一次 \(command)")
            if command == .cancel {
                try check(output == nil, "取消不交付图像")
            } else {
                guard let result = try output?.render() else { throw CheckFailure("没有输出编辑结果") }
                let pixels = NSBitmapImageRep(cgImage: result.image)
                let line = pixels.colorAt(x: 220, y: 300)!.usingColorSpace(.deviceRGB)!
                let base = pixels.colorAt(x: 220, y: 350)!.usingColorSpace(.deviceRGB)!
                try check(result.image.width == 600 && result.image.height == 400 && line.redComponent > 0.9 &&
                          base.blueComponent > 0.9 && base.redComponent < 0.05, "保留底图并合成笔迹 \(command)")
            }
        }
    }

    static func menuGlyph() throws {
        let button = NSStatusBarButton(frame: .zero)
        StatusGlyph.configure(button)
        try check(button.toolTip == nil, "菜单栏图钉不弹出悬停提示")
        try check(button.accessibilityLabel() == "PinShot 截图与贴图", "菜单栏图钉保留辅助功能标签")
        guard let symbol = button.image else { throw CheckFailure("菜单栏图标缺失") }
        try check(symbol.isTemplate && symbol.size == CGSize(width: 18, height: 18), "菜单栏使用原生模板图标")
        let sample = NSView(frame: CGRect(x: 0, y: 0, width: 240, height: 56))
        for n in 0...1 {
            let icon = NSImageView(frame: CGRect(x: n * 120, y: 0, width: 120, height: 56))
            icon.wantsLayer = true
            icon.layer?.backgroundColor = CGColor(gray: n == 0 ? 0.96 : 0.1, alpha: 1)
            icon.image = symbol
            icon.imageScaling = .scaleNone
            icon.contentTintColor = n == 0 ? .black : .white
            sample.addSubview(icon)
        }
        try renderIfRequested(sample, name: "status-icon")
    }
}
