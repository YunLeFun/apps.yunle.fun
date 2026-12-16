import SwiftUI
import UserNotifications
import UIKit

final class InviteAppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        InviteAlerts.shared.registered(deviceToken.map { String(format: "%02x", $0) }.joined())
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        InviteAlerts.shared.failed()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.notification.request.content.userInfo["kind"] as? String == "room_invite" {
            Task { @MainActor in InviteAlerts.shared.openInbox = true }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        guard notification.request.content.userInfo["kind"] as? String == "room_invite" else {
            completionHandler([])
            return
        }
        Task { @MainActor in InviteAlerts.shared.refreshID = UUID() }
        completionHandler([.banner, .sound])
    }
}

@MainActor
final class InviteAlerts: ObservableObject {
    static let shared = InviteAlerts()
    @Published var openInbox = false
    @Published var refreshID = UUID()
    @Published private(set) var busy = false
    @Published private(set) var enabled = false
    @Published private(set) var notice: String?
    @Published private(set) var denied = false
    private weak var accounts: AccountStore?
    private var owner: UUID?
    private var attempt = UUID()
    private let defaults = UserDefaults.standard
    private let service = NativeRoomCreationService()
    private let preference = "invitePush.account"
    private let deviceKey = "invitePush.installation"
    private struct Reply: Decodable { let ok: Bool; let enabled: Bool }

    func activate(_ accounts: AccountStore) async {
        self.accounts = accounts
        if owner != accounts.identityGeneration {
            owner = accounts.identityGeneration
            attempt = UUID()
            busy = false
            denied = false
            notice = nil
            enabled = false
        }
        guard !accounts.isRestoring, !busy else { return }
        guard let uid = accounts.user?.id, accounts.user?.isUsable == true,
              defaults.string(forKey: preference) == uid else {
            if defaults.string(forKey: deviceKey) != nil { await disable() }
            return
        }
        let status = await UNUserNotificationCenter.current().notificationSettings()
        guard owner == accounts.identityGeneration, !Task.isCancelled else { return }
        if status.authorizationStatus == .denied {
            await disable()
            denied = true
        } else if status.authorizationStatus == .authorized {
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    func enable() async {
        guard !busy, let accounts, accounts.user?.isUsable == true else { return }
        busy = true
        denied = false
        notice = nil
        let token = UUID()
        attempt = token
        do {
            let reply = try await post(["action": "status"], accounts)
            guard token == attempt else { return }
            guard reply.ok && reply.enabled else {
                busy = false
                notice = "远程提醒暂未开放，仍可在这里查看邀请。"
                return
            }
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard token == attempt, owner == accounts.identityGeneration else { return }
            guard allowed else { denied = true; busy = false; return }
            defaults.set(accounts.user?.id, forKey: preference)
            UIApplication.shared.registerForRemoteNotifications()
            Task {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                if token == attempt && busy { failed() }
            }
        } catch {
            if token == attempt { failed() }
        }
    }

    private func post(_ fields: [String: String], _ accounts: AccountStore) async throws -> Reply {
        let access = AccountRequestAccess<NativeRoomCreationError>(accounts: accounts)
        return try await access.perform(boundary: access.boundary) { identity in
            try await service.sessionPost("v1/rooms/invite-push", fields: fields, identity: identity)
        }
    }

    func registered(_ device: String) {
        guard let accounts, owner == accounts.identityGeneration, let uid = accounts.user?.id,
              defaults.string(forKey: preference) == uid else { return }
        let installation = defaults.string(forKey: deviceKey) ?? UUID().uuidString.lowercased()
        defaults.set(installation, forKey: deviceKey)
        let token = attempt
        Task {
            let reply = try? await post(["action": "register", "device": device, "installation": installation], accounts)
            guard token == attempt else {
                if defaults.string(forKey: deviceKey) != installation { try? await service.unlinkPush(installation) }
                return
            }
            busy = false
            if reply?.ok == true && reply?.enabled == true { enabled = true; notice = nil }
            else { failed() }
        }
    }

    func failed() {
        busy = false
        notice = "暂时无法连接推送服务，请稍后重试。站内邀请不受影响。"
    }

    func disable() async {
        let token = UUID()
        attempt = token
        busy = true
        enabled = false
        defaults.removeObject(forKey: preference)
        UIApplication.shared.unregisterForRemoteNotifications()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        defer { if token == attempt { busy = false } }
        guard let id = defaults.string(forKey: deviceKey) else { return }
        do {
            try await service.unlinkPush(id)
            if token == attempt { defaults.removeObject(forKey: deviceKey); notice = nil }
        } catch {
            if token == attempt { notice = "已停止本机提醒，联网后将重试取消订阅。" }
        }
    }
}

struct InviteAlertSettings: View {
    @ObservedObject private var alerts = InviteAlerts.shared
    @Environment(\.openURL) private var openURL
    var body: some View {
        Form {
            Section {
                Toggle("游戏邀请提醒", isOn: Binding(get: { alerts.enabled }, set: { value in
                    Task { if value { await alerts.enable() } else { await alerts.disable() } }
                })).disabled(alerts.busy)
                if alerts.busy { ProgressView("正在更新提醒") }
                if alerts.denied {
                    Button("前往系统设置允许通知") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
                if let notice = alerts.notice { Text(notice).foregroundStyle(.secondary) }
            } footer: {
                Text("开启后，互关好友发来游戏邀请时会收到系统通知。通知不展示好友姓名或房间号。切换账号后需重新开启。")
            }
        }.navigationTitle("邀请提醒").navigationBarTitleDisplayMode(.inline)
    }
}
