import AppKit
import ImageIO
import os
import UniformTypeIdentifiers

enum ShotError: LocalizedError {
    case invalidImage, clipboardEmpty, clipboardWrite, encode, displayChanged

    var errorDescription: String? {
        switch self {
        case .invalidImage: "无法处理这张图片，请尝试其他图片或更小的选区。"
        case .clipboardEmpty: "剪贴板里没有可用的图片。请先复制图片内容，再选择贴图。"
        case .clipboardWrite: "无法写入剪贴板，请重试。"
        case .encode: "无法将图片转换为 PNG。"
        case .displayChanged: "显示器发生变化，请重新截图。"
        }
    }
}

package struct Shot: Sendable {
    package let id: UUID
    package let image: CGImage
    package let size: CGSize

    package init(_ image: CGImage, size: CGSize, id: UUID = UUID()) {
        self.id = id
        self.image = image
        self.size = size
    }

    func identified(by id: UUID) -> Shot { Shot(image, size: size, id: id) }

    package func cropped(to selection: CGRect) throws -> Shot {
        let geometry = CaptureGeometry(screen: CGRect(origin: .zero, size: size),
                                       pixels: CGSize(width: image.width, height: image.height))
        guard let pixels = geometry.pixelRect(selection) else { throw ShotError.invalidImage }
        if pixels.size == geometry.pixels { return self }
        guard let region = image.cropping(to: pixels) else { throw ShotError.invalidImage }

        // CGImage.cropping shares storage with the full screen. Detach it before keeping a pin.
        let rgb = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let space = rgb ?? CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: region.width, height: region.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                          CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw ShotError.invalidImage }
        context.setBlendMode(.copy)
        context.draw(region, in: CGRect(origin: .zero, size: pixels.size))
        guard let copy = context.makeImage() else { throw ShotError.invalidImage }
        return Shot(copy, size: CGSize(width: pixels.width * size.width / CGFloat(image.width),
                                      height: pixels.height * size.height / CGFloat(image.height)))
    }

    package func png() throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw ShotError.encode }
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * CGFloat(image.width) / size.width,
            kCGImagePropertyDPIHeight: 72 * CGFloat(image.height) / size.height,
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ShotError.encode }
        return data as Data
    }

    package func save(to url: URL) throws {
        try png().write(to: url, options: .atomic)
    }

    package static func decode(_ data: Data) throws -> Shot {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 100_000_000 / height else { throw ShotError.invalidImage }
        // Decode on the worker while the bytes are available, before the layer asks
        // for pixels. Only images with a nontrivial EXIF orientation need a transform.
        var options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        let decoded: CGImage?
        if (info[kCGImagePropertyOrientation] as? Int ?? 1) == 1 {
            decoded = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
        } else {
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            options[kCGImageSourceCreateThumbnailWithTransform] = true
            options[kCGImageSourceThumbnailMaxPixelSize] = max(width, height)
            decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let image = decoded else { throw ShotError.invalidImage }
        let dpi = (info[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let scale: CGFloat = abs(dpi - 144) < 1 ? 2 : 1
        return Shot(image, size: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
    }

    @MainActor package static func read(from board: NSPasteboard) async throws -> Shot {
        let types: [NSPasteboard.PasteboardType] = [
            .png, .tiff, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier),
            .init(UTType.gif.identifier), .init(UTType.webP.identifier),
        ]
        // Read only image data, never follow a clipboard URL or a file reference.
        let version = board.changeCount
        let available = Set(board.types ?? [])
        for type in types where available.contains(type) {
            guard board.changeCount == version else { break }
            if let data = board.data(forType: type),
               let shot = try? await Task.detached(priority: .userInitiated, operation: { try decode(data) }).value {
                return shot
            }
        }
        throw ShotError.clipboardEmpty
    }

    @MainActor package func copy(to board: NSPasteboard, onEncode: ((Task<Data, Error>) -> Void)? = nil) throws -> Task<Bool, Error> {
        // Publish a promise immediately so an early ⌘V cannot paste the previous image.
        let provider = PNGProvider()
        let encoding = provider.encode(self)
        let item = NSPasteboardItem()
        guard item.setDataProvider(provider, forTypes: [.png]) else { throw ShotError.clipboardWrite }
        board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { throw ShotError.clipboardWrite }
        onEncode?(encoding)
        let version = board.changeCount
        return Task {
            let data = try await encoding.value
            guard board.changeCount == version else { return false }
            // Resolve the original item, without claiming the pasteboard again.
            guard item.setData(data, forType: .png) else { throw ShotError.clipboardWrite }
            return true
        }
    }
}

private final class PNGProvider: NSObject, NSPasteboardItemDataProvider, Sendable {
    private let result = OSAllocatedUnfairLock<Data?>(initialState: nil)
    private let ready = DispatchGroup()

    func encode(_ shot: Shot) -> Task<Data, Error> {
        ready.enter()
        return Task.detached(priority: .userInitiated) { [self] in
            defer { ready.leave() }
            let data = try shot.png()
            result.withLock { $0 = data }
            return data
        }
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        // AppKit requires a synchronous reply only if somebody pastes before encoding
        // finishes. The encoder never dispatches back to the UI thread.
        ready.wait()
        if let data = result.withLock({ $0 }) { item.setData(data, forType: type) }
    }
}

@MainActor
enum ImageActions {
    static weak var history: ShotHistory?
    private static var lastClipboard: (change: Int, id: UUID)?
    private static var pending = 0
    private static var terminating = false
    private static var encoding: (change: Int, shot: Shot)?
    static var busy: Bool { pending > 0 || terminating || history?.busy == true }

    static func shouldTerminate() -> NSApplication.TerminateReply {
        if let history, history.busy { write { await history.flush() } }
        guard pending > 0 else { return .terminateNow }
        terminating = true
        return .terminateLater
    }

    private static func write(_ operation: @escaping @MainActor () async throws -> Void) {
        pending += 1
        Task {
            defer {
                pending -= 1
                if pending == 0, terminating {
                    // Clipboard encoding and history thumbnails can finish on separate
                    // tasks. Wait for the record writer before allowing the app to quit.
                    Task {
                        await ImageActions.history?.flush()
                        NSApp.reply(toApplicationShouldTerminate: true)
                    }
                }
            }
            do { try await operation() } catch { showError(error) }
        }
    }

    static func copy(_ shot: Shot) {
        do {
            let copy = try shot.copy(to: .general) { history?.remember(shot, encoding: $0) }
            let change = NSPasteboard.general.changeCount
            lastClipboard = (change, shot.id)
            encoding = (change, shot)
            write {
                defer { if encoding?.change == change { encoding = nil } }
                if try await copy.value { Feedback.show("已复制到剪贴板") }
            }
        } catch { showError(error) }
    }

    static func copy(_ png: ShotHistory.PNG) {
        do {
            try png.copy(to: .general)
            lastClipboard = (NSPasteboard.general.changeCount, png.id)
            Feedback.show("已复制到剪贴板")
        } catch { showError(error) }
    }

    static func paste() async throws -> Shot {
        // A quick copy → pin should not wait for our own provider or decode the same pixels again.
        if let encoding, encoding.change == NSPasteboard.general.changeCount { return encoding.shot }
        let change = NSPasteboard.general.changeCount
        let shot = try await Shot.read(from: .general)
        if let lastClipboard, lastClipboard.change == change { return shot.identified(by: lastClipboard.id) }
        lastClipboard = (change, shot.id)
        return shot
    }

    static func save(_ shot: Shot) {
        savePNG(remember: shot) { try shot.png() }
    }

    static func save(_ png: ShotHistory.PNG) {
        savePNG { png.data }
    }

    private static func savePNG(remember shot: Shot? = nil, bytes: @escaping @Sendable () throws -> Data) {
        NSApp.activate()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        panel.nameFieldStringValue = "PinShot \(formatter.string(from: Date())).png"
        panel.title = "保存图片"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write {
            let encoding = Task.detached(priority: .userInitiated, operation: bytes)
            let data = try await encoding.value
            try await Task.detached(priority: .userInitiated) { try data.write(to: url, options: .atomic) }.value
            if let shot { history?.remember(shot, encoding: encoding) }
            if terminating { await history?.flush() }
            Feedback.show("图片已保存")
        }
    }

    static func showError(_ error: Error) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "PinShot"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
