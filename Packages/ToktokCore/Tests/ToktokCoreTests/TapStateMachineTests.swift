import Foundation
import Testing
@testable import ToktokCore

private extension TapStateMachine {
    /// down → up 한 번을 넣고 down 의 결과를 돌려준다. 짧은 탭의 up 은 언제나 `.none` 이어야 한다.
    mutating func tap(
        _ key: ModifierKey,
        down: TimeInterval,
        up: TimeInterval,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> TapOutcome {
        let outcome = handle(.modifierDown(key, at: down))
        #expect(handle(.modifierUp(key, at: up)) == .none, sourceLocation: sourceLocation)
        return outcome
    }

    var isInitial: Bool {
        self == TapStateMachine(config: config)
    }
}

@Suite("TapStateMachine")
struct TapStateMachineTests {
    /// 업타임처럼 큰 기준 시각. 큰 값끼리 빼면 간격에 1e-12 수준의 오차가 섞인다.
    static let t0: TimeInterval = 12_345.600

    @Test func defaultConfigMatchesFindings() {
        let config = TapConfig()
        #expect(config.maxTapInterval == 0.26)
        #expect(config.minTapInterval == 0.002)
        #expect(config.releaseGrace == 0.3)
        #expect(config.requiredTaps == 2)
    }

    // MARK: - 눌림 기준 판정

