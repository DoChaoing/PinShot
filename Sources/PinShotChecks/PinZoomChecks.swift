import AppKit
import Carbon.HIToolbox
import PinShotKit

// A pin-local gesture for touchpad properties CGEvent doesn't let us set.
private final class TouchpadEvent: NSEvent {
    weak var pin: NSWindow?
    var pinch: CGFloat?
    override var window: NSWindow? { pin }
    override var type: NSEvent.EventType { pinch == nil ? .scrollWheel : .magnify }
    override var locationInWindow: CGPoint { CGPoint(x: 100, y: 80) }
    override var phase: NSEvent.Phase { .changed }
    override var momentumPhase: NSEvent.Phase { [] }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var isDirectionInvertedFromDevice: Bool { true }
    override var scrollingDeltaX: CGFloat { 0 }
    override var scrollingDeltaY: CGFloat { -12 }
    override var magnification: CGFloat { pinch ?? 0 }
}

extension Checks {
    static func pinZoom() throws {
        let shot = try sample()
        let frame = CGRect(x: -90000, y: -90000, width: 600, height: 400)
        let pin = PinPanel(shot: shot, frame: frame)
        pin.orderFrontRegardless()
        defer { pin.close() }
        let point = CGPoint(x: frame.maxX - 25, y: frame.maxY - 22)
        // Send only to the offscreen panel. No system event posting or input monitoring.
        func wheel(_ y: Int32, x: Int32 = 0, precise: Bool = false, option: Bool = false,
                   momentum: Bool = false, fraction: Int64 = 0, at anchor: CGPoint? = nil) throws {
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line,
                                   wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0) else {
                throw CheckFailure("构造滚轮事件")
            }
            let location = anchor ?? CGPoint(x: pin.frame.midX, y: pin.frame.midY)
            cg.location = CGPoint(x: location.x, y: NSScreen.screens[0].frame.maxY - location.y)
            cg.flags = option ? .maskAlternate : []
            if momentum { cg.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2) }
            if fraction != 0 { cg.setIntegerValueField(.scrollWheelEventFixedPtDeltaAxis1, value: fraction) }
            guard let event = NSEvent(cgEvent: cg) else { throw CheckFailure("读取滚轮事件") }
            pin.sendEvent(event)
        }
        pin.contentView?.mouseEntered(with: mouse(.mouseMoved, .zero))
        try wheel(2, at: point)
        try check(pin.frame.width > frame.width && abs(pin.frame.maxX - point.x - 25 * pin.scale) <= 1,
                  "悬停按钮处滚轮放大，指针对准的图像位置不变")
        try check(pin.contentView?.layer?.bounds.size == pin.frame.size &&
                  pin.contentView?.layer?.contents as AnyObject? === shot.image, "窗口与原始图片图层一起缩放")
        try wheel(-2, at: point)
        try check(pin.frame == frame, "相反方向等量滚动恢复原位")
        try wheel(-1, option: true)
        try check(pin.frame == frame && pin.alphaValue < 1, "⌥ 滚动仅改变不透明度")
        try wheel(2, x: 20, precise: true)
        try wheel(-20, precise: true, momentum: true)
        pin.flushZoom()
        try check(pin.frame == frame, "贴图缩放忽略横向滚动和惯性")

        let gesture = TouchpadEvent()
        gesture.pin = pin
        pin.sendEvent(gesture)
        try check(pin.scale > 1, "自然滚动开启时双指向上仍放大")
        gesture.pinch = -0.2
        pin.sendEvent(gesture)
        pin.flushZoom()
        try check(pin.scale < 1 && pin.shot.image === shot.image, "双指捏合缩小且保留原像素")

        pin.zoom(to: 0.3)
        for _ in 0..<12 {
            try wheel(0, precise: true, fraction: -512)
            pin.flushZoom()
        }
        try check(pin.frame.width < 180, "逐帧不足一点的滚动可累积缩小")
        for _ in 0..<20 { try wheel(-50, precise: true) }
        pin.flushZoom()
        try check(pin.frame.size == CGSize(width: 160, height: 107), "贴图缩到可操作的最小尺寸即停止")
        for _ in 0..<10 { try wheel(-50, precise: true) }
        try wheel(12, precise: true)
        pin.flushZoom()
        try check(pin.frame.width > 160, "到下限后立即反向放大，不积压无效输入")
        pin.zoom(to: 0.01)
        let minimum = pin.frame
        _ = pin.performKeyEquivalent(with: key(kVK_ANSI_Minus, "-", .command))
        try check(pin.frame == minimum, "键盘缩小遵守同一下限")
        _ = pin.performKeyEquivalent(with: key(kVK_ANSI_Equal, "=", [.command, .shift]))
        try check(pin.frame.width > minimum.width, "⌘+ 可从最小尺寸放大")
        _ = pin.performKeyEquivalent(with: key(kVK_ANSI_0, "0", .command))
        try check(pin.frame.size == shot.size, "缩放后 ⌘0 恢复原始大小")

        func smallest(_ width: CGFloat, _ height: CGFloat) -> CGSize {
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            return PinGeometry.zoom(rect, natural: rect.size, scale: 0.001, anchor: .zero).size
        }
        try check(smallest(80, 30) == CGSize(width: 80, height: 30), "小图保留原大小，不强制放大")
        try check(smallest(900, 1600).width >= 112 && smallest(1600, 900).height >= 84,
                  "横竖贴图给悬停工具和缩放提示留出空间")
        try check(smallest(4000, 200) == CGSize(width: 360, height: 18), "细长贴图仍可等比缩小")
        let smallCrop = CGRect(x: 4, y: 8, width: 72, height: 36)
        try check(PinGeometry.zoom(smallCrop, natural: CGSize(width: 144, height: 72), scale: 0.1,
                                   anchor: .zero) == smallCrop, "已缩小的局部裁剪向下滚动不会反向放大")

        pin.beginEditing(.crop)
        guard let editor = pin.editor else { throw CheckFailure("进入原位标注") }
        editor.mouseDown(with: mouse(.leftMouseDown, editor.convert(CGPoint(x: 80, y: 50), to: nil)))
        try wheel(-2)
        try check(pin.frame.size == shot.size, "标注拖动中忽略缩放")
        editor.mouseUp(with: mouse(.leftMouseUp, editor.convert(CGPoint(x: 380, y: 250), to: nil)))
        let crop = pin.frame
        try wheel(2)
        try check(crop.width == 300 && pin.frame.width > 300 && pin.frame.width < 400 &&
                  editor.imageFrame.size == pin.frame.size && editor.edits.visible.size == crop.size,
                  "原位裁剪后按可见区域缩放，不改变裁剪数据")
        _ = pin.performKeyEquivalent(with: key(kVK_ANSI_0, "0", .command))
        try check(pin.frame == crop, "原位标注时 ⌘0 恢复裁剪区域的原始大小")
        pin.cancelOperation(nil)
        try check(pin.frame.size == shot.size && pin.shot.image === shot.image, "取消原位标注还原未裁剪原图")
        pin.beginEditing(.text)
        guard let text = pin.editor else { throw CheckFailure("启动贴图文字标注") }
        text.mouseDown(with: mouse(.leftMouseDown, text.convert(CGPoint(x: 60, y: 70), to: nil)))
        let typing = pin.frame
        try wheel(-2)
        try check(text.isTyping && pin.frame == typing, "文字输入期间滚动保留草稿和贴图大小")
        pin.cancelOperation(nil)
        pin.cancelOperation(nil)
    }
}
