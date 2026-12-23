import Foundation

/// 수정키 종류. 왼쪽/오른쪽은 구분하지 않는다.
public enum ModifierKey: String, Codable, Sendable, CaseIterable, Hashable {
    case command
    case option
    case control
    case shift

    /// 사람이 읽는 기호
    public var symbol: String {
        switch self {
        case .command: return "⌘"
        case .option: return "⌥"
        case .control: return "⌃"
        case .shift: return "⇧"
        }
    }
}

/// 판정부에 들어오는 이벤트. 시각은 이벤트 자체의 타임스탬프(초)를 쓴다.
public enum TapEvent: Sendable, Equatable {
    case modifierDown(ModifierKey, at: TimeInterval)
    case modifierUp(ModifierKey, at: TimeInterval)
    /// 다른 키 입력, 마우스 클릭, 두 번째 수정키 동시 누름 등 탭 시퀀스를 무효화하는 사건
    case interruption(at: TimeInterval)
}

/// 판정 파라미터. Alfred 의 동작을 참고한 기본값이다 (RE-01).
public struct TapConfig: Sendable, Equatable, Codable {
    /// 같은 수정키의 **눌림→눌림** 최대 간격(초). 이보다 길면 새 시퀀스의 첫 탭이 된다. RE-01: 0.26 미만에서 발동.
    public var maxTapInterval: TimeInterval
    /// 눌림→눌림 최소 간격(초). 하드웨어 떨림(채터링) 같은 비현실적으로 빠른 눌림은 무시한다. 기본 0.002 초과.
    public var minTapInterval: TimeInterval
    /// 뗌 유예(초). 눌림 뒤 이 시간 안의 뗌은 판정에 아무 영향이 없다. 이보다 늦은 뗌은 롱프레스로 보고 시퀀스를 끊는다. RE-01: 0.3.
    public var releaseGrace: TimeInterval
    /// 트리거에 필요한 탭 수 (더블 탭 = 2)
    public var requiredTaps: Int

    public init(
        maxTapInterval: TimeInterval = 0.26,
        minTapInterval: TimeInterval = 0.002,
        releaseGrace: TimeInterval = 0.3,
        requiredTaps: Int = 2
    ) {
        self.maxTapInterval = maxTapInterval
        self.minTapInterval = minTapInterval
        self.releaseGrace = releaseGrace
        self.requiredTaps = requiredTaps
    }
}

public enum TapOutcome: Sendable, Equatable {
    case none
    /// 유효한 눌림이 시퀀스에 더해졌지만 트리거는 아님 (count = 지금까지 연속 탭 수. 첫 눌림은 1)
    case tap(ModifierKey, count: Int)
    /// requiredTaps 번째 **눌림(down)** 시점에 발생. 뗌을 기다리지 않는다 (RE-01: 두 번째 눌림 즉시 발동).
    case triggered(ModifierKey)
}

/// 순수 상태 머신. UI/OS 의존 없음. 모든 판정은 이벤트에 실린 시각으로만 한다 (타이머 없음).
///
/// 의미 규칙 (RE-01 판정 규칙을 따르되, SPEC F-01 대로 일반 키 입력은 무효 사유로 둔다):
/// - 판정 기준은 **눌림 시각**이다. 같은 키의 눌림이 직전 눌림으로부터 (minTapInterval, maxTapInterval) 구간(양 끝 제외)에 오면 탭 수가 1 늘고,
///   requiredTaps 에 도달하는 눌림에서 `.triggered` 를 반환한다. 새 시퀀스의 첫 눌림은 `.tap(key, count: 1)`.
/// - 트리거 뒤에도 시퀀스는 유지된다: 같은 간격 안에 계속 누르면 `.tap(count: 3, 4, …)` 만 돌려주고 **다시 발동하지 않는다**
///   (Alfred 와 같은 동작이다. 네 번 탭이 패널을 열었다 닫는 일이 없게). 간격이 maxTapInterval 을 넘기면 다시 count 1 부터.
/// - 뗌: 눌림 뒤 releaseGrace 이내의 뗌은 무시한다 (`.none`, 상태 유지). releaseGrace 를 넘긴 뗌은 롱프레스이므로 초기화한다 (`.none`).
///   따라서 "길게 누른 뒤 빠르게 탭" 은 발동하지 않고, 두 번째 탭은 눌림 즉시 발동하므로 얼마나 오래 누르든 상관없다.
/// - 다른 수정키의 눌림: 직전 눌림으로부터 releaseGrace 이내면 조합키로 보고 초기화한다 (`.none`, 새 시퀀스를 시작하지 않는다).
///   그보다 늦으면 그 키의 새 시퀀스가 시작된다 (`.tap(count: 1)`).
/// - `.interruption` (일반 키 입력, 마우스 클릭, 두 수정키 동시 눌림, 앱 전환 등) 은 언제나 초기화한다 (`.none`). ← SPEC F-01, Alfred 와 의도된 차이.
/// - down 없이 온 up 은 초기화. 같은 키의 중복 down(뗌을 놓침) 은 시퀀스를 버리고 그 눌림을 새 첫 탭으로 삼는다 (`.tap(count: 1)`).
/// - 시각이 거꾸로 가는 이벤트(음수 간격)는 초기화한다. 경계 비교는 1e-9 초 오차를 허용한다.
public struct TapStateMachine: Sendable, Equatable {
    public private(set) var config: TapConfig

    /// 진행 중인 탭 시퀀스. nil 이면 초기 상태.
    private var sequence: Sequence?

    /// 경계 비교 오차(초). 업타임처럼 큰 시각끼리 뺄 때 생기는 부동소수 오차를 흡수한다.
    private static let tolerance: TimeInterval = 1e-9