    @Test(arguments: ModifierKey.allCases)
    func doubleTapTriggersOnSecondPress(key: ModifierKey) {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(key, at: t)) == .tap(key, count: 1))
        #expect(machine.handle(.modifierUp(key, at: t + 0.05)) == .none)
        // 뗌을 기다리지 않고 두 번째 눌림에서 발동
        #expect(machine.handle(.modifierDown(key, at: t + 0.2)) == .triggered(key))
        #expect(machine.handle(.modifierUp(key, at: t + 0.25)) == .none)
    }

    @Test func firstPressIsCountOne() {
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.option, at: Self.t0)) == .tap(.option, count: 1))
        #expect(!machine.isInitial)
    }

    @Test func pressesTooFarApartDoNotTrigger() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        // 300ms 간격: 새 시퀀스의 첫 탭
        #expect(machine.tap(.command, down: t + 0.3, up: t + 0.35) == .tap(.command, count: 1))
        // 새 시퀀스 기준으로는 정상 더블 탭
        #expect(machine.tap(.command, down: t + 0.5, up: t + 0.55) == .triggered(.command))
    }

    @Test func chatterPressIsNotCounted() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierUp(.command, at: t + 0.0005)) == .none)
        // 1ms 만의 눌림은 하드웨어 떨림: 탭으로 세지 않는다
        #expect(machine.handle(.modifierDown(.command, at: t + 0.001)) == .none)
        #expect(machine.handle(.modifierUp(.command, at: t + 0.05)) == .none)
        // 진짜 두 번째 눌림은 첫 눌림 기준으로 판정된다
        #expect(machine.handle(.modifierDown(.command, at: t + 0.2)) == .triggered(.command))
    }

    @Test func chatterNeverFiresTwice() {
        let t = Self.t0
        // requiredTaps 1 에서도 떨림이 두 번째 발동을 만들지 않는다
        var single = TapStateMachine(config: TapConfig(requiredTaps: 1))
        #expect(single.handle(.modifierDown(.shift, at: t)) == .triggered(.shift))
        #expect(single.handle(.modifierUp(.shift, at: t + 0.0005)) == .none)
        #expect(single.handle(.modifierDown(.shift, at: t + 0.001)) == .none)
        #expect(single.handle(.modifierUp(.shift, at: t + 0.04)) == .none)

        // 발동 직후의 떨림도 시퀀스를 새로 시작하지 않으므로 다음 탭이 재발동하지 않는다
        var double = TapStateMachine()
        #expect(double.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        #expect(double.handle(.modifierDown(.command, at: t + 0.2)) == .triggered(.command))
        #expect(double.handle(.modifierUp(.command, at: t + 0.2005)) == .none)
        #expect(double.handle(.modifierDown(.command, at: t + 0.201)) == .none)
        #expect(double.handle(.modifierUp(.command, at: t + 0.25)) == .none)
        #expect(double.handle(.modifierDown(.command, at: t + 0.4)) == .tap(.command, count: 3))
    }

    // MARK: - 뗌

    @Test func releaseWithinGraceIsIgnored() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierUp(.command, at: t + 0.1)) == .none)
        #expect(!machine.isInitial)
        #expect(machine.handle(.modifierDown(.command, at: t + 0.2)) == .triggered(.command))
    }

    @Test func longHoldThenQuickTapDoesNotTrigger() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        // 0.5초 누른 뒤 뗌: 롱프레스이므로 초기화
        #expect(machine.handle(.modifierUp(.command, at: t + 0.5)) == .none)
        #expect(machine.isInitial)
        // 0.15초 뒤 탭은 새 시퀀스의 첫 탭일 뿐
        #expect(machine.tap(.command, down: t + 0.65, up: t + 0.7) == .tap(.command, count: 1))
    }

    @Test func secondTapHeldLongStillTriggersAtPress() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierDown(.command, at: t + 0.2)) == .triggered(.command))
        // 2초 홀드 뒤 뗌: 이미 발동했고, 롱프레스라 시퀀스만 끝난다
        #expect(machine.handle(.modifierUp(.command, at: t + 2.2)) == .none)
        #expect(machine.isInitial)
    }

    // MARK: - 다른 수정키

    @Test func otherModifierRightAfterPressIsAChordAndResets() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        // 첫 눌림 0.1초 뒤 ⌥: 조합으로 보고 초기화한다. ⌥ 시퀀스도 시작하지 않는다
        #expect(machine.handle(.modifierDown(.option, at: t + 0.1)) == .none)
        #expect(machine.isInitial)
        #expect(machine.handle(.modifierUp(.option, at: t + 0.13)) == .none)
        // 0.15초 뒤 ⌘ (첫 ⌘ 눌림 기준 0.25초, 간격 안): 그래도 새 첫 탭이고 발동하지 않는다
        #expect(machine.tap(.command, down: t + 0.25, up: t + 0.3) == .tap(.command, count: 1))
        #expect(machine.tap(.command, down: t + 0.45, up: t + 0.5) == .triggered(.command))
    }

    @Test func otherModifierAfterGraceStartsItsOwnSequence() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        #expect(machine.tap(.option, down: t + 0.5, up: t + 0.55) == .tap(.option, count: 1))
        #expect(machine.tap(.option, down: t + 0.7, up: t + 0.75) == .triggered(.option))
    }

    // MARK: - 일반 키 입력 등 무효 사유 (SPEC F-01, Alfred 와 의도된 차이)

    @Test func regularKeyBetweenTapsCancels() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        #expect(machine.handle(.interruption(at: t + 0.1)) == .none)
        #expect(machine.isInitial)
        #expect(machine.tap(.command, down: t + 0.2, up: t + 0.25) == .tap(.command, count: 1))
    }

    @Test func shortcutThenTapDoesNotTrigger() {
        // ⌘→ 조합 직후 ⌘ 탭: Alfred 는 조합의 ⌘ 눌림을 첫 탭으로 세어 발동하지만 Toktok 은 무효로 본다
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        #expect(machine.handle(.interruption(at: t + 0.05)) == .none)
        #expect(machine.handle(.modifierUp(.command, at: t + 0.1)) == .none)
        #expect(machine.isInitial)
        #expect(machine.handle(.modifierDown(.command, at: t + 0.2)) == .tap(.command, count: 1))
    }

    @Test func interruptionAfterTriggerEndsSequence() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        #expect(machine.tap(.command, down: t + 0.2, up: t + 0.25) == .triggered(.command))
        #expect(machine.handle(.interruption(at: t + 0.3)) == .none)
        #expect(machine.isInitial)
        // count 3 이 아니라 새 시퀀스의 첫 탭
        #expect(machine.tap(.command, down: t + 0.4, up: t + 0.45) == .tap(.command, count: 1))
    }

    // MARK: - 트리거 이후와 requiredTaps

    @Test func tapsAfterTriggerOnlyCountAndNeverRetrigger() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        #expect(machine.tap(.command, down: t + 0.2, up: t + 0.25) == .triggered(.command))
        #expect(machine.tap(.command, down: t + 0.4, up: t + 0.45) == .tap(.command, count: 3))
        #expect(machine.tap(.command, down: t + 0.6, up: t + 0.65) == .tap(.command, count: 4))
        // 0.5초 쉬면 새 시퀀스
        #expect(machine.tap(.command, down: t + 1.1, up: t + 1.15) == .tap(.command, count: 1))
        #expect(machine.tap(.command, down: t + 1.3, up: t + 1.35) == .triggered(.command))
    }

    @Test func requiredTapsThree() {
        let t = Self.t0
        var machine = TapStateMachine(config: TapConfig(requiredTaps: 3))
        #expect(machine.tap(.control, down: t, up: t + 0.05) == .tap(.control, count: 1))
        #expect(machine.tap(.control, down: t + 0.2, up: t + 0.25) == .tap(.control, count: 2))
        #expect(machine.tap(.control, down: t + 0.4, up: t + 0.45) == .triggered(.control))
        #expect(machine.tap(.control, down: t + 0.6, up: t + 0.65) == .tap(.control, count: 4))
    }

    @Test func requiredTapsOneTriggersOnEveryFirstPress() {
        let t = Self.t0
        var machine = TapStateMachine(config: TapConfig(requiredTaps: 1))
        #expect(machine.tap(.shift, down: t, up: t + 0.05) == .triggered(.shift))
        // 간격 안의 다음 눌림은 같은 시퀀스의 두 번째 탭일 뿐 다시 발동하지 않는다
        #expect(machine.tap(.shift, down: t + 0.2, up: t + 0.25) == .tap(.shift, count: 2))
        // 간격 밖이면 새 시퀀스의 첫 눌림이므로 발동
        #expect(machine.tap(.shift, down: t + 0.8, up: t + 0.85) == .triggered(.shift))
        // 롱프레스로 끝난 뒤의 첫 눌림도 발동
        #expect(machine.handle(.modifierDown(.shift, at: t + 1.5)) == .triggered(.shift))
        #expect(machine.handle(.modifierUp(.shift, at: t + 2.5)) == .none)
        #expect(machine.handle(.modifierDown(.shift, at: t + 2.6)) == .triggered(.shift))
    }

    // MARK: - 비정상 입력

    @Test func upWithoutDownResets() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierUp(.command, at: t)) == .none)
        #expect(machine.isInitial)

        #expect(machine.tap(.command, down: t + 0.1, up: t + 0.15) == .tap(.command, count: 1))
        // 시퀀스 도중 짝 없는 up 은 시퀀스를 끊는다
        #expect(machine.handle(.modifierUp(.command, at: t + 0.2)) == .none)
        #expect(machine.isInitial)
        #expect(machine.handle(.modifierDown(.command, at: t + 0.25)) == .tap(.command, count: 1))
    }

    @Test func upOfAnotherKeyResets() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierUp(.option, at: t + 0.05)) == .none)
        #expect(machine.isInitial)
        #expect(machine.handle(.modifierUp(.command, at: t + 0.08)) == .none)
        #expect(machine.isInitial)
    }

    @Test func duplicateDownStartsFreshFirstTap() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        // 뗌을 놓쳐 down 이 두 번 왔다: 간격 안이지만 트리거가 아니라 새 첫 탭
        #expect(machine.handle(.modifierDown(.command, at: t + 0.1)) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierUp(.command, at: t + 0.15)) == .none)
        // 새 시퀀스(t + 0.1) 기준 0.2초 뒤 눌림이므로 발동 (원래 첫 눌림 기준이면 0.3초라 발동하지 않았을 것)
        #expect(machine.handle(.modifierDown(.command, at: t + 0.3)) == .triggered(.command))
    }

    @Test func timeGoingBackwardsResets() {
        let t = Self.t0
        var machine = TapStateMachine()
        // 눌림보다 이른 뗌
        #expect(machine.handle(.modifierDown(.command, at: t)) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierUp(.command, at: t - 0.1)) == .none)
        #expect(machine.isInitial)

        // 직전 뗌보다 이른 눌림
        #expect(machine.tap(.command, down: t + 1.0, up: t + 1.1) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierDown(.command, at: t + 1.05)) == .none)
        #expect(machine.isInitial)

        // 직전 눌림보다 이른 다른 수정키 눌림
        #expect(machine.handle(.modifierDown(.command, at: t + 2.0)) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierDown(.option, at: t + 1.5)) == .none)
        #expect(machine.isInitial)

        // 초기화 뒤에는 정상 판정
        #expect(machine.tap(.command, down: t + 3.0, up: t + 3.05) == .tap(.command, count: 1))
        #expect(machine.handle(.modifierDown(.command, at: t + 3.2)) == .triggered(.command))
    }

    // MARK: - 설정과 초기화

    @Test func updateConfigResetsState() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.command, down: t, up: t + 0.05) == .tap(.command, count: 1))
        let config = TapConfig(maxTapInterval: 0.4, requiredTaps: 2)
        machine.updateConfig(config)
        #expect(machine.config == config)
        #expect(machine == TapStateMachine(config: config))
        #expect(machine.tap(.command, down: t + 0.2, up: t + 0.25) == .tap(.command, count: 1))
        // 새 간격(0.4초)이 적용된다
        #expect(machine.handle(.modifierDown(.command, at: t + 0.55)) == .triggered(.command))
    }

    @Test func updateConfigClearsHeldPress() {
        var machine = TapStateMachine()
        #expect(machine.handle(.modifierDown(.command, at: Self.t0)) == .tap(.command, count: 1))
        machine.updateConfig(TapConfig())
        #expect(machine.isInitial)
        #expect(machine.handle(.modifierUp(.command, at: Self.t0 + 0.05)) == .none)
        #expect(machine.isInitial)
    }

    @Test func resetClearsSequence() {
        let t = Self.t0
        var machine = TapStateMachine()
        #expect(machine.tap(.option, down: t, up: t + 0.05) == .tap(.option, count: 1))
        machine.reset()
        #expect(machine.isInitial)
        #expect(machine.tap(.option, down: t + 0.2, up: t + 0.25) == .tap(.option, count: 1))
    }

    // MARK: - 경계 (업타임 크기의 시각)

    @Test func pressIntervalUpperBoundIsExclusive() {
        // 정확히 0.26초 간격은 발동하지 않는다 (12_345.860 - 12_345.600 = 0.2600000000002)
        var exact = TapStateMachine()
        #expect(exact.tap(.command, down: 12_345.600, up: 12_345.650) == .tap(.command, count: 1))
        #expect(exact.handle(.modifierDown(.command, at: 12_345.860)) == .tap(.command, count: 1))

        // 계산값이 0.26 보다 살짝 작아도 경계로 본다 (12_345.264 - 12_345.004 = 0.2599999999984)
        var roundedDown = TapStateMachine()
        #expect(roundedDown.tap(.command, down: 12_345.004, up: 12_345.054) == .tap(.command, count: 1))
        #expect(roundedDown.handle(.modifierDown(.command, at: 12_345.264)) == .tap(.command, count: 1))

        // 0.259초는 발동한다
        var inside = TapStateMachine()
        #expect(inside.tap(.command, down: 12_345.600, up: 12_345.650) == .tap(.command, count: 1))
        #expect(inside.handle(.modifierDown(.command, at: 12_345.859)) == .triggered(.command))
    }

    @Test func pressIntervalLowerBoundIsExclusive() {
        // 정확히 0.002초 (계산값 0.0020000000004) 는 떨림으로 보고 세지 않는다
        var exact = TapStateMachine()
        #expect(exact.tap(.command, down: 12_345.000, up: 12_345.001) == .tap(.command, count: 1))
        #expect(exact.handle(.modifierDown(.command, at: 12_345.002)) == .none)

        // 0.003초는 탭으로 센다
        var inside = TapStateMachine()
        #expect(inside.tap(.command, down: 12_345.000, up: 12_345.001) == .tap(.command, count: 1))
        #expect(inside.handle(.modifierDown(.command, at: 12_345.003)) == .triggered(.command))
    }

    @Test func releaseGraceIsInclusive() {
        // 뗌 뒤의 눌림까지 보려고 간격 상한을 유예보다 넓힌다
        let config = TapConfig(maxTapInterval: 0.5)

        // 12_345.305 - 12_345.005 = 0.3000000000011: 경계값이므로 무시되는 뗌
        var atGrace = TapStateMachine(config: config)
        #expect(atGrace.handle(.modifierDown(.command, at: 12_345.005)) == .tap(.command, count: 1))
        #expect(atGrace.handle(.modifierUp(.command, at: 12_345.305)) == .none)
        #expect(!atGrace.isInitial)
        #expect(atGrace.handle(.modifierDown(.command, at: 12_345.405)) == .triggered(.command))

        // 유예를 넘긴 뗌은 롱프레스
        var overGrace = TapStateMachine(config: config)
        #expect(overGrace.handle(.modifierDown(.command, at: 12_345.005)) == .tap(.command, count: 1))
        #expect(overGrace.handle(.modifierUp(.command, at: 12_345.306)) == .none)
        #expect(overGrace.isInitial)
        #expect(overGrace.handle(.modifierDown(.command, at: 12_345.405)) == .tap(.command, count: 1))
    }

    @Test func otherModifierGraceIsInclusive() {
        // 직전 눌림 뒤 정확히 releaseGrace 에 온 다른 수정키는 아직 조합키
        var atGrace = TapStateMachine()
        #expect(atGrace.tap(.command, down: 12_345.005, up: 12_345.055) == .tap(.command, count: 1))
        #expect(atGrace.handle(.modifierDown(.option, at: 12_345.305)) == .none)
        #expect(atGrace.isInitial)

        // 그보다 늦으면 그 키의 새 시퀀스
        var overGrace = TapStateMachine()
        #expect(overGrace.tap(.command, down: 12_345.005, up: 12_345.055) == .tap(.command, count: 1))
        #expect(overGrace.handle(.modifierDown(.option, at: 12_345.306)) == .tap(.option, count: 1))
    }

    // MARK: - 수집부(ModifierTransition)와 이어 붙인 흐름

    /// flagsChanged 로 관측한 수정키 집합 변화를 ModifierTransition 으로 바꿔 상태 머신에 그대로 흘려 넣는다.
    private func run(_ snapshots: [(Set<ModifierKey>, TimeInterval)], machine: inout TapStateMachine) -> [TapOutcome] {
        var previous: Set<ModifierKey> = []
        var outcomes: [TapOutcome] = []
        for (current, time) in snapshots {
            for event in ModifierTransition.events(from: previous, to: current, at: time) {
                outcomes.append(machine.handle(event))
            }
            previous = current
        }
        return outcomes
    }

    @Test func endToEndCommandDoubleTapTriggersAtSecondDown() {
        var machine = TapStateMachine()
        let outcomes = run(
            [
                ([.command], 12_345.612),
                ([], 12_345.694),
                ([.command], 12_345.831),
                ([], 12_345.905),
            ],
            machine: &machine
        )
        #expect(outcomes == [.tap(.command, count: 1), .none, .triggered(.command), .none])
    }

    @Test func endToEndShiftTapBetweenCommandTapsCancels() {
        // ⌘ 탭 → ⇧ 탭 → ⌘ 탭 (⌘ 눌림 간격 0.2초): 중간의 다른 수정키 때문에 발동하지 않는다
        var machine = TapStateMachine()
        let outcomes = run(
            [
                ([.command], 12_345.600),
                ([], 12_345.640),
                ([.shift], 12_345.680),
                ([], 12_345.720),
                ([.command], 12_345.800),
                ([], 12_345.840),
            ],
            machine: &machine
        )
        #expect(outcomes == [.tap(.command, count: 1), .none, .none, .none, .tap(.command, count: 1), .none])
    }

    @Test func endToEndChordThenTapDoesNotTrigger() {
        // ⌘ 누른 채 ⇧ (⌘⇧ 조합) 를 눌렀다 뗀 직후 ⌘ 탭: 조합은 탭이 아니고 시퀀스도 끊긴다
        var machine = TapStateMachine()
        let outcomes = run(
            [
                ([.command], 12_345.600),
                ([.command, .shift], 12_345.650),
                ([.command], 12_345.700),
                ([], 12_345.720),
                ([.command], 12_345.800),
                ([], 12_345.850),
            ],
            machine: &machine
        )
        #expect(outcomes == [.tap(.command, count: 1), .none, .none, .none, .tap(.command, count: 1), .none])
    }
}

