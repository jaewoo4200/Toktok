import AppKit
import ApplicationServices

/// 손쉬운 사용(Accessibility) 권한 확인/요청. 전역 키 이벤트 감시(F-01)에 필요하다 (SPEC 6장, N-05).
enum AccessibilityPermission {
    /// 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용
    private static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    /// 현재 신뢰 상태
    static var isTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// 시스템 프롬프트를 띄우며 확인. 이미 신뢰됐으면 true.
    /// 프롬프트는 비동기로 뜨며 반환값에 영향을 주지 않는다. 호출하면 손쉬운 사용 목록에 앱이 (꺼진 상태로) 등록된다.
    @discardableResult
    static func requestIfNeeded() -> Bool {
        if AXIsProcessTrusted() { return true }
        // kAXTrustedCheckOptionPrompt 의 값. 전역 가변 C 변수를 직접 읽지 않으려고 문자열로 쓴다 (Swift 6 동시성 안전).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// 시스템 설정의 손쉬운 사용 패널 열기
    static func openSystemSettings() {
        guard let settingsURL else { return }
        NSWorkspace.shared.open(settingsURL)
    }
}
