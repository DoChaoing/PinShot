import AppKit
import Carbon.HIToolbox
import Combine

package enum Command: UInt32, CaseIterable, Codable, Identifiable {
    case capture = 1, paste = 3, history = 5, toggle = 4
    package var id: UInt32 { rawValue }

    var title: String {
        switch self {
        case .capture: "区域截图"
        case .paste: "贴图与最近贴图"
        case .history: "最近贴图"
        case .toggle: "隐藏或显示全部贴图"
        }
    }

    var icon: String {
        switch self {
        case .capture: "viewfinder"
        case .paste: "pin"
        case .history: "clock.arrow.circlepath"
        case .toggle: "rectangle.on.rectangle"
        }
    }
}

package struct Shortcut: Codable, Hashable {
    private static let functions = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
    ]
    private static let keys: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J",
        kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O",
        kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T",
        kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y",
        kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8",
        kVK_ANSI_9: "9",
    ]
    package let code: Int
    private let modifiers: UInt
    package var flags: NSEvent.ModifierFlags { .init(rawValue: modifiers) }

    package init?(_ code: Int, flags: NSEvent.ModifierFlags = []) {
        let keys = flags.intersection([.control, .option, .shift, .command])
        let modified = !keys.intersection([.control, .option]).isEmpty || keys.contains([.command, .shift])
            || (keys == .command && Self.keys[code]?.first?.isNumber == true)
        guard Self.functions.contains(code) || (modified && Self.keys[code] != nil) else { return nil }
        self.code = code
        modifiers = keys.rawValue
    }

    package static let defaults: [Command: Shortcut] = [
        .capture: Shortcut(kVK_ANSI_1, flags: .command)!,
        .paste: Shortcut(kVK_ANSI_2, flags: .command)!,
        .toggle: Shortcut(kVK_ANSI_X, flags: [.command, .shift])!,
    ]

    package static let shifted = defaults.merging([
        .capture: Shortcut(kVK_ANSI_1, flags: [.command, .shift])!,
        .paste: Shortcut(kVK_ANSI_2, flags: [.command, .shift])!,
    ]) { _, new in new }

    // Three adjacent keys in the same order as the settings rows.
    package static let homeRow: [Command: Shortcut] = [
        .capture: Shortcut(kVK_ANSI_A, flags: [.option, .shift])!,
        .paste: Shortcut(kVK_ANSI_S, flags: [.option, .shift])!,
        .toggle: Shortcut(kVK_ANSI_D, flags: [.option, .shift])!,
    ]

    private static let previousDefaults: [Command: Shortcut] = [
        .capture: Shortcut(kVK_ANSI_S, flags: [.control, .shift])!,
        .paste: Shortcut(kVK_ANSI_V, flags: [.control, .shift])!,
        .toggle: Shortcut(kVK_ANSI_H, flags: [.control, .shift])!,
    ]

    package static func load(_ data: Data?, legacy: Bool = true, migrateHistory: Bool = false) -> [Command: Shortcut] {
        guard let data, var saved = try? JSONDecoder().decode([Command: Shortcut].self, from: data),
              saved.values.allSatisfy({ Shortcut($0.code, flags: $0.flags) == $0 }) else { return defaults }
        if migrateHistory, saved[.paste] != nil,
           saved[.history] == Shortcut(kVK_ANSI_3, flags: .command) ||
           saved[.history] == Shortcut(kVK_ANSI_A, flags: [.command, .shift]) {
            saved[.history] = nil
        }
        guard legacy else { return saved }
        // Leave customized and deliberately cleared keys alone.
        let previous: [Command: Int] = [.capture: kVK_F1, .paste: kVK_F3, .toggle: kVK_F4]
        for (command, oldCode) in previous {
            if saved[command] == Shortcut(oldCode) || saved[command] == previousDefaults[command],
               let replacement = defaults[command], !saved.values.contains(replacement) {
                saved[command] = replacement
            }
        }
        return saved
    }

    private var function: Int? { Self.functions.firstIndex(of: code) }
    package var equivalent: String {
        if let function, let scalar = UnicodeScalar(NSF1FunctionKey + function) { return String(scalar) }
        return Self.keys[code]?.lowercased() ?? ""
    }

    var keycaps: [String] {
        var parts: [String] = []
        if flags.contains(.control) { parts.append("⌃") }
        if flags.contains(.option) { parts.append("⌥") }
        if flags.contains(.shift) { parts.append("⇧") }
        if flags.contains(.command) { parts.append("⌘") }
        return parts + [function.map { "F\($0 + 1)" } ?? Self.keys[code] ?? ""]
    }
    package var label: String { keycaps.joined() }

    var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    // The system list omits hardware actions and some commands handled by individual apps.
    package var reserved: Bool {
        if let function, function < 12 && flags.isEmpty { return true }
        if flags.contains([.command, .shift]),
           [kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_Q].contains(code) { return true }
        if flags.contains([.command, .control]) && code == kVK_ANSI_Q { return true }
        return false
    }

    @MainActor package static func systemBindings() -> Set<Shortcut> {
        var raw: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&raw) == noErr,
              let list = raw?.takeRetainedValue() as? [[String: NSNumber]] else { return [] }
        return Set(list.compactMap { item -> Shortcut? in
            guard item[kHISymbolicHotKeyEnabled as String]?.boolValue == true,
                  let code = item[kHISymbolicHotKeyCode as String]?.intValue,
                  let mask = item[kHISymbolicHotKeyModifiers as String]?.intValue else { return nil }
            var flags: NSEvent.ModifierFlags = []
            if mask & cmdKey != 0 { flags.insert(.command) }
            if mask & shiftKey != 0 { flags.insert(.shift) }
            if mask & optionKey != 0 { flags.insert(.option) }
            if mask & controlKey != 0 { flags.insert(.control) }
            return Shortcut(code, flags: flags)
        })
    }
}

