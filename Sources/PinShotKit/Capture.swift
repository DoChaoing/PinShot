import AppKit
import ScreenCaptureKit

@MainActor
extension NSScreen {
    static var atPointer: NSScreen? {
        screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? main
    }

    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }
}

@MainActor
enum ScreenSource {
    static func snapshot(of screen: NSScreen) async throws -> Shot {
        let frame = screen.frame
        let scale = screen.backingScaleFactor
        guard let id = screen.displayID else { throw ShotError.displayChanged }
        let width = Int((frame.width * scale).rounded()), height = Int((frame.height * scale).rounded())
        let image: CGImage
        if #available(macOS 26, *) {
            // The rect API can capture one display without enumerating desktop windows.
            let rect = CGDisplayBounds(id)
            guard !rect.isEmpty else { throw ShotError.displayChanged }
            let config = SCScreenshotConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            config.dynamicRange = .sdr
            let output = try await SCScreenshotManager.captureScreenshot(rect: rect, configuration: config)
            guard let result = output.sdrImage else { throw ShotError.invalidImage }
            image = result
        } else {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == id })
            else { throw ShotError.displayChanged }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        guard NSScreen.screens.contains(where: {
            $0.displayID == id && $0.frame == frame && $0.backingScaleFactor == scale
        }) else { throw ShotError.displayChanged }
        return Shot(image, size: frame.size)
    }
}

package enum CaptureAction: Equatable { case copy, pin, edit, save, cancel }

@MainActor
package final class CapturePanel: NSPanel {
    package override var canBecomeKey: Bool { true }
    package let canvas: CaptureView

    package init(shot: Shot, frame: CGRect, onAction: @escaping (CaptureAction, ImageEdits?) -> Void) {
        canvas = CaptureView(shot: shot, screenFrame: frame, onAction: onAction)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        level = .screenSaver
        hasShadow = false
        contentView = canvas
        setFrame(frame, display: false)
        makeFirstResponder(canvas)
    }

    package override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect  // The frozen image needs to cover the Dock and menu bar as well.
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let text = firstResponder as? NSTextView {
            if text.handleEditingShortcut(event) { return true }
            if !event.modifierFlags.contains(.command) { return super.performKeyEquivalent(with: event) }
        }
        return canvas.handle(event) || super.performKeyEquivalent(with: event)
    }

    package override func cancelOperation(_ sender: Any?) { canvas.escape() }

    package override func resignKey() {
        super.resignKey()
        if isVisible { canvas.finish(.cancel) }
    }
}
