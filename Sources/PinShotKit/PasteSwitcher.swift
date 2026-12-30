import SwiftUI
import Carbon.HIToolbox

/// One snapshot per gesture. Extra presses count even while a large clipboard
/// image is decoding. Only the item committed on release can enter history.
@MainActor
private final class PasteChoices: ObservableObject {
    var clipboard: Shot?
    var recent: [ShotHistory.Entry] = []
    @Published var presses = 0
    @Published var ready = false
    var count: Int { recent.count + (clipboard == nil ? 0 : 1) }
    var index: Int { presses % max(1, count) }
    var entry: ShotHistory.Entry? {
        let i = index - (clipboard == nil ? 0 : 1)
        return recent.indices.contains(i) ? recent[i] : nil
    }
}

@MainActor
package final class PasteSwitcher: NSPanel {
    private let choices = PasteChoices()
    private let history: ShotHistory
    private let shortcut: Shortcut
    private var work: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var done: ((Shot?) -> Void)?
    private var released = false
    package override var canBecomeKey: Bool { true }
    package var selectedIndex: Int { choices.index }
    package var count: Int { choices.count }

    package init(history: ShotHistory, shortcut: Shortcut, done: @escaping (Shot?) -> Void) {
        self.history = history
        self.shortcut = shortcut
        self.done = done
        let rect = CGRect(x: 0, y: 0, width: 650, height: 416)
        super.init(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        level = .popUpMenu
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        let host = NSHostingView(rootView: PastePreview(choices: choices, history: history, shortcut: shortcut))
        host.sizingOptions = []
        contentView = host
        setContentSize(rect.size)
    }

    package func present(in screen: CGRect, read: @escaping @MainActor () async -> Shot?,
                         modifiers: @escaping @MainActor () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }) {
        let width = min(frame.width, screen.width), height = min(frame.height, screen.height)
        setFrame(CGRect(x: screen.midX - width / 2, y: screen.midY - height / 2,
                        width: width, height: height), display: false)
        // Take Esc immediately, but keep a quick tap free of window flashes.
        alphaValue = 0
        makeKeyAndOrderFront(nil)
        start(read: read)
        // A nonactivating window may miss the first flagsChanged while gaining
        // focus. Check only modifier state, only while the shortcut is held.
        monitor = Task { [weak self] in
            let reveal = ContinuousClock.now + .milliseconds(110)
            while !Task.isCancelled, let panel = self, !panel.released {
                panel.updateModifiers(modifiers())
                if panel.released { return }
                if panel.alphaValue == 0 && ContinuousClock.now >= reveal { panel.alphaValue = 1 }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
        }
    }

    package func start(read: @escaping @MainActor () async -> Shot?) {
        work = Task { [weak self, history] in
            let clipboard = await read()
            guard !Task.isCancelled else { return }
            if clipboard == nil && history.entries.isEmpty { await history.flush() }
            guard !Task.isCancelled, let self else { return }
            choices.clipboard = clipboard
            choices.recent = history.entries.filter { $0.id != clipboard?.id }
            choices.ready = true
            if choices.count == 0 {
                finish(nil)
                Feedback.show("剪贴板和最近贴图中都没有图片", symbol: "photo")
            } else if released { commit() }
        }
    }

    package func advance() {
        guard done != nil, !released else { return }
        choices.presses += 1
        if isVisible { alphaValue = 1 }
    }

    package func updateModifiers(_ flags: NSEvent.ModifierFlags) {
        guard done != nil, !released, !flags.contains(shortcut.flags) else { return }
        released = true
        monitor?.cancel()
        if choices.ready { commit() }
    }

    private func commit() {
        guard let entry = choices.entry else { finish(choices.clipboard); return }
        work = Task { [weak self, history] in
            do {
                let image = try await history.image(entry.id)
                self?.finish(image)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finish(nil)
                if !(error is CancellationError) { Feedback.show("无法打开这张记录", symbol: "exclamationmark.triangle") }
            }
        }
    }

    package func waitForSelection() async {
        await work?.value
        // A release during clipboard decoding can start a second history read.
        if released { await work?.value }
    }

    private func finish(_ shot: Shot?) {
        guard let callback = done else { return }
        done = nil
        monitor?.cancel()
        work?.cancel()
        orderOut(nil)
        callback(shot)
    }

    package override func cancelOperation(_ sender: Any?) { finish(nil) }
    package override func resignKey() {
        super.resignKey()
        finish(nil)
    }

    package override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { updateModifiers(event.modifierFlags); return }
        if event.type == .keyDown, Int(event.keyCode) == kVK_Escape { finish(nil); return }
        super.sendEvent(event)
    }
}

private struct PastePreview: View {
    @ObservedObject var choices: PasteChoices
    let history: ShotHistory
    let shortcut: Shortcut
    private let accent = Color(red: 0.33, green: 0.85, blue: 1)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label(choices.entry == nil ? "剪贴板" : "最近贴图", systemImage: choices.entry == nil ? "clipboard" : "clock.arrow.circlepath")
                    .font(.headline)
                if choices.count > 0 { Text("\(choices.index + 1) / \(choices.count)").foregroundStyle(accent).monospacedDigit() }
                Spacer()
                Text("Esc  取消").foregroundStyle(.secondary)
            }
            Group {
                if let entry = choices.entry {
                    HistoryPreview(history: history, item: entry).id(entry.id)
                } else if let shot = choices.clipboard {
                    Image(decorative: shot.image, scale: 1).resizable().scaledToFit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if choices.count > 1 {
                HStack(spacing: 5) {
                    if let shot = choices.clipboard { thumbnail(shot.image, active: choices.entry == nil) }
                    ForEach(choices.recent) { entry in
                        thumbnail(entry.thumbnail, active: choices.entry?.id == entry.id)
                    }
                }
            }
            HStack(spacing: 22) {
                if choices.count > 1 { Text("再按 \(shortcut.keycaps.last ?? shortcut.label)  切换下一张") }
                Text("松开 \(shortcut.keycaps.dropLast().joined())  贴图").foregroundStyle(accent)
            }.font(.system(size: 13, weight: .medium))
        }
        .padding(18)
        .background(Color(red: 0.09, green: 0.12, blue: 0.18), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.2)))
        .environment(\.colorScheme, .dark)
    }

    private func thumbnail(_ image: CGImage, active: Bool) -> some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
            .frame(maxWidth: 50).frame(height: 38).padding(2)
            .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? accent : .clear, lineWidth: 2))
            .opacity(active ? 1 : 0.6)
    }
}
