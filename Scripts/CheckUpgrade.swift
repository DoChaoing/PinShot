import AppKit

// Exercise a real Launch Services handoff using only disposable development
// bundles. Pass the same signing identity to both test builds.
let fm = FileManager.default
let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "dist/Development.noindex/PinShot.app", directoryHint: .isDirectory).standardizedFileURL
let root = source.deletingLastPathComponent().appending(path: UUID().uuidString)
let target = root.appending(path: "PinShot.app", directoryHint: .isDirectory)
let identifier = "local.pinshot.mac.dev"
let identity = CommandLine.arguments.dropFirst().first ?? ""
struct Failure: Error { let message: String }

func run(_ path: String, _ args: String...) throws {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = args
    try task.run()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else { throw Failure(message: path) }
}

func stage(_ number: Int, signer: String) throws -> URL {
    let app = root.appending(path: UUID().uuidString + ".app")
    try fm.copyItem(at: source, to: app)
    try run("/usr/bin/plutil", "-replace", "CFBundleVersion", "-string", String(number),
            app.appending(path: "Contents/Info.plist").path)
    try run("/usr/bin/codesign", "--force", "--options", "runtime", "--timestamp=none", "--sign", signer, app.path)
    return app
}

func instances() -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
        !$0.isTerminated && $0.bundleURL?.standardizedFileURL == target
    }
}

func wait(_ seconds: Double, until condition: () -> Bool = { false }) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !condition() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    return condition()
}

func test() throws {
    guard identity.count == 40, Bundle(url: source)?.bundleIdentifier == identifier,
          source.resolvingSymlinksInPath() == source else {
        throw Failure(message: "请先生成开发版，并传入测试签名证书指纹")
    }
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
        for app in instances() { app.terminate() }
        if wait(5, until: { instances().isEmpty }) {
            try? run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                     "-u", target.path)
            try? fm.removeItem(at: root)
        }
    }
    let original = try stage(2, signer: identity)
    let rollback = try stage(1, signer: identity)
    let untrusted = try stage(3, signer: "-")
    let upgrade = try stage(3, signer: identity)
    try fm.moveItem(at: original, to: target)
    try run("/usr/bin/open", "-gn", target.path)
    guard wait(10, until: { instances().first?.isFinishedLaunching == true }),
          let old = instances().first else { throw Failure(message: "无法启动隔离开发版") }
    let pid = old.processIdentifier
    print("隔离开发版 PID \(pid)")
    _ = wait(0.8)
    try fm.removeItem(at: target)
    _ = wait(1.4)
    try fm.moveItem(at: rollback, to: target)
    _ = wait(2.5)
    guard instances().map(\.processIdentifier) == [pid] else { throw Failure(message: "移除或降级触发重启") }
    try fm.removeItem(at: target.appending(path: "Contents"))
    try fm.moveItem(at: untrusted.appending(path: "Contents"), to: target.appending(path: "Contents"))
    _ = wait(1.8)
    guard instances().map(\.processIdentifier) == [pid] else { throw Failure(message: "接受了异签名替换") }
    try fm.removeItem(at: target)
    try fm.moveItem(at: upgrade, to: target)
    try run("/usr/bin/open", "-g", target.path)
    guard wait(15, until: {
        let apps = instances()
        return apps.count == 1 && apps[0].processIdentifier != pid && apps[0].isFinishedLaunching &&
            apps[0].activationPolicy == .accessory && kill(pid, 0) == -1 && errno == ESRCH
    }), let next = instances().first else {
        print("实例状态：", instances().map { ($0.processIdentifier, $0.isFinishedLaunching, $0.activationPolicy.rawValue) })
        print("原进程：", kill(pid, 0), errno)
        throw Failure(message: "未能自动切换到新版")
    }
    print("隔离升级通过：拒绝降级和异签名，自动切换 PID \(pid) → \(next.processIdentifier)")
}

do { try test() }
catch { print(error); exit(1) }
