import AppKit
import UserNotifications

/// 사용자 알림(UNUserNotificationCenter). 권한은 처음 보낼 때 요청한다 (N-05: 기능 사용 시점에 요청, 거부되면 그 기능만 조용히 건너뜀).
///
/// - 권한이 없을 때는 `fallbackToLargeType` 가 true 인 경우에만 Large Type 으로 3초 보여 준다 (워크플로 출력처럼 놓치면 안 되는 것). 그 밖에는 로그만 남긴다.
/// - 식별자는 `<identifierPrefix>.<identifier 또는 UUID>`. 같은 식별자로 다시 보내면 알림 센터의 이전 항목을 대체한다.
/// - 권한 대화상자를 기다리는 동안 상태가 바뀔 수 있으므로, 보내기 직전에 `shouldDeliver` 를 다시 물어 묵은 알림은 버린다.
@MainActor
final class UserNotifier {
    private let identifierPrefix: String
    private(set) var authorization: UNAuthorizationStatus?

    init(identifierPrefix: String = "toktok") {
        self.identifierPrefix = identifierPrefix
    }

    func post(
        title: String,
        body: String,
        fallbackToLargeType: Bool = true,
        identifier: String? = nil,
        shouldDeliver: @escaping @MainActor () -> Bool = { true }
    ) {
        let fullIdentifier = "\(identifierPrefix).\(identifier ?? UUID().uuidString)"
        Task { [weak self] in
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            }
            self?.authorization = status
            guard status == .authorized || status == .provisional else {
                DebugLog.log("notification \(fullIdentifier) (no permission): title \(title.count) chars, body \(body.count) chars")
                if fallbackToLargeType {
                    LargeTypeController.shared.show(title.isEmpty ? body : "\(title)\n\(body)", autoDismiss: .seconds(3))
                }
                return
            }
            guard shouldDeliver() else {
                DebugLog.log("notification \(fullIdentifier) stale, skipped")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            let request = UNNotificationRequest(identifier: fullIdentifier, content: content, trigger: nil)
            do {
                try await center.add(request)
            } catch {
                DebugLog.log("notification \(fullIdentifier) failed: \(error.localizedDescription)")
            }
        }
    }

    /// 알림 센터에 남아 있는 같은 식별자의 알림을 지운다 (상태가 바뀌어 더는 맞지 않을 때).
    func removeDelivered(identifier: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["\(identifierPrefix).\(identifier)"])
    }
}

/// 톡톡이 맨 앞 앱일 때(설정 창 등)도 배너가 뜨게 하는 delegate. `willPresent` 가 없으면 macOS 는 앞에 있는 앱의 알림을 표시하지 않는다.
/// delegate 는 약한 참조라 공유 인스턴스를 영구히 둔다. 앱 시작 때 `install()` 한 번.
final class UserNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = UserNotificationPresenter()

    static func install() {
        UNUserNotificationCenter.current().delegate = shared
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.identifier.hasPrefix("toktok.") ? [.banner, .list] : []
    }
}
