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

        // In move mode the whole edge is draggable. Leave the edges free for
        // drawing when a tool is selected, except for the visible handles.
        func hitRect(in rect: CGRect, alongEdges: Bool) -> CGRect {
            let p = point(in: rect)
            let dx = min(6, rect.width / 5), dy = min(6, rect.height / 5)
            let w = alongEdges && axes.x == 0 ? rect.width - 2 * dx : 2 * dx
            let h = alongEdges && axes.y == 0 ? rect.height - 2 * dy : 2 * dy
            return CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h)
        }
    }

    private enum Drag {
        case draw(CGPoint, CGRect?)
        case move(CGPoint, CGRect)
        case resize(Handle, CGPoint, CGRect)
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

    var hasHandles: Bool {
        guard let rect else { return false }
        return !isDragging && rect.width >= 16 && rect.height >= 16
    }

    func handle(at point: CGPoint, alongEdges: Bool) -> Handle? {
        guard let rect, hasHandles else { return nil }
        return Handle.allCases.first { $0.hitRect(in: rect, alongEdges: alongEdges).contains(point) }
    }

    package mutating func begin(_ point: CGPoint) {
        begin(point, handle: handle(at: point, alongEdges: true))
    }

    mutating func begin(_ point: CGPoint, handle: Handle?) {
        if let rect, let handle {
            drag = .resize(handle, point, rect)
        } else if let rect, rect.contains(point) {
            drag = .move(point, rect)
        } else {
            drag = .draw(point.clamped(to: bounds), rect)
            rect = nil
        }
    }

    package mutating func update(_ point: CGPoint) {
        let p = point.clamped(to: bounds)
        switch drag {
        case .draw(let start, _):
            rect = CGRect(x: start.x, y: start.y, width: p.x - start.x, height: p.y - start.y).standardized
        case .move(let start, let original):
            rect = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y).contained(in: bounds)
        case .resize(let handle, let start, let original):
            let edge = handle.point(in: original)
            let p = CGPoint(x: edge.x + point.x - start.x, y: edge.y + point.y - start.y).clamped(to: bounds)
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
        if let rect, rect.width < 2 || rect.height < 2 { _ = cancelDrag() }
        drag = nil
    }

    mutating func cancelDrag() -> Bool {
        guard let drag else { return false }
        switch drag {
        case .draw(_, let previous): rect = previous
        case .move(_, let original), .resize(_, _, let original): rect = original
        }
        self.drag = nil
        return true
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

    /// Keep the old copies where the user put them. In AppKit coordinates a
    /// normal cascade moves right and down, leaving the top and left exposed.
    package static func staggered(_ frame: CGRect, avoiding copies: [CGRect], in bounds: CGRect) -> CGRect {
        // At the far edge of a negative-origin display, subtracting and adding
        // a fractional width can put maxX a fraction of a pixel outside.
        guard !copies.isEmpty, frame.width <= bounds.width, frame.height <= bounds.height,
              bounds.insetBy(dx: -0.001, dy: -0.001).contains(frame) else { return frame }
        let step: CGFloat = 36
        // Measure the widest exposed edge, including when an older copy was
        // zoomed out and would be completely covered by the new one.
        func clearance(_ rect: CGRect) -> CGFloat {
            copies.reduce(CGFloat.infinity) { minimum, old in
                guard rect.intersects(old) else { return minimum }
                return min(minimum, max(rect.minX - old.minX, old.maxX - rect.maxX,
                                        rect.minY - old.minY, old.maxY - rect.maxY))
            }
        }
        var best = frame
        var space = clearance(frame)
        // Window origins and dimensions may have rounded to whole points.
        guard space < step - 1 else { return frame }
        let dx = bounds.maxX - frame.maxX >= step ? step : -step
        let dy = frame.minY - bounds.minY >= step ? -step : step
        for (x, y) in [(dx, dy), (-dx, -dy), (dx, -dy), (-dx, dy)] {
            var candidate = frame
            while true {
                let next = candidate.offsetBy(dx: x, dy: y).contained(in: bounds)
                if next.origin == candidate.origin { break }
                candidate = next
                let gap = clearance(next)
                if gap >= step - 1 { return next }
                if gap > space { best = next; space = gap }
            }
        }
        // After the diagonal slots fill up, try the remaining space in rows.
        for y in stride(from: bounds.maxY - frame.height, through: bounds.minY, by: -step) {
            for x in stride(from: bounds.minX, through: bounds.maxX - frame.width, by: step) {
                let candidate = CGRect(origin: CGPoint(x: x, y: y), size: frame.size)
                let gap = clearance(candidate)
                if gap >= step - 1 { return candidate }
                if gap > space { best = candidate; space = gap }
            }
        }
        return best
    }

    static func minimumScale(for size: CGSize) -> CGFloat {
        let longSide = max(size.width, size.height)
        // Leave room for the hover buttons and zoom badge. A very thin strip
        // must still be shrinkable, and a small original must stay at 100%.
        let usable = max(160 / longSide, 112 / size.width, 84 / size.height)
        return min(1, usable, 360 / longSide)
    }

    package static func zoom(_ frame: CGRect, natural: CGSize, scale: CGFloat, anchor: CGPoint,
                             maximumScale: CGFloat = 8) -> CGRect {
        // Cropping a zoomed-out pin can start below the usual minimum.
        // Scrolling down must never enlarge that crop.
        let current = max(frame.width, frame.height) / max(natural.width, natural.height)
        let minimum = min(current, minimumScale(for: natural))
        let factor = min(8, maximumScale, max(minimum, scale))
        let width = max(1, natural.width * factor), height = max(1, natural.height * factor)
        let x = anchor.x - (anchor.x - frame.minX) * width / frame.width
        let y = anchor.y - (anchor.y - frame.minY) * height / frame.height
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
