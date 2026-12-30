import AppKit
import OSLog
import Security

/// Capture the running build's identity before an installer moves its bundle.
/// Bundle.main caches Info.plist, so read the replacement through Security.
private struct InstalledUpdate: Sendable {
    let url: URL
    let identifier: String
    let build: Int
    let requirement: String

    init?() {
        let bundle = Bundle.main
        let flags = SecCSFlags(rawValue: 0)
        var running: SecCode?, code: SecStaticCode?, rule: SecRequirement?, text: CFString?
        guard let identifier = bundle.bundleIdentifier,
              ["local.pinshot.mac", "local.pinshot.mac.dev"].contains(identifier),
              let value = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let build = Int(value),
              SecCodeCopySelf(flags, &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, flags, &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, flags, &rule) == errSecSuccess, let rule,
              SecRequirementCopyString(rule, flags, &text) == errSecSuccess, let text else { return nil }
        self.url = bundle.bundleURL.standardizedFileURL
        self.identifier = identifier
        self.build = build
        self.requirement = text as String
    }

    func verifiedBuild() -> Int? {
        let flags = SecCSFlags(rawValue: 0)
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        var code: SecStaticCode?, rule: SecRequirement?, info: CFDictionary?
        guard url.resolvingSymlinksInPath() == url,
              SecRequirementCreateWithString(requirement as CFString, flags, &rule) == errSecSuccess, let rule,
              SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, strict, rule) == errSecSuccess,
              SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let plist = (info as? [String: Any])?[kSecCodeInfoPList as String] as? [String: Any],
              plist["CFBundleIdentifier"] as? String == identifier,
              plist["CFBundleExecutable"] as? String == "PinShot",
              let value = plist["CFBundleVersion"] as? String else { return nil }
        return Int(value)
    }
}

@MainActor
final class UpdateMonitor {
    private let log = Logger(subsystem: "local.pinshot.mac", category: "Upgrade")
    private let installation: InstalledUpdate
    private var sources: [DispatchSourceFileSystemObject] = []
    private var check: Task<Void, Never>?
    private(set) var checking = false
    private(set) var pending = false
    var canRestart: () -> Bool = { false }
    var restart: (URL) -> Void = { _ in }

    init?() {
        guard let installation = InstalledUpdate() else { return nil }
        self.installation = installation
        observe()
        log.notice("Watching build \(installation.build), sources: \(self.sources.count)")
    }

    // Homebrew can move the whole app or replace its contents. Observe only
    // our own files; no timer runs during normal use.
    private func observe() {
        guard sources.isEmpty else { return }
        for file in [installation.url, installation.url.appending(path: "Contents/MacOS/PinShot")] {
            let fd = open(file.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.rename, .delete, .write, .revoke], queue: .main)
            source.setEventHandler { [weak self] in self?.changed() }
            source.setCancelHandler { close(fd) }
            source.activate()
            sources.append(source)
        }
    }

    func stop() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
        check?.cancel()
        check = nil
        checking = false
        pending = false
    }

    private func changed() {
        log.notice("Installation changed")
        stop()
        checking = true
        check = Task { [weak self, installation] in
            // The path may temporarily disappear or hold a partial copy.
            var delay = 1
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard let self else { return }
                if pending && !canRestart() { continue }
                let build = await Task.detached(priority: .utility) {
                    installation.verifiedBuild()
                }.value
                guard !Task.isCancelled else { return }
                guard let build else {
                    if delay >= 4 { checking = false }
                    if delay < 10 { log.notice("Replacement missing, incomplete or untrusted") }
                    pending = false
                    delay = min(delay * 2, 60)
                    continue
                }
                checking = false
                observe()
                log.notice("Verified build \(build)")
                guard build > installation.build else { pending = false; return }
                if canRestart() {
                    pending = false
                    restart(installation.url)
                    return
                }
                pending = true
                delay = 2
            }
        }
    }
}
