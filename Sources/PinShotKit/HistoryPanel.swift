import SwiftUI
import Carbon.HIToolbox

@MainActor
private enum ShelfClock {
    private static let calendar = Calendar.autoupdatingCurrent
    private static let time = formatter("HH:mm")
    private static let monthDay = formatter("M月d日")
    private static let yearMonthDay = formatter("yyyy年M月d日")
    private static let fullText = formatter("yyyy年M月d日 HH:mm:ss")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = format
        return formatter
    }

    // Reuse formatters so hovering across cells does not allocate new ones per frame.
    static func stamp(_ date: Date, now: Date = Date()) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "今天 " + time.string(from: date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "昨天 " + time.string(from: date) }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return (sameYear ? monthDay : yearMonthDay).string(from: date)
    }

    static func full(_ date: Date) -> String { fullText.string(from: date) }
}

@MainActor
private final class ShelfSelection: ObservableObject {
    @Published private var id: UUID?
    @Published var confirmClear = false
    @Published var loading = false
    @Published var previewing = false
    private var pointer = NSEvent.mouseLocation

    func index(in history: ShotHistory) -> Int {
        guard let id else { return 0 }
        return history.entries.firstIndex { $0.id == id } ?? 0
    }

    func select(_ id: UUID?) {
        pointer = NSEvent.mouseLocation
        if self.id != id { self.id = id }
    }

    func hover(_ id: UUID) {
        // Opening under a stationary pointer or moving a card during a write
        // must not override the keyboard selection.
        guard !previewing, !loading, !confirmClear, pointer != NSEvent.mouseLocation else { return }
        select(id)
    }
}

private enum ShelfAction { case pin, edit, copy, save }

@MainActor
package final class HistoryPanel: NSPanel {
    package enum Output {
        case pin(Shot, edit: Bool)
        case copy(ShotHistory.PNG)
        case save(ShotHistory.PNG)
    }

    private let history: ShotHistory
    private let selection = ShelfSelection()
    private let pick: (Output) -> Void
    private var load: Task<Void, Never>?
    private var gridFrame: CGRect?
    private var availableFrame: CGRect?
    package var previewing: Bool { selection.previewing }
    package override var canBecomeKey: Bool { true }
    package var selectedIndex: Int { selection.index(in: history) }
    package func waitForSelection() async { await load?.value }

    package init(history: ShotHistory, pick: @escaping (Output) -> Void) {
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
        let host = NSHostingView(rootView: HistoryShelf(history: history, selection: selection,
            preview: { [weak self] id in self?.preview(id) },
            choose: { [weak self] id, action in self?.choose(id, action) },
            remove: { [weak self] id in self?.remove(id) }, dismiss: { [weak self] in self?.orderOut(nil) }))
        host.sizingOptions = []
        contentView = host
        setContentSize(rect.size)
    }

    func present(at point: CGPoint, in screen: CGRect) {
        selection.select(nil)
        selection.confirmClear = false
        let safe = screen.insetBy(dx: 8, dy: 8)
        availableFrame = safe
        let size = CGSize(width: min(750, safe.width), height: min(405, safe.height))
        setFrame(CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                        width: size.width, height: size.height).contained(in: safe), display: true)
        // Keep the previous app active so ⌘V goes straight back to its text field.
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
        preview(nil)
    }

    package func preview(_ id: UUID?) {
        guard !selection.loading, !selection.confirmClear else { return }
        if let id {
            guard history.entries.contains(where: { $0.id == id }) else { return }
            selection.select(id)
            guard !previewing else { return }
            gridFrame = frame
            selection.previewing = true
            let bounds = availableFrame ?? frame.insetBy(dx: -125, dy: -140)
            let width = min(1000, bounds.width), height = min(685, bounds.height)
            setFrame(CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                            width: width, height: height).contained(in: bounds), display: true)
        } else if let gridFrame {
            selection.select(history.entries.isEmpty ? nil : history.entries[selectedIndex].id)
            selection.previewing = false
            self.gridFrame = nil
            setFrame(gridFrame, display: true)
        }
    }

    private func remove(_ id: UUID) {
        let entries = history.entries
        guard !selection.confirmClear, load == nil, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        if selectedIndex == index {
            let next = index + 1 < entries.count ? index + 1 : index - 1
            if next < 0 { preview(nil) }
            selection.select(next >= 0 ? entries[next].id : nil)
        }
        history.remove(id)
    }

    private func choose(_ id: UUID, _ action: ShelfAction) {
        guard load == nil, !selection.confirmClear, history.entries.contains(where: { $0.id == id }) else { return }
        selection.select(id)
        selection.loading = true
        load = Task { [weak self, history] in
            do {
                let output: Output
                switch action {
                case .pin, .edit: output = .pin(try await history.image(id), edit: action == .edit)
                case .copy: output = .copy(try await history.png(id))
                case .save: output = .save(try await history.png(id))
                }
                guard let self, !Task.isCancelled else { return }
                self.load = nil
                self.orderOut(nil)
                self.pick(output)
            } catch {
                guard !Task.isCancelled else { return }
                self?.load = nil
                self?.selection.loading = false
                if !(error is CancellationError) { Feedback.show("无法打开这张记录", symbol: "exclamationmark.triangle") }
            }
        }
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), handle(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    package override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    package func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let entries = history.entries
        let n = entries.count
        let code = Int(event.keyCode)
        if flags.isEmpty, code == kVK_Escape {
            if selection.confirmClear { selection.confirmClear = false }
            else if previewing && !selection.loading { preview(nil) }
            else { orderOut(nil) }
            return true
        }
        guard !selection.confirmClear, n > 0, !selection.loading else { return false }
        let index = selectedIndex
        let id = entries[index].id
        if flags == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": choose(id, .copy)
            case "s": choose(id, .save)
            default: return false
            }
            return true
        }
        guard flags.isEmpty else { return false }
        switch code {
        case kVK_LeftArrow: selection.select(entries[max(0, index - 1)].id)
        case kVK_RightArrow: selection.select(entries[min(n - 1, index + 1)].id)
        case kVK_UpArrow: if index >= 5 { selection.select(entries[index - 5].id) }
        case kVK_DownArrow: if index < 5 && n > 5 { selection.select(entries[min(index + 5, n - 1)].id) }
        case kVK_Space: if !event.isARepeat { preview(previewing ? nil : id) }
        case kVK_Return, kVK_ANSI_KeypadEnter: choose(id, .pin)
        case kVK_ANSI_E: choose(id, .edit)
        case kVK_Delete, kVK_ForwardDelete: if !event.isARepeat { remove(id) }
        default:
            guard let digit = Int(event.charactersIgnoringModifiers ?? ""), (0...9).contains(digit) else { return false }
            let target = digit == 0 ? 9 : digit - 1
            if target < n { choose(entries[target].id, .pin) }
        }
        return true
    }
}

