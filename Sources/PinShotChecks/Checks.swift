import AppKit
import PinShotKit

struct CheckFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

@MainActor
@main
struct Checks {
    static var passed = 0

    static func check(_ value: @autoclosure () throws -> Bool, _ label: String) throws {
        guard try value() else { throw CheckFailure(label) }
        passed += 1
    }

    static func main() async {
        do {
            _ = NSApplication.shared
            if CommandLine.arguments.contains("--benchmark") {
                try await benchmark()
                return
            }
            try geometry()
            try await images()
            try overlay()
            try inlineEditing()
            try menuGlyph()
            try pins()
            try pinZoom()
            try await pinEditing()
            try await recentShots()
            try swipe()
            try loginItems()
            try editRendering()
            try await editor()
            try await shortcuts()
            try menus()
            print("PinShot: \(passed) 项检查通过")
        } catch {
            print("检查失败：\(error)")
            exit(1)
        }
    }

    static func geometry() throws {
        let display = CaptureGeometry(screen: CGRect(x: -1440, y: -160, width: 1440, height: 900),
                                      pixels: CGSize(width: 2880, height: 1800))
        let rect = CGRect(x: 40, y: 100, width: 180, height: 120)
        try check(display.pixelRect(rect) == CGRect(x: 80, y: 200, width: 360, height: 240), "Retina 像素")
        try check(display.pinFrame(rect) == CGRect(x: -1400, y: 520, width: 180, height: 120), "副屏坐标")
        try check(display.pixelRect(CGRect(x: -1, y: 899, width: 5, height: 20)) ==
                  CGRect(x: 0, y: 1798, width: 8, height: 2), "边界裁剪")
        try check(display.pixelRect(.zero) == nil, "空选区")
        var selection = Selection(size: CGSize(width: 300, height: 300))
        selection.begin(CGPoint(x: 220, y: 220))
        selection.end(CGPoint(x: 40, y: 100))
        try check(selection.rect == rect, "反向框选")
        selection.begin(CGPoint(x: 100, y: 130))
        selection.end(CGPoint(x: 350, y: 240))
        try check(selection.rect == CGRect(x: 120, y: 180, width: 180, height: 120), "移动不越界")
        selection.begin(CGPoint(x: 120, y: 180))
        selection.end(CGPoint(x: 200, y: 200))
        try check(selection.rect == CGRect(x: 200, y: 200, width: 100, height: 100), "角点缩放")
        selection.begin(CGPoint(x: 30, y: 30))
        selection.end(CGPoint(x: 30, y: 30))
        try check(selection.rect == CGRect(x: 200, y: 200, width: 100, height: 100), "在选区外误点保留原选区")
        selection.begin(CGPoint(x: 203, y: 220))
        selection.end(CGPoint(x: 183, y: 230))
        try check(selection.rect == CGRect(x: 180, y: 200, width: 120, height: 100), "拖动整条边，按抓取偏移调整宽度")
        selection.begin(CGPoint(x: 182, y: 202))
        selection.end(CGPoint(x: 182, y: 202))
        try check(selection.rect?.origin == CGPoint(x: 180, y: 200), "点控制点不改变选区")
        let zoom = PinGeometry.zoom(rect, natural: rect.size, scale: 2, anchor: CGPoint(x: 80, y: 130))
        try check(zoom == CGRect(x: 0, y: 70, width: 360, height: 240), "以指针为中心缩放")
        let fit = PinGeometry.fitted(CGSize(width: 1440, height: 900), near: .zero, in: rect)
        try check(rect.contains(fit) && fit.width == 144, "剪贴板贴图适应屏幕")
    }

    // Entirely synthetic, with a red upper half and a blue lower half.
    static func sample() throws -> Shot {
        guard let ctx = CGContext(data: nil, width: 1200, height: 800, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CheckFailure("创建位图") }
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 400, width: 1200, height: 400))
        ctx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 400))
        guard let image = ctx.makeImage() else { throw CheckFailure("生成图片") }
        return Shot(image, size: CGSize(width: 600, height: 400))
    }

    static func images() async throws {
        let sample = try sample()
        let upper = try sample.cropped(to: CGRect(x: 8, y: 3, width: 100, height: 75))
        let lower = try sample.cropped(to: CGRect(x: 8, y: 310, width: 100, height: 75))
        let full = try sample.cropped(to: CGRect(origin: .zero, size: sample.size))
        try check(full.image === sample.image, "全图裁剪不重复分配像素")
        try check(upper.image.width == 200 && upper.image.height == 150, "裁剪尺寸")
        func color(_ shot: Shot) -> NSColor? {
            NSBitmapImageRep(cgImage: shot.image).colorAt(x: 20, y: 20)?.usingColorSpace(.deviceRGB)
        }
        try check((color(upper)?.redComponent ?? 0) > 0.95, "顶部为红色")
        try check((color(lower)?.blueComponent ?? 0) > 0.95, "底部为蓝色")
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: path) }
        try upper.save(to: path)
        let restored = try Shot.decode(Data(contentsOf: path))
        try check(restored.size == upper.size && restored.image.width == 200, "PNG 写入、读回及 DPI")
        try check((try? Shot.decode(Data([0, 1]))) == nil, "非法图片")
        let scratch = NSPasteboard.withUniqueName()
        defer { scratch.releaseGlobally() }
        let empty = try? await Shot.read(from: scratch)
        try check(empty == nil, "空的专用测试粘贴板")
        let pending = try lower.copy(to: scratch)
        try check(NSImage(pasteboard: scratch) != nil, "编码完成前立即粘贴可读")
        let completed = try await pending.value
        try check(completed, "后台 PNG 编码成功")
        let pasted = try await Shot.read(from: scratch)
        try check((color(pasted)?.blueComponent ?? 0) > 0.95, "专用测试粘贴板 PNG 往返")
        let superseded = try sample.copy(to: scratch)
        let latest = try upper.copy(to: scratch)
        let first = try await superseded.value
        let second = try await latest.value
        try check(!first && second, "过期的编码任务不覆盖后一次复制")
        let last = try await Shot.read(from: scratch)
        try check((color(last)?.redComponent ?? 0) > 0.95, "快速连续复制保留最后图片")
        let tiff = NSBitmapImageRep(cgImage: upper.image).tiffRepresentation
        scratch.prepareForNewContents(with: .currentHostOnly)
        scratch.setData(tiff, forType: .tiff)
        let converted = try await Shot.read(from: scratch)
        try check((color(converted)?.redComponent ?? 0) > 0.95, "粘贴 TIFF")
    }
}
