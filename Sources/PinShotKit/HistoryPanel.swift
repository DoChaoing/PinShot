import SwiftUI
import Carbon.HIToolbox

@MainActor
private final class ShelfSelection: ObservableObject {
    @Published var index = 0
    @Published var confirmClear = false
    @Published var loading = false
}

@MainActor
package final class HistoryPanel: NSPanel {
    private let history: ShotHistory
    private let selection = ShelfSelection()
    private let pick: (Shot, Bool) -> Void
    private var load: Task<Void, Never>?
    package override var canBecomeKey: Bool { true }
    package var selectedIndex: Int { selection.index }
    package func waitForSelection() async { await load?.value }

    package init(history: ShotHistory, pick: @escaping (Shot, Bool) -> Void) {
        self.history = history
        self.pick = pick
        let rect = CGRect(x: 0, y: 0, width: 750, height: 405)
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
        contentView = NSHostingView(rootView: HistoryShelf(history: history, selection: selection,
            choose: { [weak self] index in self?.choose(index) }, dismiss: { [weak self] in self?.orderOut(nil) }))
        setContentSize(rect.size)
    }

    func present(at point: CGPoint, in screen: CGRect) {
        selection.index = 0
        selection.confirmClear = false
        let safe = screen.insetBy(dx: 8, dy: 8)
        let size = CGSize(width: min(750, safe.width), height: min(405, safe.height))
        setFrame(CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                        width: size.width, height: size.height).contained(in: safe), display: true)
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.35
            fade.toValue = 1
            fade.duration = 0.12
            contentView?.layer?.add(fade, forKey: "reveal")
        }
    }

    package override func resignKey() {
        super.resignKey()
        if isVisible { orderOut(nil) }
    }

    package override func orderOut(_ sender: Any?) {
        load?.cancel()
        load = nil
        selection.loading = false
        super.orderOut(sender)
    }

    private func choose(_ index: Int, edit: Bool = false) {
        guard history.entries.indices.contains(index), load == nil, !selection.confirmClear else { return }
        let id = history.entries[index].id
        selection.loading = true
        load = Task { [weak self, history] in
            do {
                let image = try await history.image(id)
                guard let self, !Task.isCancelled else { return }
                self.load = nil
                self.orderOut(nil)
                self.pick(image, edit)
            } catch {
                guard !Task.isCancelled else { return }
                self?.load = nil
                self?.selection.loading = false
                if !(error is CancellationError) { Feedback.show("无法打开这张记录", symbol: "exclamationmark.triangle") }
            }
        }
    }

    package override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    package func handle(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        let n = history.entries.count
        let code = Int(event.keyCode)
        if code == kVK_Escape {
            if selection.confirmClear { selection.confirmClear = false } else { orderOut(nil) }
            return true
        }
        guard !selection.confirmClear, n > 0, !selection.loading else { return false }
        let index = min(n - 1, selection.index)
        switch code {
        case kVK_LeftArrow: selection.index = max(0, index - 1)
        case kVK_RightArrow: selection.index = min(n - 1, index + 1)
        case kVK_UpArrow: if index >= 5 { selection.index = index - 5 }
        case kVK_DownArrow: if index + 5 < n { selection.index = index + 5 }
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: choose(index)
        case kVK_ANSI_E: choose(index, edit: true)
        case kVK_Delete, kVK_ForwardDelete: history.remove(history.entries[index].id)
        default:
            guard let digit = Int(event.charactersIgnoringModifiers ?? ""), (0...9).contains(digit) else { return false }
            choose(digit == 0 ? 9 : digit - 1)
        }
        return true
    }
}