private let signature: OSType = 0x50534854  // PSHT

private func hotKeyPressed(_ call: EventHandlerCallRef?, _ event: EventRef?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    var id = EventHotKeyID()
    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
    guard result == noErr, id.signature == signature, let command = Command(rawValue: id.id)
    else { return OSStatus(eventNotHandledErr) }
    // Carbon application events are delivered by the main event loop.
    let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
    MainActor.assumeIsolated { HotKeys.shared.dispatch(command, released: released) }
    return noErr
}

@MainActor
package final class HotKeys: ObservableObject {
    package static let shared = HotKeys()
    @Published package private(set) var shortcuts: [Command: Shortcut]
    @Published package private(set) var unavailable = Set<Command>()
    @Published package private(set) var recording: Command?
    @Published package private(set) var warning: String?

    private static let preference = "shortcuts.v4"
    private var handler: EventHandlerRef?
    private var registrations: [Command: EventHotKeyRef] = [:]
    private var systemBindings: Set<Shortcut> = []
    private var pasteKeyDown = false
    private var action: ((Command) -> Void)?

    private init() {
        let prefs = UserDefaults.standard
        let current = prefs.data(forKey: Self.preference)
        let saved = current ?? prefs.data(forKey: "shortcuts.v3") ?? prefs.data(forKey: "shortcuts.v2")
        shortcuts = Shortcut.load(saved ?? prefs.data(forKey: "shortcuts.v1"), legacy: saved == nil,
                                  migrateHistory: current == nil)
    }

    package func start(action: @escaping (Command) -> Void) {
        self.action = action
        let types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), hotKeyPressed, types.count, types, nil, &handler)
        register()
    }

    package func stop() {
        unregister()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        action = nil
    }

    fileprivate func dispatch(_ command: Command, released: Bool) {
        guard recording == nil, registrations[command] != nil else { return }
        if command == .paste {
            if released { pasteKeyDown = false; return }
            guard !pasteKeyDown else { return }
            pasteKeyDown = true
        }
        if !released { action?(command) }
    }

    private func unregister() {
        pasteKeyDown = false
        for ref in registrations.values { UnregisterEventHotKey(ref) }
        registrations.removeAll()
    }

    private func register(_ shortcut: Shortcut, for command: Command) -> Bool {
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: signature, id: command.rawValue)
        guard handler != nil, !shortcut.reserved, !systemBindings.contains(shortcut),
              RegisterEventHotKey(UInt32(shortcut.code), shortcut.carbonModifiers, id,
                                  GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref) == noErr,
              let ref else { return false }
        registrations[command] = ref
        return true
    }

    private func register() {
        systemBindings = Shortcut.systemBindings()
        var blocked = Set<Command>()
        for (command, shortcut) in shortcuts where !register(shortcut, for: command) {
            blocked.insert(command)
        }
        unavailable = blocked
    }

    func recheckConflicts() {
        guard recording == nil, handler != nil else { return }
        if systemBindings != Shortcut.systemBindings() || !unavailable.isEmpty {
            unregister()
            register()
        }
    }

    func isSystemKey(_ command: Command) -> Bool {
        guard let key = shortcuts[command] else { return false }
        return key.reserved || systemBindings.contains(key)
    }

    package func beginRecording(_ command: Command) {
        if recording == command { cancelRecording(); return }
        unregister()
        warning = nil
        recording = command
    }

    func cancelRecording() {
        guard recording != nil else { return }
        recording = nil
        warning = nil
        register()
    }

    func record(_ event: NSEvent) {
        guard let command = recording, !event.isARepeat else { return }
        let code = Int(event.keyCode)
        if code == kVK_Escape {
            cancelRecording()
        } else if code == kVK_Delete || code == kVK_ForwardDelete {
            var next = shortcuts
            next[command] = nil
            apply(next)
        } else if let shortcut = Shortcut(code, flags: event.modifierFlags) {
            systemBindings = Shortcut.systemBindings()
            if shortcut.reserved || systemBindings.contains(shortcut) {
                warning = "\(shortcut.label) 是 macOS 系统按键，请换一个组合。"
                return
            }
            if let other = shortcuts.first(where: { $0.key != command && $0.value == shortcut }) {
                warning = "已用于「\(other.key.title)」，请换一个快捷键。"
                return
            }
            // Keep the successful registration. A failed attempt must not replace a working binding.
            guard register(shortcut, for: command) else {
                warning = "\(shortcut.label) 无法注册，可能已被其他应用占用。"
                return
            }
            shortcuts[command] = shortcut
            unavailable.remove(command)
            for (other, existing) in shortcuts where other != command {
                if register(existing, for: other) { unavailable.remove(other) }
                else { unavailable.insert(other) }
            }
            recording = nil
            warning = nil
            persist()
        } else {
            warning = "请用 ⌘ 搭配数字，或用 ⇧⌘、⌥、⌃ 搭配字母或数字。"
        }
    }

    package func apply(_ bindings: [Command: Shortcut]) {
        let previous = shortcuts
        unregister()
        recording = nil
        warning = nil
        shortcuts = bindings
        register()
        // Don't save a preset that loses a command to another app or macOS.
        if let conflict = Command.allCases.first(where: { unavailable.contains($0) && bindings[$0] != previous[$0] }),
           let shortcut = bindings[conflict] {
            unregister()
            shortcuts = previous
            register()
            warning = "\(shortcut.label) 已被占用，已保留原方案。可单独修改「\(conflict.title)」。"
            return
        }
        persist()
    }

    private func persist() {
        UserDefaults.standard.set(try? JSONEncoder().encode(shortcuts), forKey: Self.preference)
    }
}
