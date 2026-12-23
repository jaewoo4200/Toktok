import Foundation
import Testing
@testable import ToktokCore

struct CaffeinateNoticeTests {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-11-03 10:00:00 UTC (20760일 × 86400 + 36000)
    private let now = Date(timeIntervalSince1970: 1_793_700_000)

    @Test func indefiniteSaysUntilTurnedOff() {
        let notice = CaffeinateNotice.activated(duration: nil, expiresAt: nil, keepsDisplayOn: true, timeZone: utc, now: now)
        #expect(notice.event == .activated)
        #expect(notice.title == "잠자기 방지 켜짐")
        #expect(notice.body == "끌 때까지 Mac 이 잠들지 않습니다 · 디스플레이도 켜 둠")
    }

    @Test func zeroDurationCountsAsIndefinite() {
        let notice = CaffeinateNotice.activated(duration: 0, expiresAt: now, keepsDisplayOn: false, timeZone: utc, now: now)
        #expect(notice.title == "잠자기 방지 켜짐")
        #expect(notice.body.hasSuffix("시스템 잠자기만 막음"))
    }

    @Test func timedShowsLengthAndClockTime() {
        let expiry = now.addingTimeInterval(5400)
        let notice = CaffeinateNotice.activated(duration: 5400, expiresAt: expiry, keepsDisplayOn: true, timeZone: utc, now: now)
        #expect(notice.title == "잠자기 방지 켜짐 · 1시간 30분")
        #expect(notice.body == "11:30 까지 Mac 이 잠들지 않습니다 · 디스플레이도 켜 둠")
    }

    @Test func timedWithoutExpiryFallsBackToLength() {
        let notice = CaffeinateNotice.activated(duration: 1800, expiresAt: nil, keepsDisplayOn: false, timeZone: utc, now: now)
        #expect(notice.body == "30분 동안 Mac 이 잠들지 않습니다 · 시스템 잠자기만 막음")
    }

    @Test func expiryPastMidnightSaysTomorrow() {
        let expiry = now.addingTimeInterval(16 * 3600) // 다음 날 02:00 UTC
        let notice = CaffeinateNotice.activated(duration: 16 * 3600, expiresAt: expiry, keepsDisplayOn: true, timeZone: utc, now: now)
        #expect(notice.body.hasPrefix("내일 02:00 까지"))
    }

    @Test func expiryTwoDaysOutShowsDate() {
        let expiry = now.addingTimeInterval(40 * 3600) // 11/5 02:00 UTC
        let notice = CaffeinateNotice.activated(duration: 40 * 3600, expiresAt: expiry, keepsDisplayOn: true, timeZone: utc, now: now)
        #expect(notice.body.hasPrefix("11/5 02:00 까지"))
    }

    @Test func clockTimeFollowsTheGivenTimeZone() {
        let seoul = TimeZone(identifier: "Asia/Seoul")!
        let expiry = now.addingTimeInterval(3600) // 11:00 UTC = 20:00 KST
        let notice = CaffeinateNotice.activated(duration: 3600, expiresAt: expiry, keepsDisplayOn: true, timeZone: seoul, now: now)
        #expect(notice.body.hasPrefix("20:00 까지"))
    }

    @Test func retimingWhileActiveSaysChangedInsteadOfOn() {
        let expiry = now.addingTimeInterval(1800)
        let timed = CaffeinateNotice.activated(duration: 1800, expiresAt: expiry, keepsDisplayOn: true, wasActive: true, timeZone: utc, now: now)
        #expect(timed.title == "잠자기 방지 시간 변경 · 30분")
        #expect(timed.body == "10:30 까지 Mac 이 잠들지 않습니다 · 디스플레이도 켜 둠")
        let indefinite = CaffeinateNotice.activated(duration: nil, expiresAt: nil, keepsDisplayOn: true, wasActive: true, timeZone: utc, now: now)
        #expect(indefinite.title == "잠자기 방지 무기한으로 변경")
        #expect(indefinite.event == .activated)
    }

    @Test func expiredSaysHowLongItRan() {
        let notice = CaffeinateNotice.expired(duration: 3600)
        #expect(notice.event == .expired)
        #expect(notice.title == "잠자기 방지 꺼짐")
        #expect(notice.body == "1시간 동안 켜 둔 뒤 자동으로 꺼졌습니다")
    }
}
