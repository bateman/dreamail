import Foundation
import AppKit
import UserNotifications

/// Native notifications for new mail and due reminders, plus the dock badge.
enum Notifier {
    /// The notification center's delegate. Without one, macOS drops every
    /// notification the app posts while it is frontmost: nothing reaches the
    /// screen or Notification Center, so mail that arrived while DreaMail
    /// was in use was never announced. Set at launch, before any post.
    @MainActor static let presenter = NotificationPresenter()

    @MainActor
    static func installPresenter(on center: NotificationDelegateHolding
                                 = UNUserNotificationCenter.current()) {
        center.delegate = presenter
    }

    /// `resolved` runs once the user has answered (or had answered before).
    static func requestPermission(resolved: @escaping @Sendable () -> Void = {}) {
        UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .badge, .sound]
        ) { _, _ in resolved() }
    }

    /// Posts what `NotificationContent` decided; callers never build the
    /// text themselves, so the privacy default cannot be bypassed.
    /// `done` gets the system's error code, nil when it took the request.
    static func notify(_ request: NotificationContent.Request,
                       done: (@Sendable (Int?) -> Void)? = nil) {
        let content = UNMutableNotificationContent()
        content.title = request.title
        content.body = request.body
        let request = UNNotificationRequest(identifier: request.id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            done?((error as NSError?)?.code)
        }
    }

    /// Withdraws the delivered and pending notifications of a removed
    /// account, plus any from earlier builds whose identifiers name no
    /// account (see `NotificationContent.belongs`).
    /// `kinds`: only those (e.g. new mail when its notifications go off);
    /// nil, every kind.
    static func removeNotifications(forAccount accountId: String,
                                    kinds: Set<NotificationContent.Kind>? = nil) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered.map(\.request.identifier)
                .filter { NotificationContent.belongs($0, toAccount: accountId, kinds: kinds) }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
        center.getPendingNotificationRequests { pending in
            let ids = pending.map(\.identifier)
                .filter { NotificationContent.belongs($0, toAccount: accountId, kinds: kinds) }
            if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
        }
    }

    /// Withdraws the notifications of threads whose mail was deleted.
    static func removeNotifications(withIdentifiers ids: [String]) {
        guard !ids.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Newest `setBadge` call; an older call's late callback must not
    /// repaint over it.
    @MainActor private static var badgeRequest = 0

    /// Error code of the last notification-center badge call; nil when it
    /// succeeded. Shown in Settings (`DockBadge.summary`), never logged.
    @MainActor private(set) static var lastBadgeErrorCode: Int?

    /// Paints `count` on the Dock. Call through `MailStore`, which owns the
    /// count (`DockBadge.Counter`).
    @MainActor
    static func setBadge(_ count: Int) {
        badgeRequest += 1
        let request = badgeRequest
        let label = DockBadge.label(for: count)
        // Classic Dock badge, the documented AppKit API. Whether macOS
        // shows it when the app's notification badges are off in System
        // Settings is not established here; Settings reports that state.
        NSApplication.shared.dockTile.badgeLabel = label
        // Notification-center badge, which other system UI may read. It
        // needs the .badge grant and takes a number. In case it repaints
        // the tile itself (as "999", or cleared when not allowed), the
        // label goes back on once it is done, unless a newer count has been
        // painted meanwhile.
        UNUserNotificationCenter.current().setBadgeCount(
            DockBadge.systemCount(for: count)
        ) { error in
            let code = (error as NSError?)?.code
            Task { @MainActor in
                lastBadgeErrorCode = code
                guard request == badgeRequest else { return }
                NSApplication.shared.dockTile.badgeLabel = label
            }
        }
    }

    /// Removes the badge at quit: the label (gone with the process anyway)
    /// and the notification-center count, which the system keeps after the
    /// process exits. Waits for the system, but never longer than
    /// `timeout`, so quitting cannot hang on it. Delivered notifications
    /// stay.
    @MainActor
    static func clearBadge(timeout: Duration = .seconds(1)) async {
        badgeRequest += 1 // a late `setBadge` callback must not repaint
        NSApplication.shared.dockTile.badgeLabel = ""
        await BoundedWait.run(timeout: timeout) { done in
            UNUserNotificationCenter.current().setBadgeCount(0) { _ in done() }
        }
    }

    /// Reads what the notification settings allow for the badge.
    @MainActor
    static func readBadgeStatus(
        _ done: @escaping @MainActor @Sendable (DockBadge.SystemStatus) -> Void
    ) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let authorization: DockBadge.Authorization
            switch settings.authorizationStatus {
            case .notDetermined: authorization = .notDetermined
            case .denied: authorization = .denied
            default: authorization = .allowed
            }
            let badgeEnabled = settings.badgeSetting == .enabled
            Task { @MainActor in
                done(DockBadge.status(authorization: authorization,
                                      badgeEnabled: badgeEnabled,
                                      lastErrorCode: lastBadgeErrorCode))
            }
        }
    }

    /// What the system settings allow now, for the diagnostic line in
    /// Settings ▸ Accounts. Never logged.
    static func authorization(
        from center: NotificationSettingsReading = UNUserNotificationCenter.current()
    ) async -> NotificationAuthorization {
        let (status, alert) = await center.authorizationAndAlertSetting()
        return NotificationAuthorization(status: status, alertSetting: alert)
    }

    /// System Settings ▸ Notifications.
    static func openNotificationSettings() {
        guard let url = URL(string:
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Shows a notification posted while DreaMail is frontmost as a banner and
/// in Notification Center, as when it is in the background (DEC-122): the
/// user's System Settings still decide what appears.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let foregroundOptions: UNNotificationPresentationOptions = [.banner, .list]

    func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        Self.foregroundOptions
    }
}

/// The center's delegate slot, so a test can check what launch installs.
protocol NotificationDelegateHolding: AnyObject {
    var delegate: (any UNUserNotificationCenterDelegate)? { get set }
}

extension UNUserNotificationCenter: NotificationDelegateHolding {}

/// The two settings the diagnostic needs; a test passes a fake center.
protocol NotificationSettingsReading {
    func authorizationAndAlertSetting() async -> (UNAuthorizationStatus, UNNotificationSetting)
}

extension UNUserNotificationCenter: NotificationSettingsReading {
    func authorizationAndAlertSetting() async -> (UNAuthorizationStatus, UNNotificationSetting) {
        let settings = await notificationSettings()
        return (settings.authorizationStatus, settings.alertSetting)
    }
}

/// macOS's answer for DreaMail's notifications, as Settings shows it.
enum NotificationAuthorization: Equatable {
    case notDetermined, denied
    /// Allowed; `alerts` false when banners and alerts are off in System
    /// Settings, so nothing appears on the desktop.
    case allowed(alerts: Bool)

    init(status: UNAuthorizationStatus, alertSetting: UNNotificationSetting) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        default: self = .allowed(alerts: alertSetting == .enabled)
        }
    }

    var label: String {
        switch self {
        case .notDetermined: "not requested yet"
        case .denied: "not allowed in System Settings"
        case .allowed(alerts: true): "allowed"
        case .allowed(alerts: false): "allowed, but alerts are off in System Settings"
        }
    }
}
