import AppKit

// Ask Launch Services to launch only this build, then terminate just the new instance.
let developmentURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("dist/Development.noindex/PinShot.app", isDirectory: true).standardizedFileURL
let url = CommandLine.arguments.dropFirst().first.map {
    URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
} ?? developmentURL
guard let identifier = Bundle(url: url)?.bundleIdentifier,
      ["local.pinshot.mac", "local.pinshot.mac.dev"].contains(identifier) else {
    print("请指定 PinShot.app 路径")
    exit(1)
}
let existing = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
let protectedIDs = Set(existing.map(\.processIdentifier))
guard !existing.contains(where: { $0.bundleURL?.standardizedFileURL == url }) else {
    print("该路径的 PinShot 已在运行。为保护现有贴图，跳过启动检查。")
    exit(2)
}

let config = NSWorkspace.OpenConfiguration()
config.activates = false
config.createsNewApplicationInstance = true

// Launch Services registers even apps in .noindex folders. Only unregister the
// project's test bundle after it exits, never the installed app or a custom path.
@MainActor
func unregisterTestBundle(at url: URL) {
    guard url == developmentURL,
          url.resolvingSymlinksInPath() == url,
          let identifier = Bundle(url: url)?.bundleIdentifier, identifier == "local.pinshot.mac.dev",
          !NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains(where: {
              !$0.isTerminated && $0.bundleURL?.standardizedFileURL == url
          }) else { return }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister")
    tool.arguments = ["-u", url.path]
    do { try tool.run() }
    catch { print("无法运行 lsregister：\(error)"); exit(1) }
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else {
        print("取消开发版注册失败，lsregister 退出码：\(tool.terminationStatus)")
        exit(1)
    }
}

@MainActor
final class LaunchCheck {
    var application: NSRunningApplication?
    var launch: NSKeyValueObservation?
    var termination: NSKeyValueObservation?

    func verify(_ app: NSRunningApplication) {
        application = app
        launch = app.observe(\.isFinishedLaunching, options: [.initial, .new]) { [self] app, _ in
            guard app.isFinishedLaunching else { return }
            DispatchQueue.main.async {
                let ok = app.activationPolicy == .accessory && !app.isTerminated
                print("PinShot 启动完成，PID \(app.processIdentifier)，菜单栏模式：\(ok)")
                self.termination = app.observe(\.isTerminated, options: [.new]) { app, _ in
                    guard app.isTerminated else { return }
                    DispatchQueue.main.async {
                        print("测试实例已退出")
                        unregisterTestBundle(at: url)
                        exit(ok ? 0 : 1)
                    }
                }
                if !app.terminate() { exit(1) }
            }
        }
    }
}

let check = MainActor.assumeIsolated { LaunchCheck() }
NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
    guard let app, !protectedIDs.contains(app.processIdentifier),
          app.bundleIdentifier == identifier, app.bundleURL?.standardizedFileURL == url else {
        print(error?.localizedDescription ?? "启动的应用与构建产物不符")
        exit(1)
    }
    DispatchQueue.main.async { check.verify(app) }
}
DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
    print("等待启动或退出超时")
    check.application?.terminate()
    exit(1)
}
RunLoop.main.run()