    private struct Sequence: Sendable, Equatable {
        /// 시퀀스를 이루는 수정키
        var key: ModifierKey
        /// 지금까지 연속 탭 수 (첫 눌림 = 1)
        var count: Int
        /// 시퀀스에 마지막으로 더해진 눌림의 시각 (간격·뗌 유예의 기준)
        var lastPressAt: TimeInterval
        /// 시퀀스가 마지막으로 받은 이벤트의 시각 (시각 역행 검사용)
        var lastEventAt: TimeInterval
        /// key 가 지금 눌려 있는지
        var isHeld: Bool
    }

    public init(config: TapConfig = TapConfig()) {
        self.config = config
    }

    public mutating func updateConfig(_ config: TapConfig) {
        self.config = config
        reset()
    }

    public mutating func handle(_ event: TapEvent) -> TapOutcome {
        let time = event.time
        guard time.isFinite else {
            reset()
            return .none
        }
        if let current = sequence, time - current.lastEventAt < -Self.tolerance {
            // 시각이 거꾸로 갔다
            reset()
            return .none
        }
        switch event {
        case let .modifierDown(key, _):
            return press(key, at: time)
        case let .modifierUp(key, _):
            release(key, at: time)
            return .none
        case .interruption:
            // SPEC F-01: 일반 키 입력·클릭·동시 누름 등은 언제나 시퀀스를 무효화한다
            reset()
            return .none
        }
    }

    public mutating func reset() {
        sequence = nil
    }

    // MARK: - 내부 판정

    /// 트리거에 필요한 탭 수. 1 미만 설정은 1 로 본다.
    private var requiredTaps: Int {
        max(1, config.requiredTaps)
    }

    private mutating func press(_ key: ModifierKey, at time: TimeInterval) -> TapOutcome {
        guard var current = sequence else {
            return startSequence(key, at: time)
        }
        let sincePress = time - current.lastPressAt

        if key != current.key {
            // 직전 눌림 직후의 다른 수정키는 조합키로 본다: 초기화만 하고 새 시퀀스는 시작하지 않는다
            if sincePress <= config.releaseGrace + Self.tolerance {
                reset()
                return .none
            }
            return startSequence(key, at: time)
        }

        if current.isHeld {
            // 뗌을 놓친 중복 down: 앞선 시퀀스를 버리고 이 눌림을 새 첫 탭으로 삼는다
            return startSequence(key, at: time)
        }

        // 눌림→눌림 간격은 양 끝 제외 구간 (min, max). 경계 근처(오차 이내)는 경계와 같은 것으로 보고 제외한다.
        if sincePress <= config.minTapInterval + Self.tolerance {
            // 채터링: 탭으로 세지 않는다. 키가 눌린 상태만 기록해 뒤따르는 뗌이 짝 없는 up 이 되지 않게 한다.
            current.isHeld = true
            current.lastEventAt = time
            sequence = current
            return .none
        }
        guard sincePress < config.maxTapInterval - Self.tolerance else {
            // 너무 늦은 눌림: 새 시퀀스의 첫 탭
            return startSequence(key, at: time)
        }

        if current.count < Int.max {
            current.count += 1
        }
        current.lastPressAt = time
        current.lastEventAt = time
        current.isHeld = true
        sequence = current
        // count 는 시퀀스 안에서 계속 늘기만 하므로 requiredTaps 와 같아지는 것은 한 번뿐이다 (재발동 없음)
        return current.count == requiredTaps ? .triggered(key) : .tap(key, count: current.count)
    }

    private mutating func release(_ key: ModifierKey, at time: TimeInterval) {
        guard var current = sequence, current.key == key, current.isHeld else {
            // down 없이 온 up (다른 키의 up 포함)
            reset()
            return
        }
        guard time - current.lastPressAt <= config.releaseGrace + Self.tolerance else {
            // 롱프레스
            reset()
            return
        }
        // 유예 안의 뗌은 판정에 영향이 없다
        current.isHeld = false
        current.lastEventAt = time
        sequence = current
    }

    private mutating func startSequence(_ key: ModifierKey, at time: TimeInterval) -> TapOutcome {
        sequence = Sequence(key: key, count: 1, lastPressAt: time, lastEventAt: time, isHeld: true)
        return requiredTaps == 1 ? .triggered(key) : .tap(key, count: 1)
    }
}

private extension TapEvent {
    var time: TimeInterval {
        switch self {
        case let .modifierDown(_, at: time), let .modifierUp(_, at: time), let .interruption(at: time):
            return time
        }
    }
}

/// 수집부(OS 어댑터)가 쓰는 도우미: flagsChanged 로 얻은 "현재 눌린 수정키 집합"의 이전/이후 차이를 TapEvent 들로 바꾼다.
///
/// 규칙:
/// - new 에 새로 생긴 키마다 `.modifierDown`, 사라진 키마다 `.modifierUp` 을 만든다 (up 먼저, down 나중).
/// - new 에 수정키가 2개 이상 동시에 눌려 있으면 (예: ⌘⇧) 결과는 `[.interruption(at:)]` 하나로 대체한다.
/// - 변화가 없으면 빈 배열.
public enum ModifierTransition {
    public static func events(from old: Set<ModifierKey>, to new: Set<ModifierKey>, at time: TimeInterval) -> [TapEvent] {
        guard old != new else { return [] }
        if new.count >= 2 {
            return [.interruption(at: time)]
        }
        let released = old.subtracting(new).sorted { $0.rawValue < $1.rawValue }
        let pressed = new.subtracting(old).sorted { $0.rawValue < $1.rawValue }
        return released.map { .modifierUp($0, at: time) } + pressed.map { .modifierDown($0, at: time) }
    }
}