private struct HistoryShelf: View {
    @ObservedObject var history: ShotHistory
    @ObservedObject var selection: ShelfSelection
    let preview: (UUID?) -> Void
    let choose: (UUID, ShelfAction) -> Void
    let remove: (UUID) -> Void
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = Color(red: 0.33, green: 0.85, blue: 1)
    private var current: Int { selection.index(in: history) }

    var body: some View {
        let now = Date()
        return VStack(spacing: 14) {
            HStack(spacing: 9) {
                if selection.previewing {
                    Button { preview(nil) } label: { Label("返回列表", systemImage: "chevron.left") }
                        .foregroundStyle(accent).help("返回列表 Esc")
                } else {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 18, weight: .semibold)).foregroundStyle(accent)
                    Text("最近贴图").font(.system(size: 17, weight: .semibold))
                }
                Text(selection.previewing ? "\(current + 1) / \(history.entries.count)" : "\(history.entries.count) / 10")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(accent).padding(.horizontal, 8).padding(.vertical, 3)
                    .background(accent.opacity(0.12), in: Capsule())
                if history.busy || selection.loading { ProgressView().controlSize(.small) }
                Spacer()
                if selection.previewing, !history.entries.isEmpty {
                    let item = history.entries[current]
                    Text(verbatim: "\(item.width) × \(item.height)  ·  \(ShelfClock.stamp(item.date))")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button { choose(item.id, .copy) } label: { Label("复制", systemImage: "doc.on.doc") }
                    Button { choose(item.id, .pin) } label: { Label("贴图", systemImage: "pin.fill") }
                        .padding(.horizontal, 12).frame(height: 26).foregroundStyle(.black)
                        .background(accent, in: Capsule())
                } else if selection.confirmClear {
                    Text("删除本机全部记录？").font(.system(size: 12.5, weight: .medium)).foregroundStyle(.orange)
                    Button("取消") { selection.confirmClear = false }
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(.white.opacity(0.1), in: Capsule())
                    Button("确认清空") { history.clear(); selection.confirmClear = false }
                        .padding(.horizontal, 10).frame(height: 24).foregroundStyle(.white)
                        .background(Color(red: 0.82, green: 0.25, blue: 0.24), in: Capsule())
                } else if !history.entries.isEmpty {
                    Button("清空记录") { selection.confirmClear = true }.foregroundStyle(.secondary).disabled(selection.loading)
                }
                Button(action: dismiss) { Image(systemName: "xmark.circle.fill").font(.system(size: 19)) }
                    .foregroundStyle(.secondary).help("关闭最近贴图")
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
                        Text(history.enabled ? "完成截图或贴图后，就可以在这里再次使用图片。" : "可在设置 → 偏好与隐私中开启。")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if selection.previewing {
                let item = history.entries[current]
                HStack(spacing: 12) {
                    step(-1)
                    HistoryPreview(history: history, item: item)
                        .id(item.id)
                    step(1)
                }
                .disabled(selection.loading)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 30), spacing: 10), count: 5), spacing: 12) {
                    ForEach(Array(history.entries.enumerated()), id: \.element.id) { index, item in
                        cell(item, index: index, now: now)
                    }
                }
                .disabled(selection.confirmClear || selection.loading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: current)
            }
            Divider()
            HStack(spacing: 15) {
                if let error = history.failure { Text(error).foregroundStyle(.orange).lineLimit(1) }
                else if selection.confirmClear || history.entries.isEmpty {
                    Text(selection.confirmClear ? "Esc  取消清空" : "Esc  关闭")
                }
                else {
                    Text(selection.previewing ? "← →  切换" : "方向键  选择")
                    Text(selection.previewing ? "Esc  返回" : "点击或空格  预览")
                    Text("1–9 / 0 或 ↩  贴图")
                    Text("⌘C  复制")
                    Text("⌘S  另存")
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
        .onChange(of: history.entries.isEmpty) { _, empty in if empty { preview(nil) } }
    }

    private func step(_ offset: Int) -> some View {
        let target = current + offset
        let available = history.entries.indices.contains(target)
        return Button {
            if history.entries.indices.contains(target) { preview(history.entries[target].id) }
        } label: {
            Image(systemName: offset < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 19, weight: .medium))
                .frame(width: 38, height: 38).background(.white.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain).disabled(!available).opacity(available ? 1 : 0.25)
        .accessibilityLabel(offset < 0 ? "上一张" : "下一张")
    }

    private func cell(_ item: ShotHistory.Entry, index: Int, now: Date) -> some View {
        let active = index == current
        let stamp = ShelfClock.stamp(item.date, now: now)
        return Button { preview(item.id) } label: {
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
                    Text(verbatim: stamp)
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
        .help("\(item.width) × \(item.height) 像素 · \(ShelfClock.full(item.date))\n右键查看更多操作")
        .accessibilityLabel("预览第 \(index + 1) 张，\(item.width) × \(item.height)，\(stamp)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            Button("新建贴图", systemImage: "pin") { choose(item.id, .pin) }
            Button("原位标注", systemImage: "pencil.tip") { choose(item.id, .edit) }
            Divider()
            Button("复制图片", systemImage: "doc.on.doc") { choose(item.id, .copy) }
            Button("另存为 PNG…", systemImage: "square.and.arrow.down") { choose(item.id, .save) }
            Divider()
            Button("删除记录", systemImage: "trash", role: .destructive) { remove(item.id) }
        }
        .overlay(alignment: .topTrailing) {
            if active {
                HStack(spacing: 4) {
                    Button { choose(item.id, .copy) } label: {
                        Image(systemName: "doc.on.doc").frame(width: 22, height: 22).background(.black.opacity(0.75), in: Circle())
                    }
                    .help("复制图片 ⌘C").accessibilityLabel("复制第 \(index + 1) 张图片")
                    Button { remove(item.id) } label: {
                        Image(systemName: "trash").frame(width: 22, height: 22).background(.black.opacity(0.75), in: Circle())
                    }
                    .help("删除这条记录 ⌫").accessibilityLabel("删除第 \(index + 1) 条记录")
                }
                .font(.system(size: 11, weight: .semibold)).buttonStyle(.plain).padding(10)
            }
        }
        .onContinuousHover { if case .active = $0 { selection.hover(item.id) } }
    }
}

private struct HistoryPreview: View {
    let history: ShotHistory
    let item: ShotHistory.Entry
    private final class Content: ObservableObject {
        @Published var image: CGImage?
        @Published var failed = false
    }
    @StateObject private var content = Content()

    var body: some View {
        Image(decorative: content.image ?? item.thumbnail, scale: 1)
            .resizable().scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
            .overlay(alignment: .bottom) {
                if content.failed { Text("无法读取大图，正在显示缩略图").padding(8).background(.black.opacity(0.8)) }
            }
            .task(id: item.date) {
                content.image = nil
                content.failed = false
                do {
                    try await Task.sleep(for: .milliseconds(65))
                    content.image = try await history.preview(item)
                } catch {
                    if !Task.isCancelled { content.failed = true }
                }
            }
    }
}
