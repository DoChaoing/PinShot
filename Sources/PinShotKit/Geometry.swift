import Foundation

extension CGPoint {
    func clamped(to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(x, rect.minX), rect.maxX), y: min(max(y, rect.minY), rect.maxY))
    }
}

extension CGRect {
    func contained(in bounds: CGRect) -> CGRect {
        let x = max(bounds.minX, min(minX, bounds.maxX - width))
        let y = max(bounds.minY, min(minY, bounds.maxY - height))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

// View and image coordinates both start at the top left. AppKit screen coordinates do not.
package struct CaptureGeometry {
    let screen: CGRect
    let pixels: CGSize

    package init(screen: CGRect, pixels: CGSize) {
        self.screen = screen
        self.pixels = pixels
    }

    package func pixelRect(_ selection: CGRect) -> CGRect? {
        guard screen.width > 0, screen.height > 0, pixels.width > 0, pixels.height > 0 else { return nil }
        let visible = selection.intersection(CGRect(origin: .zero, size: screen.size))
        guard !visible.isNull, !visible.isEmpty else { return nil }
        let sx = pixels.width / screen.width, sy = pixels.height / screen.height
        let x = (visible.minX * sx).rounded(), y = (visible.minY * sy).rounded()
        let result = CGRect(x: x, y: y, width: (visible.maxX * sx).rounded() - x,
                            height: (visible.maxY * sy).rounded() - y)
        return result.isEmpty ? nil : result
    }

    package func pinFrame(_ selection: CGRect) -> CGRect {
        CGRect(x: screen.minX + selection.minX, y: screen.maxY - selection.maxY,
               width: selection.width, height: selection.height)
    }

    func aligned(_ rect: CGRect) -> CGRect? {
        pixelRect(rect)?.applying(CGAffineTransform(scaleX: screen.width / pixels.width,
                                                  y: screen.height / pixels.height))
    }
}

package struct Selection {
    enum Handle: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var axes: (x: Int, y: Int) {
            switch self {
            case .topLeft: (-1, -1)
            case .top: (0, -1)
            case .topRight: (1, -1)
            case .right: (1, 0)
            case .bottomRight: (1, 1)
            case .bottom: (0, 1)
            case .bottomLeft: (-1, 1)
            case .left: (-1, 0)
            }
        }

        func point(in rect: CGRect) -> CGPoint {
            CGPoint(x: rect.midX + CGFloat(axes.x) * rect.width / 2,
                    y: rect.midY + CGFloat(axes.y) * rect.height / 2)
        }
    }

    private enum Drag {
        case draw(CGPoint)
        case move(CGPoint, CGRect)
        case resize(Handle, CGRect)
    }

    private let bounds: CGRect
    private var drag: Drag?
    package private(set) var rect: CGRect?
    var isDragging: Bool { drag != nil }

    package init(size: CGSize) {
        bounds = CGRect(origin: .zero, size: size)
    }

    mutating func replace(_ area: CGRect) {
        guard !isDragging else { return }
        rect = area.intersection(bounds)
    }

    func handle(at point: CGPoint) -> Handle? {
        guard let rect else { return nil }
        return Handle.allCases.first {
            let center = $0.point(in: rect)
            return abs(center.x - point.x) <= min(6, rect.width / 5)
                && abs(center.y - point.y) <= min(6, rect.height / 5)
        }
    }

    package mutating func begin(_ point: CGPoint) {
        if let rect, let handle = handle(at: point) {
            drag = .resize(handle, rect)
        } else if let rect, rect.contains(point) {
            drag = .move(point, rect)
        } else {
            rect = nil
            drag = .draw(point.clamped(to: bounds))
        }
    }

    package mutating func update(_ point: CGPoint) {
        let p = point.clamped(to: bounds)
        switch drag {
        case .draw(let start):
            rect = CGRect(x: start.x, y: start.y, width: p.x - start.x, height: p.y - start.y).standardized
        case .move(let start, let original):
            rect = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y).contained(in: bounds)
        case .resize(let handle, let original):
            let x1 = handle.axes.x < 0 ? p.x : original.minX
            let y1 = handle.axes.y < 0 ? p.y : original.minY
            let x2 = handle.axes.x > 0 ? p.x : original.maxX
            let y2 = handle.axes.y > 0 ? p.y : original.maxY
            rect = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1).standardized
        case nil:
            break
        }
    }

    package mutating func end(_ point: CGPoint) {
        update(point)
        drag = nil
        if let rect, rect.width < 2 || rect.height < 2 { self.rect = nil }
    }

    mutating func nudge(dx: CGFloat, dy: CGFloat) {
        guard !isDragging, let rect else { return }
        self.rect = rect.offsetBy(dx: dx, dy: dy).contained(in: bounds)
    }
}

package enum PinGeometry {
    package static func fitted(_ size: CGSize, near center: CGPoint, in bounds: CGRect) -> CGRect {
        let scale = min(1, bounds.width * 0.8 / size.width, bounds.height * 0.8 / size.height)
        let width = max(1, size.width * scale), height = max(1, size.height * scale)
        return CGRect(x: center.x - width / 2, y: center.y - height / 2,
                      width: width, height: height).contained(in: bounds)
    }

    package static func zoom(_ frame: CGRect, natural: CGSize, scale: CGFloat, anchor: CGPoint) -> CGRect {
        let minimum = min(1, 36 / max(natural.width, natural.height))
        let factor = min(8, max(minimum, scale))
        let width = max(1, natural.width * factor), height = max(1, natural.height * factor)
        let x = anchor.x - (anchor.x - frame.minX) * width / frame.width
        let y = anchor.y - (anchor.y - frame.minY) * height / frame.height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
