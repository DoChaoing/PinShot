import AppKit
import PinShotKit

let application = NSApplication.shared
let delegate = AppController()
application.delegate = delegate
application.setActivationPolicy(.accessory)
withExtendedLifetime(delegate) { application.run() }
