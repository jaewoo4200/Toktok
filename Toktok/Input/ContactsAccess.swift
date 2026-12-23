import AppKit
import Contacts

/// 연락처 권한 (SPEC 6장, F-07). 첫 연락처 검색 시점에 요청하고, 거부되면 연락처 프로바이더만 비활성화된다 (N-05).
enum ContactsAccess {
    private static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")

    static var status: CNAuthorizationStatus {
        CNContactStore.authorizationStatus(for: .contacts)
    }

    static var isAuthorized: Bool {
        status == .authorized
    }

    /// 아직 묻지 않은 상태 (요청하면 시스템 대화상자가 뜬다)
    static var isUndetermined: Bool {
        status == .notDetermined
    }

    /// 시스템 대화상자로 요청. 이미 거부됐으면 대화상자 없이 false.
    static func request() async -> Bool {
        let store = CNContactStore()
        return (try? await store.requestAccess(for: .contacts)) ?? false
    }

    static var statusDescription: String {
        switch status {
        case .authorized: return "허용됨"
        case .denied: return "거부됨"
        case .restricted: return "제한됨"
        case .notDetermined: return "아직 요청 안 함"
        @unknown default: return "알 수 없음"
        }
    }

    /// 시스템 설정 > 개인정보 보호 및 보안 > 연락처
    static func openSystemSettings() {
        guard let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }
}
