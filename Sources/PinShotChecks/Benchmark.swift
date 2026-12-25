import AppKit
import PinShotKit
import QuartzCore

extension Checks {
    static func gradient(size: CGSize) throws -> Shot {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let w = size.width * 2, h = size.height * 2
        guard let ctx = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                      CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw CheckFailure("创建渐变素材") }
        let colors = [CGColor(red: 0.95, green: 0.57, blue: 0.40, alpha: 1),
                      CGColor(red: 0.58, green: 0.48, blue: 0.80, alpha: 1),
                      CGColor(red: 0.15, green: 0.29, blue: 0.59, alpha: 1)]
        let sky = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 0.47, 1])!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h * 0.2), end: CGPoint(x: w * 0.85, y: h),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.setFillColor(red: 1, green: 0.90, blue: 0.75, alpha: 0.96)
        ctx.fillEllipse(in: CGRect(x: w * 0.24, y: h * 0.49, width: h * 0.21, height: h * 0.21))
        for i in 0..<5 {
            let t = CGFloat(i)
            ctx.beginPath()
            ctx.move(to: .zero)
            for x in 0...800 {
                let u = CGFloat(x) / 800
                let height = 0.44 - t * 0.074 + 0.12 * sin(5 * u - t * 1.2 + 3) + 0.034 * sin(16 * u - t)
                ctx.addLine(to: CGPoint(x: w * u, y: h * height))
            }
            ctx.addLine(to: CGPoint(x: w, y: 0))
            ctx.setFillColor(red: 0.33 - t * 0.07, green: 0.29 - t * 0.04, blue: 0.61 - t * 0.08, alpha: 0.88)
            ctx.fillPath()
        }
        guard let image = ctx.makeImage() else { throw CheckFailure("生成渐变素材") }
        return Shot(image, size: size)
    }

    // Force the same offscreen window updates on each sample. This measures the calling
    // thread up to submission to Core Animation, not display refresh or GPU completion.
    static func benchmark() async throws {
        let shot = try gradient(size: CGSize(width: 1920, height: 1080))
        let frame = CGRect(origin: CGPoint(x: -90000, y: -90000), size: shot.size)
        let panel = CapturePanel(shot: shot, frame: frame) { _, _ in }
        panel.orderFrontRegardless()
        defer { panel.close() }
        let canvas = panel.canvas
        canvas.mouseDown(with: mouse(.leftMouseDown, CGPoint(x: 160, y: 950)))
        print("合成图 \(shot.image.width) × \(shot.image.height)，窗口倍率 \(panel.backingScaleFactor)")
        measure("拖动选区") { index in
            let point = CGPoint(x: 1160 + index * 5, y: 90 + index * 2)
            canvas.mouseDragged(with: mouse(.leftMouseDragged, point))
            panel.displayIfNeeded()
            CATransaction.flush()
        }
        panel.orderOut(nil)
        let pin = PinPanel(shot: shot, frame: frame)
        pin.orderFrontRegardless()
        defer { pin.close() }
        measure("贴图缩放") { index in
            pin.zoom(to: 0.50 + CGFloat(index) * 0.004)
            pin.displayIfNeeded()
            CATransaction.flush()
        }
        try measure("全图 PNG 编码", count: 8) { _ in
            _ = try shot.png()
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var startup: [Double] = []
        for index in -2..<8 {
            let start = CACurrentMediaTime()
            let copy = try shot.copy(to: board)
            if index >= 0 { startup.append((CACurrentMediaTime() - start) * 1000) }
            guard try await copy.value else { throw CheckFailure("复制基准测试") }
        }
        report("复制提交（不含后台编码）", samples: startup)
        try await historyCopy(shot, to: board)
    }

    // Compare time until PNG bytes are ready on the same private pasteboard.
    // Both paths read the same file, without creating a pin or recording it again.
    private static func historyCopy(_ shot: Shot, to board: NSPasteboard) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "PinShotBenchmark-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let history = ShotHistory(directory: folder)
        history.remember(shot)
        await history.flush()
        var encoded: [Double] = [], direct: [Double] = []
        for index in -2..<8 {
            let start = CACurrentMediaTime()
            let image = try await history.image(shot.id)
            let copy = try image.copy(to: board)
            guard try await copy.value else { throw CheckFailure("历史图片重新编码") }
            let middle = CACurrentMediaTime()
            let png = try await history.png(shot.id)
            try png.copy(to: board)
            let end = CACurrentMediaTime()
            if index >= 0 {
                encoded.append((middle - start) * 1000)
                direct.append((end - middle) * 1000)
            }
        }
        report("历史复制（解码后重新编码）", samples: encoded)
        report("历史复制（直接使用 PNG）", samples: direct)
    }

    static func measure(_ name: String, count: Int = 80, _ action: (Int) throws -> Void) rethrows {
        var samples: [Double] = []
        for index in -5..<count {
            let start = CACurrentMediaTime()
            try autoreleasepool { try action(index) }
            if index >= 0 { samples.append((CACurrentMediaTime() - start) * 1000) }
        }
        report(name, samples: samples)
    }

    private static func report(_ name: String, samples: [Double]) {
        let ordered = samples.sorted()
        let count = ordered.count
        print("\(name) (\(count)) " + String(format: "中位 %.3f ms，P95 %.3f ms",
                                            ordered[count / 2], ordered[Int(ceil(0.95 * Double(count))) - 1]))
    }
}
