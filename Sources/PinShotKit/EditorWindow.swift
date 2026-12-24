import AppKit
import SwiftUI

@MainActor
package final class EditorWindow: NSWindow {
    enum Action { case cancel, copy, save, pin }
    package let canvas: EditorCanvas
    weak var originalPin: PinPanel?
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
    }

    func present() {
        NSApp.activate()
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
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
        super.close()
        onClose?(self)
        onClose = nil
    }

    package override func cancelOperation(_ sender: Any?) {
        if !canvas.cancelCurrentInput() { close() }
    }

    package override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let key = event.charactersIgnoringModifiers?.lowercased()
        if let text = firstResponder as? NSTextView, flags == .command {
            switch key {
            case "a": text.selectAll(nil)
            case "c": text.copy(nil)
            case "x": text.cut(nil)
            case "v": text.pasteAsPlainText(nil)
            case "z": text.undoManager?.undo()
            default: break
            }
            if let key, ["a", "c", "x", "v", "z"].contains(key) { return true }
        }
        if flags == [.command, .shift], key == "z" {
            if let text = firstResponder as? NSTextView { text.undoManager?.redo() }
            else { canvas.step(redo: true) }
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
        guard export == nil else { return }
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
                let image = try result.get()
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(EditTool.allCases, id: \.self) { tool in
                    Button { canvas.select(tool) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tool.icon)
                            Text(tool.rawValue)
                        }
                        .font(.system(size: 13, weight: .medium))
                        .frame(height: 32)
                        .padding(.horizontal, 10)
                        .foregroundStyle(canvas.tool == tool ? Color.white : .primary)
                        .background(canvas.tool == tool ? Color.blue : .clear, in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(tool.rawValue)
                }
                Spacer()
                Button { canvas.step() } label: { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!canvas.edits.canUndo).help("撤销 ⌘Z")
                Button { canvas.step(redo: true) } label: { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!canvas.edits.canRedo).help("重做 ⇧⌘Z")
            }
            .padding(.horizontal, 16)
            .frame(height: 50)
            Divider()
            HStack(spacing: 11) {
                if canvas.tool == .crop {
                    Label("拖动框选要保留的区域，松手裁剪。可用 ⌘Z 撤销。", systemImage: "crop")
                } else if canvas.tool == .mosaic {
                    Label("拖动框选马赛克区域。敏感信息建议使用「遮挡」。", systemImage: "square.grid.3x3.fill")
                } else if canvas.tool == .cover {
                    Label("用不透明黑块覆盖敏感信息，导出时始终位于最上层。", systemImage: "rectangle.fill")
                } else {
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
                    Divider().frame(height: 18)
                    Picker("粗细", selection: $canvas.thickness) {
                        Text("细").tag(CGFloat(2))
                        Text("中").tag(CGFloat(4))
                        Text("粗").tag(CGFloat(7))
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 134)
                    Spacer()
                    Text(canvas.tool == .text ? "点击图片输入，回车确认" : "拖动绘制")
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            CanvasHost(canvas: canvas)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 10) {
                let pixels = canvas.edits.pixelSize
                Text(verbatim: "\(Int(pixels.width)) × \(Int(pixels.height)) px")
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
                if canvas.exporting { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { action(.cancel) }.help("放弃编辑 Esc")
                Button("保存 PNG…") { action(.save) }.help("另存为 PNG ⌘S")
                Button("复制") { action(.copy) }.help("复制编辑后的图片 ⌘C")
                Button(updating ? "更新贴图" : "置顶贴图") { action(.pin) }
                    .buttonStyle(.borderedProminent).help("应用并置顶 ⌘T")
            }
            .padding(.horizontal, 18)
            .frame(height: 54)
        }
        .disabled(canvas.exporting)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
