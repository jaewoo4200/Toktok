import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// F-08 조건부 모드: 가짜 프로세스 상태·시계로 "켜짐(조건) → 프로세스 종료 → 스스로 꺼짐·알림" 을 본다.
/// 테스트마다 따로 만든 컨트롤러로 실제 IOKit assertion 을 잠깐 잡았다 놓는다 (공유 인스턴스를 쓰는 CaffeinateControllerTests 와 동시에 돌아도
/// 서로의 상태를 바꾸지 않게). 알림은 가짜 전송부로.
@Suite("CaffeinateController 조건부 모드", .serialized)
@MainActor
struct CaffeinateConditionControllerTests {
    @MainActor
    private final class FakePoster: CaffeinateNoticePosting {
        var notices: [CaffeinateNotice] = []
        func post(_ notice: CaffeinateNotice, identifier: String, shouldDeliver: @escaping @MainActor () -> Bool) {
            if shouldDeliver() { notices.append(notice) }
        }
        func removeDelivered(identifier: String) {}
    }

    @MainActor
    private final class FakeWatcher: CaffeinateProcessWatching {
        var apps: [CaffeinateAppMatcher.Candidate] = [.init(pid: 501, name: "Xcode"), .init(pid: 502, name: "Simulator")]
        var alive: Set<Int32> = [501, 502, 900]
        /// `isRunning` 이 불린 횟수 (조건 폴링이 돈 횟수)
        private(set) var runningChecks = 0

        func resolve(_ target: CaffeinateProcessTarget) -> CaffeinateCondition? {
            switch target {
            case .app(let name):
                return CaffeinateAppMatcher.matches(name, in: runningApps()).first.map { CaffeinateCondition(pid: $0.pid, name: $0.name) }
            case .pid(let pid):
                guard alive.contains(pid) else { return nil }
                return CaffeinateCondition(pid: pid, name: apps.first { $0.pid == pid }?.name ?? "pid \(pid)")
            }
        }

        func isRunning(pid: Int32) -> Bool {
            runningChecks += 1
            return alive.contains(pid)
        }
        func runningApps() -> [CaffeinateAppMatcher.Candidate] { apps.filter { alive.contains($0.pid) } }
    }

