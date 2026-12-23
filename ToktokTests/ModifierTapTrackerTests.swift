import AppKit
import Foundation
import Testing
@testable import Toktok

/// ⌃(설정에 따라 fn) 단독 탭 판정: 단독 탭만 액션 목록, 조합·끼어든 키·시스템이 가져간 키·오래 누름은 무효
@Suite("ModifierTapTracker")
struct ModifierTapTrackerTests {
    private let control: [NSEvent.ModifierFlags] = [.control]

    private func feed(
        _ tracker: inout ModifierTapTracker, _ flags: NSEvent.ModifierFlags, at time: TimeInterval,
        keys: [NSEvent.ModifierFlags]? = nil, hid: Bool = false
    ) -> Bool {
        tracker.flagsChanged(flags, at: time, tapKeys: keys ?? control, hidKeyDownWithin: { _ in hid })
    }

    @Test func loneControlTapWithinLimitOpensActions() {
        var tracker = ModifierTapTracker()
        #expect(!feed(&tracker, .control, at: 0))
        #expect(tracker.isTracking)
        #expect(feed(&tracker, [], at: 0.12))
        #expect(!tracker.isTracking)
        // 장치 비트가 섞인 flags 도 같다
        #expect(!feed(&tracker, [.control, NSEvent.ModifierFlags(rawValue: 0x1)], at: 1))
        #expect(feed(&tracker, NSEvent.ModifierFlags(rawValue: 0x100), at: 1.2))
    }

    @Test func holdingLongerThanLimitIsNotATap() {
        var tracker = ModifierTapTracker()
        _ = feed(&tracker, .control, at: 0)
        #expect(!feed(&tracker, [], at: ModifierTapTracker.maxDuration + 0.01))
        _ = feed(&tracker, .control, at: 2)
        #expect(feed(&tracker, [], at: 2.3))
    }

    @Test func anotherModifierJoiningInvalidatesUntilRelease() {
        var tracker = ModifierTapTracker()
        _ = feed(&tracker, .control, at: 0)
        _ = feed(&tracker, [.control, .command], at: 0.05)
        _ = feed(&tracker, .control, at: 0.1)
        #expect(!tracker.isTracking)
        #expect(!feed(&tracker, [], at: 0.15), "⌃ 를 누른 채 ⌘ 를 섞었다 떼도 탭이 아니다")
        // ⌃⇧ 로 홀드 힌트를 보다 ⇧ 를 먼저 떼는 경우도 같다
        _ = feed(&tracker, .control, at: 1)
        _ = feed(&tracker, [.control, .shift], at: 1.05)
        _ = feed(&tracker, .control, at: 1.1)
        #expect(!feed(&tracker, [], at: 1.15))
    }

    @Test func releasingAnotherModifierFirstDoesNotStartATap() {
        var tracker = ModifierTapTracker()
        _ = feed(&tracker, [.control, .command], at: 0)
        _ = feed(&tracker, .control, at: 0.05)
        #expect(!tracker.isTracking, "⌃⌘X 에서 ⌘ 를 먼저 떼어 ⌃ 만 남아도 시작하지 않는다")
        #expect(!feed(&tracker, [], at: 0.1))
        // 그 뒤 깨끗한 단독 탭은 된다
        _ = feed(&tracker, .control, at: 1)
        #expect(feed(&tracker, [], at: 1.1))
    }

    @Test func keyOrClickBetweenInvalidates() {
        var tracker = ModifierTapTracker()
        _ = feed(&tracker, .control, at: 0)
        tracker.otherInput()
        #expect(!feed(&tracker, [], at: 0.1), "⌃↩ 처럼 키가 끼면 탭이 아니다")
        tracker.otherInput()   // 누르고 있지 않을 때의 입력은 아무 영향 없다
        _ = feed(&tracker, .control, at: 1)
        #expect(feed(&tracker, [], at: 1.1))
    }

    @Test func systemConsumedKeyDuringHoldInvalidates() {
        var tracker = ModifierTapTracker()
        _ = feed(&tracker, .control, at: 0)
        #expect(!feed(&tracker, [], at: 0.1, hid: true), "⌃Space 한/영 전환처럼 시스템이 가져간 키가 있었으면 탭이 아니다")
        _ = feed(&tracker, .control, at: 1)
        #expect(feed(&tracker, [], at: 1.1, hid: false))
    }

    @Test func fnAndControlFollowSettings() {
        var tracker = ModifierTapTracker()
        _ = feed(&tracker, .function, at: 0)
        #expect(!feed(&tracker, [], at: 0.1), "fn 은 설정을 켜야 한다")
        _ = feed(&tracker, .function, at: 1, keys: [.control, .function])
        #expect(feed(&tracker, [], at: 1.1, keys: [.control, .function]))
        _ = feed(&tracker, .control, at: 2, keys: [])
        #expect(!feed(&tracker, [], at: 2.1, keys: []), "⌃ 탭을 끄면 열리지 않는다")
        _ = feed(&tracker, .shift, at: 3)
        #expect(!feed(&tracker, [], at: 3.1), "⇧ 탭은 Quick Look 의 몫")
    }
}
