import AppKit
import ImageIO
import Combine
import UniformTypeIdentifiers

/// Only thumbnails stay resident. Decode a full PNG when the user selects it.
@MainActor
package final class ShotHistory: ObservableObject {
    package struct Entry: Identifiable, Sendable {
        package let id: UUID
        let date: Date
        let width: Int
        let height: Int
        let thumbnail: CGImage
    }

    // Only loaded for an explicit copy or save. Reuse the final, flattened PNG.
    package struct PNG: Sendable {
        package let id: UUID
        package let data: Data

        @MainActor package func copy(to board: NSPasteboard) throws {
            board.prepareForNewContents(with: .currentHostOnly)
            guard board.setData(data, forType: .png) else { throw ShotError.clipboardWrite }
        }
    }

    @Published package private(set) var entries: [Entry] = []
    @Published package private(set) var enabled: Bool
    @Published package private(set) var busy = false
    @Published package private(set) var failure: String?
    private let directory: URL
    private let preferences: UserDefaults?
    private var tail: Task<Void, Never>?
    private var revision = 0
    private var generation = 0
    private static let setting = "history.enabled"

    static func application() -> ShotHistory {
        let root = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "local.pinshot.mac.dev")
        return ShotHistory(directory: root.appending(path: "Recent"), preferences: .standard)
    }

    package init(directory: URL, preferences: UserDefaults? = nil) {
        self.directory = directory
        self.preferences = preferences
        enabled = preferences?.object(forKey: Self.setting) as? Bool ?? true
        if enabled { enqueue { folder, _ in try Self.restore(folder) } }
        else { clear() }
    }

    package func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        preferences?.set(value, forKey: Self.setting)
        if !value { clear() }
    }

    package func remember(_ shot: Shot, encoding: Task<Data, Error>? = nil) {
        guard enabled else { return }
        let date = Date()
        enqueue { folder, previous in
            let bytes = try await encoding?.value ?? shot.png()
            var root = folder
            let fm = FileManager.default
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            let url = root.appending(path: shot.id.uuidString + ".png")
            let entry = try Self.entry(id: shot.id, date: date, data: bytes)
            try bytes.write(to: url, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: date], ofItemAtPath: url.path)
            let updated = [entry] + previous.filter { $0.id != shot.id }
            for old in updated.dropFirst(10) { try Self.erase(old.id, from: folder) }
            return Array(updated.prefix(10))
        }
    }

    package func remove(_ id: UUID) {
        enqueue { folder, previous in
            try Self.erase(id, from: folder)
            return previous.filter { $0.id != id }
        }
    }

    package func clear() {
        generation += 1
        entries.removeAll()
        enqueue { folder, _ in
            for file in try Self.files(in: folder) { try FileManager.default.removeItem(at: file) }
            return []
        }
    }

    package func image(_ id: UUID) async throws -> Shot {
        try await read(id) { try Shot.decode($0).identified(by: id) }
    }

    package func preview(_ item: Entry) async throws -> CGImage {
        try await read(item.id) {
            try Self.entry(id: item.id, date: item.date, data: $0, maxPixels: 2048).thumbnail
        }
    }

    package func png(_ id: UUID) async throws -> PNG {
        try await read(id) { bytes in
            guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                  CGImageSourceGetType(source) as String? == UTType.png.identifier,
                  CGImageSourceGetStatus(source) == .statusComplete else { throw ShotError.invalidImage }
            return PNG(id: id, data: bytes)
        }
    }

    private func read<T: Sendable>(_ id: UUID, transform: @escaping @Sendable (Data) throws -> T) async throws -> T {
        await flush()
        try Task.checkCancellation()
        guard enabled, let entry = entries.first(where: { $0.id == id }) else { throw CancellationError() }
        let url = directory.appending(path: id.uuidString + ".png")
        let result = try await Task.detached(priority: .userInitiated) {
            try transform(Data(contentsOf: url))
        }.value
        try Task.checkCancellation()
        guard enabled, entries.contains(where: { $0.id == id && $0.date == entry.date }) else { throw CancellationError() }
        return result
    }

    package func flush() async {
        while let task = tail { await task.value }
    }

    // Serialize changes. Clearing immediately invalidates pending thumbnails and
    // removes files after any in-flight writer has finished.
    private func enqueue(_ operation: @escaping @Sendable (URL, [Entry]) async throws -> [Entry]) {
        let prior = tail
        revision += 1
        let ticket = revision, epoch = generation
        busy = true
        tail = Task { [self] in
            await prior?.value
            defer {
                if revision == ticket { tail = nil; busy = false }
            }
            guard epoch == generation else { return }
            let previous = entries, directory = directory
            do {
                let updated = try await Task.detached(priority: .utility) {
                    try await operation(directory, previous)
                }.value
                guard epoch == generation else { return }
                entries = updated
                failure = nil
            } catch {
                if epoch == generation { failure = "无法更新本机记录：\(error.localizedDescription)" }
            }
        }
    }

    private nonisolated static func erase(_ id: UUID, from folder: URL) throws {
        let url = folder.appending(path: id.uuidString + ".png")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    private nonisolated static func files(in folder: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.pathExtension == "png" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }

    private nonisolated static func restore(_ directory: URL) throws -> [Entry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let files = try files(in: directory).map { url in
            (url, try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date.distantPast)
        }.sorted { $0.1 > $1.1 }
        var loaded: [Entry] = []
        for (url, date) in files {
            guard loaded.count < 10 else { try FileManager.default.removeItem(at: url); continue }
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            if let item = try? entry(id: id, date: date, data: bytes) { loaded.append(item) }
            else { try FileManager.default.removeItem(at: url) }
        }
        return loaded
    }

    private nonisolated static func entry(id: UUID, date: Date, data: Data, maxPixels: Int = 320) throws -> Entry {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw ShotError.invalidImage }
        return Entry(id: id, date: date, width: width, height: height, thumbnail: image)
    }
}
