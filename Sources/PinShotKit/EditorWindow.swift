import AppKit
import SwiftUI

@MainActor
package final class EditorWindow: NSWindow {
    enum Action { case cancel, copy, save, pin }
    package let canvas: EditorCanvas
    private weak var originalPin: PinPanel?
    package var onClose: ((EditorWindow) -> Void)?
    private let commit: (Shot, CGRect) -> Void
    private var export: Task<Void, Never>?

    package init(shot: Shot, originalPin: PinPanel? = nil, commit: @escaping (Shot, CGRect) -> Void) {
        canvas = EditorCanvas(shot)
        self.commit = commit
        self.originalPin = originalPin
        let screen = NSScreen.atPointer?.visibleFrame.size ?? CGSize(width: 1000, height: 760)
        let size = CGSize(width: min(880, screen.width * 0.9), height: min(640, screen.height * 0.85))
        super.init(contentRect: CGRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        title = "编辑图片 · PinShot"
        isReleasedWhenClosed = false
        isRestorable = false
        contentMinSize = CGSize(width: 660, height: 390)
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let root = EditorView(canvas: canvas, updating: originalPin != nil) { [weak self] action in
            self?.perform(action)
        }
        contentView = NSHostingView(rootView: root)
        setContentSize(size)
        center()
        originalPin?.editorWindow = self
    }

    func present(selecting tool: EditTool? = nil) {
        NSApp.activate()
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        guard !canvas.isTyping, !canvas.isDrawing, !canvas.exporting else { return }
        if let tool { canvas.select(tool) }
        makeFirstResponder(canvas)
    }

    package override func becomeKey() {
        super.becomeKey()
        level = .floating
    }

    package override func resignKey() {
        super.resignKey()
        level = .normal
    }

    package override func close() {
        export?.cancel()
        export = nil
        if originalPin?.editorWindow === self { originalPin?.editorWindow = nil }
        super.close()
        onClose?(self)
        onClose = nil
    }

    package override func cancelOperation(_ sender: Any?) {
        if !canvas.cancelCurrentInput() { close() }
    }

    // Unmodified tool keys may bypass AppKit's menu key equivalents.
    package override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           selectTool(event) { return }
        super.sendEvent(event)
    }

    private func selectTool(_ event: NSEvent) -> Bool {
        guard !(firstResponder is NSTextView), !canvas.isTyping, !canvas.isDrawing, !canvas.exporting,
              let tool = EditTool.matching(event.charactersIgnoringModifiers) else { return false }
        canvas.select(tool)
        return true
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let text = firstResponder as? NSTextView, text.handleEditingShortcut(event) { return true }
        if flags.isEmpty, selectTool(event) { return true }
        if flags == [.command, .shift], key == "z" {
            canvas.step(redo: true)
            return true
        }
        if flags == .command {
            switch key {
            case "z": canvas.step()
            case "w": close()
            case "c": perform(.copy)
            case "s": perform(.save)
            case "t": perform(.pin)
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func perform(_ action: Action) {
        if action == .cancel { close(); return }
        guard export == nil, !canvas.isDrawing else { return }
        canvas.finishText()
        let snapshot = canvas.edits
        canvas.exporting = true
        export = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try snapshot.render() }
            let result = await worker.result
            guard let self, !Task.isCancelled else { return }
            self.canvas.exporting = false
            self.export = nil
            do {
                let image = try result.get().identified(by: snapshot.source.id)
                switch action {
                case .copy: ImageActions.copy(image)
                case .save: ImageActions.save(image)
                case .pin:
                    self.commit(image, snapshot.visible)
                    self.close()
                case .cancel: break
                }
            } catch { ImageActions.showError(error) }
        }
    }
}

private struct CanvasHost: NSViewRepresentable {
    let canvas: EditorCanvas
    func makeNSView(context: Context) -> EditorCanvas { canvas }
    func updateNSView(_ nsView: EditorCanvas, context: Context) {}
}

private struct EditorView: View {
    @ObservedObject var canvas: EditorCanvas
    let updating: Bool
    let action: (EditorWindow.Action) -> Void
    @Environment(\.colorScheme) private var appearance

    private var surface: Color {
        appearance == .dark ? Color(red: 0.13, green: 0.15, blue: 0.19) : Color(red: 0.977, green: 0.982, blue: 0.997)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach(EditTool.allCases, id: \.self) { tool in
                    if tool == .mosaic || tool == .crop {
                        Divider().frame(height: 20).padding(.horizontal, 3)
                    }
                    ToolButton(tool: tool, selected: canvas.tool == tool) { canvas.select(tool) }
                }
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    Button { canvas.step() } label: {
                        Image(systemName: "arrow.uturn.backward").frame(width: 34, height: 30).contentShape(Rectangle())
                    }
                    .disabled(!canvas.edits.canUndo).help("撤销 ⌘Z")
                    Divider().frame(height: 16)
                    Button { canvas.step(redo: true) } label: {
                        Image(systemName: "arrow.uturn.forward").frame(width: 34, height: 30).contentShape(Rectangle())
                    }
                    .disabled(!canvas.edits.canRedo).help("重做 ⇧⌘Z")
                }
                .buttonStyle(.plain)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            Divider()
            HStack(spacing: 10) {
                if canvas.tool == .crop {
                    Label("拖动框选要保留的区域，松手裁剪。可用 ⌘Z 撤销。", systemImage: "crop")
                } else if canvas.tool == .mosaic {
                    Label("拖动框选马赛克区域。敏感信息建议使用「遮挡」。", systemImage: "square.grid.3x3.fill")
                } else if canvas.tool == .cover {
                    Label("用不透明黑块覆盖敏感信息，导出时始终位于最上层。", systemImage: "rectangle.fill")
                } else {
                    Text("颜色").fontWeight(.medium)
                    ForEach(InkColor.allCases, id: \.self) { ink in
                        Button {
                            canvas.finishText()
                            canvas.color = ink
                        } label: {
                            Circle().fill(Color(cgColor: ink.cg))
                                .overlay(Circle().strokeBorder(.primary.opacity(0.16), lineWidth: 0.7))
                                .frame(width: 18, height: 18)
                                .padding(3)
                                .overlay(Circle().strokeBorder(canvas.color == ink ? Color.accentColor : .clear, lineWidth: 1.6))
                        }
                        .buttonStyle(.plain).accessibilityLabel("\(ink.rawValue)色")
                    }
                    Divider().frame(height: 18).padding(.horizontal, 3)
                    Text(canvas.tool == .text ? "字号" : "粗细").fontWeight(.medium)
                    Picker("粗细", selection: $canvas.thickness) {
                        Text(canvas.tool == .text ? "小" : "细").tag(CGFloat(2))
                        Text("中").tag(CGFloat(4))
                        Text(canvas.tool == .text ? "大" : "粗").tag(CGFloat(7))
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 134)
                    Spacer()
                    Text(canvas.tool.shiftHint ?? (canvas.tool == .text ? "点击图片输入，回车确认" : "拖动绘制\(canvas.tool.rawValue)"))
                        .lineLimit(1)
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
            .background(.primary.opacity(0.03))
            CanvasHost(canvas: canvas)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 10) {
                let pixels = canvas.edits.pixelSize
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.dashed").foregroundStyle(.blue)
                    Text(verbatim: "\(Int(pixels.width)) × \(Int(pixels.height)) px")
                        .font(.system(size: 12, weight: .medium, design: .rounded)).monospacedDigit()
                }
                .foregroundStyle(.secondary)
                if canvas.exporting { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { action(.cancel) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .padding(.horizontal, 6).help("放弃编辑 Esc")
                Button { action(.save) } label: { Label("保存 PNG…", systemImage: "square.and.arrow.down") }
                    .help("另存为 PNG ⌘S")
                Button { action(.copy) } label: { Label("复制", systemImage: "doc.on.doc") }
                    .help("复制编辑后的图片 ⌘C")
                Button { action(.pin) } label: {
                    Label(updating ? "更新贴图" : "新建贴图", systemImage: "pin.fill")
                }
                .buttonStyle(.borderedProminent).tint(.blue).help(updating ? "更新贴图 ⌘T" : "新建贴图 ⌘T")
            }
            .controlSize(.large)
            .padding(.horizontal, 18)
            .frame(height: 60)
        }
        .disabled(canvas.exporting)
        .background(surface)
    }
}

private struct ToolButton: View {
    let tool: EditTool
    let selected: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: tool.icon)
                Text(tool.rawValue)
            }
            .font(.system(size: 13, weight: .medium))
            .frame(height: 34)
            .padding(.horizontal, 9)
            .foregroundStyle(selected ? Color.white : .primary)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(LinearGradient(colors: [Color(red: 0.12, green: 0.56, blue: 1), .blue],
                                             startPoint: .top, endPoint: .bottom))
                        .shadow(color: .blue.opacity(0.22), radius: 4, y: 2)
                } else if hover.active {
                    RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.075))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.active = $0 }
        .help("\(tool.rawValue)  \(tool.shortcut)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
