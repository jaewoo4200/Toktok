import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// F-08 알림: 켜질 때 켜짐 알림, 정한 시간이 다 되면 만료 알림, 손으로 끄면 알림 없이 남은 항목만 지움, 늦게 나가는 알림은 보내기 직전 재확인으로 버림,
/// 설정이 꺼져 있으면 아무것도 보내지 않음. 공유 컨트롤러로 실제 IOKit assertion 을 1초 안팎 잡았다 놓는다
/// (설정·알림 센터는 건드리지 않는다: 전송부를 가짜로 바꿔 끼운다).
@Suite("CaffeinateController 알림", .serialized)
@MainActor
struct CaffeinateControllerTests {
    @MainActor
    private final class FakePoster: CaffeinateNoticePosting {
        struct Posted {
            let notice: CaffeinateNotice
            let identifier: String
            let shouldDeliver: @MainActor () -> Bool
        }
        var posted: [Posted] = []
        var removed: [String] = []
        var notices: [CaffeinateNotice] { posted.map(\.notice) }

        func post(_ notice: CaffeinateNotice, identifier: String, shouldDeliver: @escaping @MainActor () -> Bool) {
            posted.append(Posted(notice: notice, identifier: identifier, shouldDeliver: shouldDeliver))
        }

        func removeDelivered(identifier: String) {
            removed.append(identifier)
        }
    }

    private final class SettingBox {
        var enabled = true
    }

    /// 가짜 전송부와 설정 스위치를 끼우고 본문을 돌린 뒤, 어떤 경우에도 끄고 원래대로 되돌린다.
    private func withFake(enabled: Bool = true, _ body: (CaffeinateController, FakePoster, SettingBox) async throws -> Void) async throws {
        let controller = CaffeinateController.shared
        let fake = FakePoster()
        let setting = SettingBox()
        setting.enabled = enabled
        let originalPoster = controller.noticePoster
        let originalNow = controller.now
        controller.noticePoster = fake
        controller.notificationsEnabled = { setting.enabled }
        controller.deactivate()
        fake.posted.removeAll()
        fake.removed.removeAll()
        defer {
            controller.deactivate()
            controller.noticePoster = originalPoster
            controller.notificationsEnabled = { SettingsStore.shared.caffeinateNotifies }
            controller.now = originalNow
        }
        try await body(controller, fake, setting)
    }

