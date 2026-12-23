import Foundation

/// 수정키 **한 번 탭** 판정 (F-30 드래그 휠). 순수 상태 머신, 타이머 없음. 시각은 이벤트에 실린 값(초)만 쓴다.
///
/// `TapStateMachine(requiredTaps: 1)` 은 눌림 즉시 발동해 롱프레스·조합키(⌘Tab, ⌃→)도 탭으로 쳤다. 이 판정은 SPEC F-01 의 탭 정의
/// (짧게 눌렀다 뗌, 그 사이에 다른 키 없음)를 따라 **뗌 시점**에 발동한다.
///
/// 규칙:
/// - 대기 중인 눌림이 없을 때의 `.modifierDown(k)` 은 새 탭 후보가 된다 (`.none`). 직전 키를 뗀 뒤라면 다른 키여도 조합으로 보지 않는다
///   (⇧ 탭 직후의 ⌘ 탭도 각각 발동해 휠 분류를 바꿀 수 있다).
/// - 대기 중에 다른 키의 눌림이 오면 조합키로 보고 초기화한다 (`.none`, 새 후보도 만들지 않는다).
///   같은 키의 중복 눌림(뗌을 놓침)은 그 눌림을 새 후보로 삼는다.
/// - `.modifierUp(k)`: 대기 중인 키와 같고 눌림 뒤 `releaseGrace` 이내면 `.triggered(k)` 를 돌려주고 초기화한다. 그 밖(롱프레스, 다른 키의 뗌,
///   짝 없는 뗌)은 초기화하고 `.none`.
/// - `.interruption` (일반 키 입력, 두 수정키 동시 눌림 등)은 언제나 초기화한다.
/// - 시각이 거꾸로 가거나 유한하지 않으면 초기화한다. 경계 비교는 1e-9 초 오차를 허용한다.
/// - 빠른 연속 탭은 각각 발동한다 (휠을 연 키를 다시 톡 치면 닫히게). `maxTapInterval`·`minTapInterval`·`requiredTaps` 는 쓰지 않는다.
public struct SingleTapDetector: Sendable, Equatable {
    /// 뗌을 기다리는 눌림
    public struct Press: Sendable, Equatable {
        public var key: ModifierKey
        public var at: TimeInterval
    }

    public private(set) var config: TapConfig
    /// 지금 뗌을 기다리는 눌림. nil 이면 초기 상태.
    public private(set) var pendingPress: Press?

    /// 경계 비교 오차(초). TapStateMachine 과 같다.
    private static let tolerance: TimeInterval = 1e-9

    public init(config: TapConfig = TapConfig()) {
        self.config = config
    }

    public mutating func updateConfig(_ config: TapConfig) {
        self.config = config
        reset()
    }

    public mutating func reset() {
        pendingPress = nil
    }

    public mutating func handle(_ event: TapEvent) -> TapOutcome {
        let time: TimeInterval
        switch event {
        case let .modifierDown(_, t), let .modifierUp(_, t), let .interruption(t):
            time = t
        }
        guard time.isFinite else {
            reset()
            return .none
        }
        if let pending = pendingPress, time - pending.at < -Self.tolerance {
            // 시각이 거꾸로 갔다
            reset()
            return .none
        }
        switch event {
        case let .modifierDown(key, _):
            if let pending = pendingPress, pending.key != key {
                // 쥐고 있는 키에 다른 키가 더해졌다: 조합키
                reset()
                return .none
            }
            pendingPress = Press(key: key, at: time)
            return .none
        case let .modifierUp(key, _):
            defer { reset() }
            guard let pending = pendingPress, pending.key == key,
                  time - pending.at <= config.releaseGrace + Self.tolerance
            else { return .none }
            return .triggered(key)
        case .interruption:
            reset()
            return .none
        }
    }
}
