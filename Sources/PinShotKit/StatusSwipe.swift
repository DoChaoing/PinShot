import AppKit

/// Physical two-finger downward stroke, independent of the natural scrolling setting.
package struct StatusSwipe {
    private var dx: CGFloat = 0
    private var dy: CGFloat = 0
    private var armed = false
    package init() {}

    package mutating func accept(x: CGFloat, y: CGFloat, inverted: Bool, phase: NSEvent.Phase,
                                 precise: Bool, momentum: Bool, overIcon: Bool) -> Bool {
        if phase.contains(.began) {
            dx = 0; dy = 0
            armed = overIcon && precise && !momentum
        }
        guard overIcon, precise, !momentum, !phase.isEmpty,
              phase.intersection([.ended, .cancelled]).isEmpty else { armed = false; return false }
        guard armed else { return false }
        dx += x
        dy += inverted ? y : -y
        if dy < -8 || abs(dx) > 22 { armed = false }
        guard armed, dy >= 30, dy > abs(dx) * 1.7 else { return false }
        armed = false
        return true
    }
}
