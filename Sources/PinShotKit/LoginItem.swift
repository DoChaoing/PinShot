import ServiceManagement
import SwiftUI

@MainActor
package final class LoginItem: ObservableObject {
    @Published package private(set) var status: SMAppService.Status
    @Published package private(set) var failure: String?
    private let read: () -> SMAppService.Status
    private let change: (Bool) throws -> Void

    package init(read: @escaping () -> SMAppService.Status, change: @escaping (Bool) throws -> Void) {
        self.read = read
        self.change = change
        status = read()
    }

    static func system() -> LoginItem {
        let app = SMAppService.mainApp
        return LoginItem(read: { app.status }) { enable in
            if enable { try app.register() } else { try app.unregister() }
        }
    }

    package func refresh() {
        status = read()
        failure = nil
    }

    package func setEnabled(_ enabled: Bool) {
        refresh()
        if enabled && (status == .enabled || status == .requiresApproval) { return }
        if !enabled && status == .notRegistered { return }
        do {
            try change(enabled)
            refresh()
        } catch {
            refresh()
            if status != .requiresApproval && (status == .enabled) != enabled {
                failure = error.localizedDescription
            }
        }
    }
}

struct LoginItemRow: View {
    @ObservedObject var login: LoginItem
    let endRecording: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "power")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.green.gradient, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text("登录后自动启动").font(.system(size: 13, weight: .medium))
                if login.status == .requiresApproval {
                    Text("请在系统登录项中允许 PinShot").foregroundStyle(.orange)
                } else if let failure = login.failure {
                    Text("修改失败，请检查系统登录项").foregroundStyle(.orange).help(failure)
                } else if login.status == .notFound {
                    Text("请从固定位置的 PinShot.app 启动").foregroundStyle(.secondary)
                } else {
                    Text("登录 Mac 时在菜单栏运行").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11))
            Spacer()
            if login.status == .requiresApproval || login.failure != nil || login.status == .notFound {
                Button("系统设置…") {
                    endRecording()
                    SMAppService.openSystemSettingsLoginItems()
                }
                .buttonStyle(.link)
            }
            if login.status == .requiresApproval {
                Button("移除") { endRecording(); login.setEnabled(false) }
                    .help("取消 PinShot 的登录项注册")
            } else {
                Toggle("登录后自动启动", isOn: Binding(
                    get: { login.status == .enabled },
                    set: { endRecording(); login.setEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
        .padding(.horizontal, 17)
        .frame(height: 56)
    }
}