@Suite("ModifierTransition")
struct ModifierTransitionTests {
    @Test func pressingSingleModifierEmitsDown() {
        #expect(ModifierTransition.events(from: [], to: [.command], at: 1.0) == [.modifierDown(.command, at: 1.0)])
    }

    @Test func releasingSingleModifierEmitsUp() {
        #expect(ModifierTransition.events(from: [.command], to: [], at: 1.0) == [.modifierUp(.command, at: 1.0)])
    }

    @Test func twoModifiersAtOnceIsInterruption() {
        #expect(ModifierTransition.events(from: [], to: [.command, .shift], at: 1.0) == [.interruption(at: 1.0)])
    }

    @Test func addingSecondModifierIsInterruption() {
        #expect(ModifierTransition.events(from: [.command], to: [.command, .shift], at: 1.0) == [.interruption(at: 1.0)])
        #expect(
            ModifierTransition.events(from: [.command, .shift], to: [.command, .shift, .option], at: 1.0)
                == [.interruption(at: 1.0)]
        )
    }

    @Test func releasingOneOfTwoModifiersEmitsUp() {
        #expect(ModifierTransition.events(from: [.command, .shift], to: [.command], at: 1.0) == [.modifierUp(.shift, at: 1.0)])
    }

    @Test func noChangeEmitsNothing() {
        #expect(ModifierTransition.events(from: [], to: [], at: 1.0).isEmpty)
        #expect(ModifierTransition.events(from: [.option], to: [.option], at: 1.0).isEmpty)
        #expect(ModifierTransition.events(from: [.command, .shift], to: [.command, .shift], at: 1.0).isEmpty)
    }

    @Test func swapEmitsUpBeforeDown() {
        #expect(
            ModifierTransition.events(from: [.command], to: [.option], at: 1.0)
                == [.modifierUp(.command, at: 1.0), .modifierDown(.option, at: 1.0)]
        )
    }

    @Test func multipleUpsAreSortedByRawValue() {
        #expect(
            ModifierTransition.events(from: [.shift, .option, .command, .control], to: [], at: 1.0)
                == [
                    .modifierUp(.command, at: 1.0),
                    .modifierUp(.control, at: 1.0),
                    .modifierUp(.option, at: 1.0),
                    .modifierUp(.shift, at: 1.0),
                ]
        )
    }
}
