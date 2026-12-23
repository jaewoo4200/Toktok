import Foundation
import Testing
@testable import ToktokCore

private extension SingleTapDetector {
    /// down → up 한 번을 넣고 up 의 결과를 돌려준다. down 은 언제나 `.none` 이어야 한다 (뗌 시점 판정).
    mutating func tap(
        _ key: ModifierKey,
        down: TimeInterval,
        up: TimeInterval,
        sourceLocation: SourceLocation = #_sourceLocation
    ) -> TapOutcome {
        #expect(handle(.modifierDown(key, at: down)) == .none, sourceLocation: sourceLocation)
        return handle(.modifierUp(key, at: up))
    }

    /// ModifierTransition 으로 만든 이벤트들을 차례로 넣고 결과들을 돌려준다
    mutating func feed(from old: Set<ModifierKey>, to new: Set<ModifierKey>, at time: TimeInterval) -> [TapOutcome] {
        ModifierTransition.events(from: old, to: new, at: time).map { handle($0) }
    }
}

/// 드래그 휠(F-30)의 수정키 한 번 탭 판정. SPEC F-01 의 탭: 짧게 눌렀다 뗌, 사이에 다른 키 없음.
@Suite("SingleTapDetector")
struct SingleTapDetectorTests {
    /// 업타임처럼 큰 기준 시각
    static let t0: TimeInterval = 12_345.600