    private final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
    }

    private func withFakes(_ body: (CaffeinateController, FakeWatcher, FakePoster, Clock) async throws -> Void) async throws {
        let controller = CaffeinateController()
        let watcher = FakeWatcher()
        let poster = FakePoster()
        let clock = Clock()
        controller.noticePoster = poster
        controller.notificationsEnabled = { true }
        controller.processWatcher = watcher
        controller.conditionPollInterval = .milliseconds(30)
        controller.now = { clock.now }
        defer { controller.deactivate() }
        try await body(controller, watcher, poster, clock)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { Issue.record("시간 안에 조건이 되지 않았습니다"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// 지금부터 조건 폴링 간격이 `rounds` 번 지났다는 양성 신호: 같은 간격으로 도는 대조 컨트롤러가 프로세스를 `rounds` 번 볼 때까지 기다린다.
    /// 그 사이 다른 폴링이 살아 있었다면 적어도 한 번은 돌았다. 대조 컨트롤러는 알림을 보내지 않는다.
    private func waitForControlPolls(_ rounds: Int, interval: Duration) async throws {
        let pacer = CaffeinateController()
        let watcher = FakeWatcher()
        pacer.noticePoster = FakePoster()
        pacer.notificationsEnabled = { false }
        pacer.processWatcher = watcher
        pacer.conditionPollInterval = interval
        defer { pacer.deactivate() }
        try pacer.apply(.untilProcess(.pid(900)))
        try await waitUntil { watcher.runningChecks >= rounds }
    }

    @Test func turnsOffWhenTheAppQuits() async throws {
        try await withFakes { controller, watcher, poster, clock in
            try controller.apply(.untilProcess(.app("xc")))
            #expect(controller.isActive)
            #expect(controller.condition == CaffeinateCondition(pid: 501, name: "Xcode"))
            #expect(controller.expiresAt == nil)
            #expect(controller.statusText == "켜짐 · Xcode 종료까지")
            #expect(poster.notices.last?.title == "잠자기 방지 켜짐 · Xcode 종료까지")

            clock.now = clock.now.addingTimeInterval(3600)
            // 시계를 옮긴 뒤 프로세스를 두 번 더 본 다음에도 켜져 있다 (고정 시간이 아니라 폴링 횟수를 기다린다)
            let checks = watcher.runningChecks
            try await waitUntil { watcher.runningChecks >= checks + 2 }
            #expect(controller.isActive) // 아직 살아 있다
            watcher.alive.remove(501)
            try await waitUntil { !controller.isActive }
            #expect(controller.condition == nil)
            #expect(poster.notices.last == .conditionMet(name: "Xcode", duration: 3600))
        }
    }

    @Test func pidTargetAndMissingTargets() async throws {
        try await withFakes { controller, _, _, _ in
            try controller.apply(.untilProcess(.pid(900)))
            #expect(controller.condition?.name == "pid 900")
            controller.deactivate()
            #expect(throws: ActionError.self) { try controller.apply(.untilProcess(.pid(4242))) }
            #expect(throws: ActionError.self) { try controller.apply(.untilProcess(.app("Photoshop"))) }
            #expect(!controller.isActive)
        }
    }

    @Test func laterCommandsReplaceTheCondition() async throws {
        try await withFakes { controller, watcher, poster, _ in
            try controller.apply(.timed(3600))
            try controller.apply(.untilProcess(.app("Simulator")))
            #expect(controller.expiresAt == nil) // 조건이 시간을 대신한다
            #expect(poster.notices.last?.title == "잠자기 방지 조건 변경 · Simulator 종료까지")
            try controller.apply(.indefinite)
            #expect(controller.condition == nil)
            #expect(controller.isActive)
            #expect(poster.notices.last?.title == "잠자기 방지 무기한으로 변경")
            // 조건을 버렸으니 앱이 끝나도 켜진 채. 버린 폴링이 남아 있었다면 같은 간격의 대조 폴링이 세 번 도는 사이 돌았다.
            watcher.alive.remove(502)
            let checks = watcher.runningChecks
            try await waitForControlPolls(3, interval: controller.conditionPollInterval)
            #expect(controller.isActive)
            #expect(watcher.runningChecks == checks, "버린 조건의 프로세스는 더 이상 보지 않는다")
        }
    }

    @Test func providerListsRunningAppsForUntil() async throws {
        try await withFakes { controller, _, _, _ in
            let provider = CaffeinateProvider(controller: controller)
            let all = await provider.search(QueryParser.parse("caf until", keywords: provider.keywords), limit: 20)
            #expect(all.map(\.id) == ["caffeinate:until:501", "caffeinate:until:502"])
            #expect(all[0].payload[CaffeinatePayload.command] == "until:pid:501")
            let sim = await provider.search(QueryParser.parse("caf until sim", keywords: provider.keywords), limit: 20)
            #expect(sim.map(\.title) == ["잠자기 방지: Simulator 종료까지"])
            let missing = await provider.search(QueryParser.parse("caf until zzz", keywords: provider.keywords), limit: 20)
            #expect(missing.map(\.id) == ["caffeinate:help"])
            let pid = await provider.search(QueryParser.parse("caf until pid 900", keywords: provider.keywords), limit: 20)
            #expect(pid.map(\.id) == ["caffeinate:until:900"])
        }
    }

    @Test func payloadRoundTrip() {
        #expect(CaffeinatePayload.parse(CaffeinatePayload.until(.pid(12))) == .untilProcess(.pid(12)))
        #expect(CaffeinatePayload.parse(CaffeinatePayload.until(.app("Final Cut Pro"))) == .untilProcess(.app("Final Cut Pro")))
        #expect(CaffeinatePayload.parse("until:pid:0") == nil)
        #expect(CaffeinatePayload.parse("until:app:") == nil)
    }
}