private struct HistoryShelf: View {
    @ObservedObject var history: ShotHistory
    @ObservedObject var selection: ShelfSelection
    let choose: (Int) -> Void
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = Color(red: 0.33, green: 0.85, blue: 1)
    private var current: Int { min(history.entries.count - 1, selection.index) }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 18, weight: .semibold)).foregroundStyle(accent)
                Text("最近贴图").font(.system(size: 17, weight: .semibold))
                Text("\(history.entries.count) / 10").font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(accent).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(accent.opacity(0.12), in: Capsule())
                if history.busy || selection.loading { ProgressView().controlSize(.small) }
                Spacer()
                if selection.confirmClear {
                    Text("删除本机全部记录？").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.orange)
                    Button("取消") { selection.confirmClear = false }
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(.white.opacity(0.1), in: Capsule())
                    Button("确认清空") { history.clear(); selection.confirmClear = false }
                        .padding(.horizontal, 10).frame(height: 24).foregroundStyle(.white)
                        .background(Color(red: 0.82, green: 0.25, blue: 0.24), in: Capsule())
                } else if !history.entries.isEmpty {
                    Button("清空记录") { selection.confirmClear = true }.foregroundStyle(.secondary)
                }
                Button(action: dismiss) { Image(systemName: "xmark.circle.fill").font(.system(size: 19)) }
                    .foregroundStyle(.secondary).help("关闭 Esc")
                    .accessibilityLabel("关闭最近贴图")
            }
            .buttonStyle(.plain).frame(height: 26)
            if history.entries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.stack").font(.system(size: 36, weight: .light)).foregroundStyle(accent)
                    Text(history.enabled ? "还没有贴图" : "最近贴图已关闭").font(.headline)
                    if history.enabled && history.busy {
                        ProgressView().controlSize(.small)
                        Text("正在读取本机记录…").foregroundStyle(.secondary)
                    } else {
                        Text(history.enabled ? "完成截图、复制或贴图后，就可以在这里重新置顶。" : "可在设置 → 偏好与隐私中开启。")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 30), spacing: 10), count: 5), spacing: 12) {
                    ForEach(Array(history.entries.enumerated()), id: \.element.id) { index, item in
                        cell(item, index: index)
                    }
                }
                .disabled(selection.confirmClear || selection.loading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: current)
            }
            Divider()
            HStack(spacing: 15) {
                if let error = history.failure { Text(error).foregroundStyle(.orange).lineLimit(1) }
                else {
                    Text("1–9 / 0  贴图")
                    Text("方向键  选择")
                    Text("↩  置顶")
                    Text("E  标注")
                    Text("⌫  删除")
                }
                Spacer()
                Label("仅本机", systemImage: "lock")
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        }
        .padding(20)
        .background(LinearGradient(colors: [Color(red: 0.14, green: 0.18, blue: 0.25),
                                           Color(red: 0.065, green: 0.085, blue: 0.13)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }

    private func cell(_ item: ShotHistory.Entry, index: Int) -> some View {
        let active = index == current
        return Button { choose(index) } label: {
            VStack(alignment: .leading, spacing: 7) {
                Image(decorative: item.thumbnail, scale: 1)
                    .resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: 91)
                    .background(.black.opacity(0.22))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .topLeading) {
                        Text("\((index + 1) % 10)").font(.system(size: 12, weight: .bold, design: .rounded))
                            .frame(width: 20, height: 20).foregroundStyle(active ? .black : .white)
                            .background(active ? accent : .black.opacity(0.72), in: RoundedRectangle(cornerRadius: 6))
                            .padding(5)
                    }
                HStack(spacing: 4) {
                    Text(verbatim: "\(item.width)×\(item.height)")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(active ? accent : .primary.opacity(0.86))
                    Spacer(minLength: 2)
                    Text(verbatim: stamp(item.date))
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 3)
            }
            .padding(6)
            .background(.white.opacity(active ? 0.115 : 0.055), in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(active ? accent : .white.opacity(0.08),
                                                                      lineWidth: active ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(item.width) × \(item.height) 像素 · \(item.date.formatted(date: .long, time: .standard))")
        .accessibilityLabel("贴图 \(index + 1)，\(item.width) × \(item.height)，\(stamp(item.date))")
        .overlay(alignment: .topTrailing) {
            if active {
                Button { history.remove(item.id) } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                        .frame(width: 21, height: 21).background(.black.opacity(0.75), in: Circle())
                }
                .buttonStyle(.plain).padding(10).help("删除这条记录")
                .accessibilityLabel("删除第 \(index + 1) 条记录")
            }
        }
        .onHover { if $0 { selection.index = index } }
    }

    private func stamp(_ date: Date) -> String {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if calendar.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
            return "今天 " + formatter.string(from: date)
        }
        if calendar.isDateInYesterday(date) {
            formatter.dateFormat = "HH:mm"
            return "昨天 " + formatter.string(from: date)
        }
        formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
            ? "M月d日" : "yyyy年M月d日"
        return formatter.string(from: date)
    }
}