    @Test func downAloneDoesNotTrigger() {
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.command, at: Self.t0)) == .none)
        #expect(detector.pendingPress == .init(key: .command, at: Self.t0))
    }

    @Test(arguments: ModifierKey.allCases)
    func quickReleaseTriggers(key: ModifierKey) {
        var detector = SingleTapDetector()
        #expect(detector.tap(key, down: Self.t0, up: Self.t0 + 0.1) == .triggered(key))
        #expect(detector.pendingPress == nil)
    }

    @Test func longPressDoesNotTrigger() {
        var detector = SingleTapDetector()
        #expect(detector.tap(.command, down: Self.t0, up: Self.t0 + 0.5) == .none)
        #expect(detector.pendingPress == nil)
    }

    @Test func releaseGraceBoundaryIsInclusive() {
        // 기본 releaseGrace 0.3 초: 경계(큰 시각끼리 뺀 오차 포함)까지는 탭, 그 너머는 롱프레스
        var detector = SingleTapDetector()
        #expect(detector.tap(.shift, down: Self.t0, up: Self.t0 + 0.3) == .triggered(.shift))
        #expect(detector.tap(.shift, down: Self.t0 + 1, up: Self.t0 + 1.301) == .none)
        var custom = SingleTapDetector(config: TapConfig(releaseGrace: 0.15))
        #expect(custom.tap(.shift, down: Self.t0, up: Self.t0 + 0.2) == .none)
        #expect(custom.config.releaseGrace == 0.15)
    }

    @Test func interruptionBetweenCancels() {
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.command, at: Self.t0)) == .none)
        #expect(detector.handle(.interruption(at: Self.t0 + 0.05)) == .none)
        #expect(detector.handle(.modifierUp(.command, at: Self.t0 + 0.1)) == .none)
    }

    @Test func comboModifierCancels() {
        // ⌘ 를 누르고 ⌥ 를 더한 뒤 차례로 뗀다 (⌘⌥ 조합). 어느 단계도 발동하지 않는다.
        var detector = SingleTapDetector()
        let t = Self.t0
        var outcomes: [TapOutcome] = []
        outcomes += detector.feed(from: [], to: [.command], at: t)
        outcomes += detector.feed(from: [.command], to: [.command, .option], at: t + 0.05)
        outcomes += detector.feed(from: [.command, .option], to: [.command], at: t + 0.08)
        outcomes += detector.feed(from: [.command], to: [], at: t + 0.1)
        #expect(!outcomes.isEmpty)
        #expect(outcomes.allSatisfy { $0 == .none })
    }

    @Test func otherKeyDownWhilePendingIsCombo() {
        // 두 이벤트가 따로 온 조합(⌘ 쥔 채 ⇧ 눌림): 초기화하고 ⇧ 를 새 후보로 삼지 않는다
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.command, at: Self.t0)) == .none)
        #expect(detector.handle(.modifierDown(.shift, at: Self.t0 + 0.05)) == .none)
        #expect(detector.pendingPress == nil)
        #expect(detector.handle(.modifierUp(.shift, at: Self.t0 + 0.1)) == .none)
        #expect(detector.handle(.modifierUp(.command, at: Self.t0 + 0.12)) == .none)
    }

    @Test func otherKeyUpDoesNotTrigger() {
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.command, at: Self.t0)) == .none)
        #expect(detector.handle(.modifierUp(.shift, at: Self.t0 + 0.1)) == .none)
        #expect(detector.pendingPress == nil)
        // 짝을 잃은 ⌘ 뗌도 발동하지 않는다
        #expect(detector.handle(.modifierUp(.command, at: Self.t0 + 0.15)) == .none)
    }

    @Test func releaseWithoutPressDoesNotTrigger() {
        // 감시를 켜기 전부터 쥐고 있던 키의 뗌
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierUp(.option, at: Self.t0)) == .none)
    }

    @Test func repeatedQuickTapsEachTrigger() {
        // 휠을 연 키를 곧바로 다시 톡 치면 닫혀야 한다 (TapStateMachine 은 두 번째를 count 2 로 삼켰다)
        var detector = SingleTapDetector()
        let t = Self.t0
        #expect(detector.tap(.shift, down: t, up: t + 0.05) == .triggered(.shift))
        #expect(detector.tap(.shift, down: t + 0.15, up: t + 0.2) == .triggered(.shift))
        #expect(detector.tap(.shift, down: t + 0.25, up: t + 0.3) == .triggered(.shift))
    }

    @Test func differentKeyRightAfterReleaseIsNewTap() {
        // ⇧ 탭 직후(0.3 초 안) ⌘ 탭: 앞 키를 뗀 뒤의 눌림이므로 조합이 아니라 새 탭 (휠 분류 바꾸기)
        var detector = SingleTapDetector()
        let t = Self.t0
        #expect(detector.tap(.shift, down: t, up: t + 0.05) == .triggered(.shift))
        #expect(detector.tap(.command, down: t + 0.1, up: t + 0.15) == .triggered(.command))
    }

    @Test func duplicateDownRestartsFromLatestPress() {
        // 뗌을 놓친 중복 눌림: 마지막 눌림부터 잰다
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.control, at: Self.t0)) == .none)
        #expect(detector.handle(.modifierDown(.control, at: Self.t0 + 1)) == .none)
        #expect(detector.handle(.modifierUp(.control, at: Self.t0 + 1.1)) == .triggered(.control))
    }

    @Test func timeGoingBackwardsResets() {
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.command, at: Self.t0)) == .none)
        #expect(detector.handle(.modifierUp(.command, at: Self.t0 - 0.1)) == .none)
        #expect(detector.pendingPress == nil)
    }

    @Test func nonFiniteTimeResets() {
        var detector = SingleTapDetector()
        #expect(detector.handle(.modifierDown(.command, at: Self.t0)) == .none)
        #expect(detector.handle(.modifierUp(.command, at: .nan)) == .none)
        #expect(detector.pendingPress == nil)
        #expect(detector.handle(.modifierDown(.command, at: .infinity)) == .none)
        #expect(detector.pendingPress == nil)
    }

    @Test func updateConfigResets() {
        var detector = SingleTapDetector()
        _ = detector.handle(.modifierDown(.command, at: Self.t0))
        detector.updateConfig(TapConfig(releaseGrace: 0.5))
        #expect(detector.pendingPress == nil)
        #expect(detector.tap(.command, down: Self.t0 + 1, up: Self.t0 + 1.45) == .triggered(.command))
    }
}
