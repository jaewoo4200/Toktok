import Foundation

/// 잠자기 방지 상태가 바뀔 때 보낼 알림 문구 (SPEC F-08). 순수 함수 — 시각 표기는 넘겨받은 시간대로 만든다.
///
/// - 켜짐(무기한): "잠자기 방지 켜짐" / "끌 때까지 Mac 이 잠들지 않습니다 · 디스플레이도 켜 둠"
/// - 켜짐(시간): "잠자기 방지 켜짐 · 1시간" / "15:32 까지 Mac 이 잠들지 않습니다 · 시스템 잠자기만 막음"
/// - 이미 켜진 채 시간을 바꿈: "잠자기 방지 시간 변경 · 30분", 무기한으로 바꾸면 "잠자기 방지 무기한으로 변경"
/// - 만료: "잠자기 방지 꺼짐" / "1시간 동안 켜 둔 뒤 자동으로 꺼졌습니다" (실제로 켜져 있던 시간)
/// - 조건부 켜짐: "잠자기 방지 켜짐 · Xcode 종료까지" / "Xcode 종료 시 자동으로 꺼집니다 · 시스템 잠자기만 막음" (이미 켜져 있었으면 "잠자기 방지 조건 변경 · …")
/// - 조건 충족: "잠자기 방지 꺼짐" / "Xcode 종료 후 자동으로 꺼졌습니다 · 1시간 20분 동안 켜 둠"
public struct CaffeinateNotice: Sendable, Equatable, Hashable {
    public enum Event: Sendable, Equatable, Hashable {
        case activated
        case expired
        /// 조건부 모드에서 기다리던 프로세스가 끝나 꺼졌다
        case conditionMet
    }

    public let event: Event
    public let title: String
    public let body: String

    public init(event: Event, title: String, body: String) {
        self.event = event
        self.title = title
        self.body = body
    }

    /// 켜졌을 때. `duration` 이 nil 이면 무기한, 아니면 `expiresAt` 에 만료 시각이 있어야 한다 (없으면 길이만 적는다).
    /// `wasActive` 가 true 면 이미 켜진 채 시간만 바꾼 것이라 제목을 "시간 변경"/"무기한으로 변경" 으로 쓴다.
    public static func activated(
        duration: TimeInterval?,
        expiresAt: Date?,
        keepsDisplayOn: Bool,
        wasActive: Bool = false,
        timeZone: TimeZone = .current,
        now: Date = Date()
    ) -> CaffeinateNotice {
        let mode = keepsDisplayOn ? "디스플레이도 켜 둠" : "시스템 잠자기만 막음"
        guard let duration, duration > 0 else {
            return CaffeinateNotice(
                event: .activated,
                title: wasActive ? "잠자기 방지 무기한으로 변경" : "잠자기 방지 켜짐",
                body: "끌 때까지 Mac 이 잠들지 않습니다 · \(mode)"
            )
        }
        let length = DurationFormatter.korean(duration)
        let until = expiresAt.map { "\(clockText($0, timeZone: timeZone, now: now)) 까지" } ?? "\(length) 동안"
        return CaffeinateNotice(
            event: .activated,
            title: "\(wasActive ? "잠자기 방지 시간 변경" : "잠자기 방지 켜짐") · \(length)",
            body: "\(until) Mac 이 잠들지 않습니다 · \(mode)"
        )
    }

    /// 정한 시간이 다 돼 스스로 꺼졌을 때. `duration` 은 실제로 켜져 있던 시간 (중간에 시간을 바꿨으면 처음 켠 때부터).
    public static func expired(duration: TimeInterval) -> CaffeinateNotice {
        CaffeinateNotice(
            event: .expired,
            title: "잠자기 방지 꺼짐",
            body: "\(DurationFormatter.korean(duration)) 동안 켜 둔 뒤 자동으로 꺼졌습니다"
        )
    }

    /// 조건부 모드로 켜졌을 때 (`caf until Xcode`). `name` 은 기다리는 앱 이름 또는 "pid 123".
    /// 조사를 붙이지 않는 문형("Xcode 종료까지", "종료 시")이라 이름이 영문이어도 어색하지 않다.
    public static func activatedUntil(name: String, keepsDisplayOn: Bool, wasActive: Bool = false) -> CaffeinateNotice {
        let mode = keepsDisplayOn ? "디스플레이도 켜 둠" : "시스템 잠자기만 막음"
        return CaffeinateNotice(
            event: .activated,
            title: "\(wasActive ? "잠자기 방지 조건 변경" : "잠자기 방지 켜짐") · \(name) 종료까지",
            body: "\(name) 종료 시 자동으로 꺼집니다 · \(mode)"
        )
    }

    /// 기다리던 프로세스가 끝나 스스로 꺼졌을 때. `duration` 은 실제로 켜져 있던 시간.
    public static func conditionMet(name: String, duration: TimeInterval) -> CaffeinateNotice {
        CaffeinateNotice(
            event: .conditionMet,
            title: "잠자기 방지 꺼짐",
            body: "\(name) 종료 후 자동으로 꺼졌습니다 · \(DurationFormatter.korean(duration)) 동안 켜 둠"
        )
    }

    /// "15:32" 처럼 24시간 시:분. 자정을 넘기면 "내일 01:10".
    static func clockText(_ date: Date, timeZone: TimeZone, now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let text = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return text }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "내일 \(text)"
        }
        let day = calendar.dateComponents([.month, .day], from: date)
        return "\(day.month ?? 0)/\(day.day ?? 0) \(text)"
    }
}
