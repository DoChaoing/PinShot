import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// A viewfinder and a tilted drawing pin. Draw each representation at its final resolution.
func render(_ pixels: Int, to url: URL) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.scaleBy(x: scale, y: scale)
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 188, cornerHeight: 188, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 24 * scale,
                  color: CGColor(gray: 0, alpha: 0.30))
    ctx.addPath(tile)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(tile)
    ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [
        CGColor(red: 0.03, green: 0.82, blue: 0.79, alpha: 1),
        CGColor(red: 0.04, green: 0.46, blue: 0.91, alpha: 1),
        CGColor(red: 0.19, green: 0.16, blue: 0.73, alpha: 1),
    ] as CFArray, locations: [0, 0.56, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 280, y: 920), end: CGPoint(x: 740, y: 100),
                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.addPath(tile)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.27))
    ctx.setLineWidth(14)
    ctx.strokePath()

    ctx.translateBy(x: 512, y: 512)
    ctx.setLineCap(.round)
    ctx.setLineWidth(pixels < 64 ? 61 : 52)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
    ctx.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 8 * scale,
                  color: CGColor(gray: 0, alpha: 0.18))
    for _ in 0..<4 {
        ctx.move(to: CGPoint(x: -258, y: 128))
        ctx.addArc(tangent1End: CGPoint(x: -258, y: 258), tangent2End: CGPoint(x: -128, y: 258), radius: 76)
        ctx.addLine(to: CGPoint(x: -128, y: 258))
        ctx.strokePath()
        ctx.rotate(by: .pi / 2)
    }

    ctx.rotate(by: -.pi / 5)
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.move(to: CGPoint(x: 0, y: -233))
    ctx.addLine(to: CGPoint(x: -27, y: -28))
    ctx.addLine(to: CGPoint(x: 27, y: -28))
    ctx.closePath()
    ctx.fillPath()
    ctx.setFillColor(CGColor(red: 1, green: 0.84, blue: 0.29, alpha: 1))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)
    ctx.move(to: CGPoint(x: -88, y: 147))
    ctx.addLine(to: CGPoint(x: 88, y: 147))
    ctx.addLine(to: CGPoint(x: 98, y: 45))
    ctx.addQuadCurve(to: CGPoint(x: 155, y: -35), control: CGPoint(x: 153, y: 17))
    ctx.addQuadCurve(to: CGPoint(x: 133, y: -55), control: CGPoint(x: 155, y: -55))
    ctx.addLine(to: CGPoint(x: -133, y: -55))
    ctx.addQuadCurve(to: CGPoint(x: -155, y: -35), control: CGPoint(x: -155, y: -55))
    ctx.addQuadCurve(to: CGPoint(x: -98, y: 45), control: CGPoint(x: -153, y: 17))
    ctx.closePath()
    ctx.fillPath()
    ctx.addPath(CGPath(roundedRect: CGRect(x: -123, y: 125, width: 246, height: 68),
                      cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.fillPath()
    ctx.endTransparencyLayer()

    let result = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(result, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(result))
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for points in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let name = "icon_\(points)x\(points)" + (density == 2 ? "@2x" : "") + ".png"
        render(points * density, to: directory.appendingPathComponent(name))
    }
}