    /// 메인 액터를 양보하며 조건이 될 때까지 기다린다 (최대 `limit` 초)
    private func waitUntil(_ limit: TimeInterval, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(limit)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// 지금부터 `seconds` 가 지났다는 양성 신호: 따로 만든 대조 컨트롤러를 같은 시간으로 켜고 그 만료가 돌 때까지 기다린다.
    /// 그보다 먼저 건 같은 길이의 만료 예약은 그 전에 끝났다. 대조 컨트롤러는 알림을 보내지 않는다 (가짜 전송부, 알림 꺼짐).
    private func waitForControlExpiry(after seconds: TimeInterval) async throws {
        let pacer = CaffeinateController()
        pacer.noticePoster = FakePoster()
        pacer.notificationsEnabled = { false }
        defer { pacer.deactivate() }
        try pacer.activate(for: seconds)
        try await waitUntil(10) { !pacer.isActive }
        #expect(!pacer.isActive, "대조 만료가 시간 안에 돌지 않았다")
    }

    private let identifier = CaffeinateController.noticeIdentifier

    @Test func activatingIndefinitelyNotifiesOnce() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: nil)
            #expect(controller.isActive)
            #expect(fake.posted.count == 1)
            #expect(fake.posted.first?.identifier == identifier)
            #expect(fake.posted.first?.shouldDeliver() == true)
            #expect(fake.notices.first?.event == .activated)
            #expect(fake.notices.first?.title == "잠자기 방지 켜짐")
            #expect(fake.notices.first?.body.hasPrefix("끌 때까지") == true)
            #expect(fake.removed.isEmpty)
        }
    }

    @Test func indefiniteTwiceNotifiesOnceAndKeepsTheFirstDeliverable() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: nil)
            try controller.activate(for: nil)
            #expect(controller.isActive)
            #expect(fake.posted.count == 1, "바뀐 게 없으면 알림도 없다")
            #expect(fake.posted.first?.shouldDeliver() == true, "권한 대화상자를 기다리던 첫 알림을 버리지 않는다")
        }
    }

    @Test func manualOffDropsThePendingOnNoticeAndClearsTheCenter() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: nil)
            let deliverOn = try #require(fake.posted.first?.shouldDeliver)
            controller.deactivate()
            #expect(!controller.isActive)
            #expect(fake.posted.count == 1, "손으로 끄면 알림이 없다")
            #expect(deliverOn() == false, "늦게 나가려던 켜짐 알림은 버린다")
            #expect(fake.removed == [identifier], "남은 켜짐 항목은 지운다")
        }
    }

    @Test func turningTheSettingOffBeforeDeliveryDropsIt() async throws {
        try await withFake { controller, fake, setting in
            try controller.activate(for: nil)
            let deliverOn = try #require(fake.posted.first?.shouldDeliver)
            #expect(deliverOn())
            setting.enabled = false
            #expect(deliverOn() == false, "보내기 직전에 설정을 다시 본다")
            controller.deactivate()
            #expect(fake.removed == [identifier], "설정이 꺼져 있어도 손으로 끄면 지운다")
        }
    }

    @Test func timedActivationNotifiesNowAndAgainWhenItExpires() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: 1)
            #expect(fake.posted.count == 1)
            #expect(fake.notices.first?.title == "잠자기 방지 켜짐 · 1초")
            #expect(fake.notices.first?.body.contains("까지") == true)

            try await waitUntil(4) { !controller.isActive }
            #expect(!controller.isActive)
            #expect(fake.posted.count == 2)
            #expect(fake.notices.last?.event == .expired)
            #expect(fake.notices.last?.title == "잠자기 방지 꺼짐")
            // 처음 켠 때부터 정한 만료 시각까지라 타이머가 늦게 깨도 1초다
            #expect(fake.notices.last?.body == "1초 동안 켜 둔 뒤 자동으로 꺼졌습니다")
            #expect(fake.posted.last?.shouldDeliver() == true)
            #expect(fake.removed.isEmpty, "만료는 꺼짐 알림으로 대체하므로 지우지 않는다")
        }
    }

    @Test func timedThenManualOffSendsNoLateExpiry() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: 0.2)
            controller.deactivate()
            // 0.2초 만료가 남아 있었다면 지금 거는 같은 0.2초 대조 만료보다 먼저 돈다
            try await waitForControlExpiry(after: 0.2)
            #expect(!controller.isActive)
            #expect(fake.posted.count == 1)
            #expect(fake.notices.allSatisfy { $0.event == .activated })
            #expect(fake.removed == [identifier])
        }
    }

    @Test func retimingWhileActiveReplacesTheOldExpiryAndSaysChanged() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: 0.2)
            try controller.activate(for: 5)
            #expect(fake.posted.count == 2)
            #expect(fake.notices.last?.title == "잠자기 방지 시간 변경 · 5초")
            #expect(fake.posted.first?.shouldDeliver() == false, "옛 켜짐 알림은 버린다")
            #expect(fake.posted.last?.shouldDeliver() == true)
            // 옛 0.2초 만료 예약은 지금 거는 같은 0.2초 대조 만료보다 먼저 돈다
            try await waitForControlExpiry(after: 0.2)
            #expect(controller.isActive, "옛 0.2초 만료가 새 시간을 끄면 안 된다")
            #expect(fake.posted.count == 2)
            #expect(controller.expiresAt != nil)
        }
    }

    @Test func retimingFromIndefiniteToTimedNotifiesWithTheNewTime() async throws {
        try await withFake { controller, fake, _ in
            try controller.activate(for: nil)
            try controller.activate(for: 3600)
            #expect(fake.posted.count == 2)
            #expect(fake.notices.last?.title == "잠자기 방지 시간 변경 · 1시간")
            try controller.activate(for: nil)
            #expect(fake.posted.count == 3)
            #expect(fake.notices.last?.title == "잠자기 방지 무기한으로 변경")
            #expect(controller.expiresAt == nil)
        }
    }

    @Test func expiryAfterRetimingCountsFromTheFirstActivation() async throws {
        try await withFake { controller, fake, _ in
            // 처음 켠 시각을 시계 주입으로 1.2초 앞에 둔다 (실제로 1.2초 기다리지 않는다). 만료 시각은 실제 시계로 정해진다.
            controller.now = { Date().addingTimeInterval(-1.2) }
            try controller.activate(for: 5)
            controller.now = { Date() }
            try controller.activate(for: 0.3)
            try await waitUntil(3) { !controller.isActive }
            #expect(!controller.isActive)
            #expect(fake.notices.last?.event == .expired)
            // 1.2초 뒤 0.3초로 바꿨으니 처음 켠 때부터 만료까지 1.5초 → "2초" (마지막으로 정한 0.3초가 아니다)
            #expect(fake.notices.last?.body == "2초 동안 켜 둔 뒤 자동으로 꺼졌습니다")
        }
    }

    @Test func disabledSettingSendsNothingButStillClearsOnExpiry() async throws {
        try await withFake(enabled: false) { controller, fake, _ in
            try controller.activate(for: 0.2)
            #expect(controller.isActive)
            try await waitUntil(3) { !controller.isActive }
            #expect(!controller.isActive)
            #expect(fake.posted.isEmpty, "켜짐도 만료도 보내지 않는다")
            #expect(fake.removed == [identifier], "꺼짐으로 대체하지 못하니 남은 켜짐 항목을 지운다")
        }
    }
}

@Suite("Caffeinate 알림 설정")
@MainActor
struct CaffeinateNotifySettingTests {
    @Test func defaultsOnAndPersistsInItsOwnDefaults() {
        let d = TestSupport.makeDefaults("caffeinate-notify")
        defer { d.cleanup() }
        let store = SettingsStore(defaults: d.defaults)
        #expect(store.caffeinateNotifies, "기본 켬")
        store.caffeinateNotifies = false
        #expect(d.defaults.object(forKey: "caffeinate.notifies") as? Bool == false)
        #expect(!SettingsStore(defaults: d.defaults).caffeinateNotifies, "다시 읽어도 꺼짐")
    }
}
