import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 검색창에서 실행한 보통 액션(열기 등)의 마무리 (tests-6): 성공하면 실행 시점의 학습 질의로 기록하고 통계를 남기며,
/// 실패·취소하면 기록하지 않고, 실행 중 두 번째 ↩ 는 무시한다. 패널은 띄우지 않는다 (show 는 키 입력을 가져간다).
/// 패널이 닫힌 채 실패하면 오류 문구를 남기지 않고 상태만 되돌린다 (보이는 오류 띠는 Debug 인스턴스에서 `toktokctl query` → `key return` → `snapshot` 으로 확인한다).
@Suite("검색창 보통 액션 마무리", .serialized)
@MainActor
struct LauncherActionFinishTests {
    private struct Fixture {
        let directory: URL
        let usage: UsageStore
        let statistics: UsageStatistics
        let coordinator: SearchCoordinator
        let controller: LauncherController
        let notices: FailureNotices

        func cleanup() { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeFixture() throws -> Fixture {
        let directory = try TestSupport.makeTemporaryDirectory()
        let settings = TestSupport.makeSettings()
        let usage = TestSupport.makeUsageStore(in: directory)
        let statistics = UsageStatistics(fileURL: directory.appending(path: "stats.json"))
        let coordinator = SearchCoordinator(providers: [], usageStore: usage, settings: settings)
        let notices = FailureNotices()
        let controller = LauncherController(
            coordinator: coordinator, actions: ActionRegistry(), usageStore: usage, settings: settings, statistics: statistics,
            setPreviewFilesActive: { _ in }, consumeKeepOpenRequest: { false },
            notifyFailure: { title, message in notices.posted.append("\(title): \(message)") }
        )
        return Fixture(directory: directory, usage: usage, statistics: statistics, coordinator: coordinator, controller: controller, notices: notices)
    }

    private let item = SearchItem(id: "app:/Applications/Safari.app", title: "Safari", kind: .application, path: "/Applications/Safari.app", kindPriority: 10)

    @Test func successRecordsTheLearningQueryAndStatistics() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        fixture.coordinator.search("saf")
        let action = ScriptedItemAction(outcome: .succeed)
        fixture.controller.perform(action, on: item)
        await TestSupport.waitUntil("학습 기록") { fixture.usage.stats(for: item.id) != nil }
        #expect(action.performed == 1)
        #expect(fixture.usage.stats(for: item.id)?.queryHits.keys.contains("saf") == true, "실행 시점의 질의로 기록한다")
        #expect(fixture.statistics.ledger.totalCount == 1)
    }

    @Test func failureRecordsNothingAndClosedPanelShowsNoBanner() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let action = ScriptedItemAction(outcome: .fail("열지 못했습니다"))
        fixture.controller.perform(action, on: item)
        // 마무리는 액션이 돌아온 바로 그 메인 액터 차례에 불리므로, 끝난 것이 보이면 마무리도 끝났다
        await TestSupport.waitUntil("액션 끝") { action.finished == 1 }
        #expect(fixture.usage.stats(for: item.id) == nil, "실패는 학습에 남기지 않는다")
        #expect(fixture.statistics.ledger.totalCount == 0)
        // 패널이 닫힌 뒤 끝난 실패는 조용히 버리지 않고 알린다 (리뷰 G 7·9·12)
        #expect(fixture.notices.posted == ["정해 둔 액션: 열지 못했습니다"])
        // 실패 뒤에도 다음 ↩ 를 받는다 (실행 중 표시가 풀렸다)
        let next = ScriptedItemAction(outcome: .succeed)
        fixture.controller.perform(next, on: item)
        await TestSupport.waitUntil("다음 실행의 기록") { fixture.usage.stats(for: item.id) != nil }
        #expect(next.performed == 1)
        #expect(fixture.usage.stats(for: item.id)?.count == 1)
    }

    @Test func cancellationIsNotAnErrorAndRecordsNothing() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let action = ScriptedItemAction(outcome: .cancel)
        fixture.controller.perform(action, on: item)
        await TestSupport.waitUntil("액션 끝") { action.finished == 1 }
        #expect(fixture.usage.stats(for: item.id) == nil)
        #expect(fixture.statistics.ledger.totalCount == 0)
        #expect(fixture.notices.posted.isEmpty, "취소는 알리지 않는다")
        let next = ScriptedItemAction(outcome: .succeed)
        fixture.controller.perform(next, on: item)
        await TestSupport.waitUntil("다음 실행의 기록") { fixture.usage.stats(for: item.id) != nil }
        #expect(next.performed == 1)
    }

    /// 실행 중 두 번째 ↩ (같은 세션) 는 무시하고, 끝난 뒤에는 다시 받는다
    @Test func secondReturnWhileRunningIsIgnored() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let gate = ScriptedItemAction(outcome: .waitForRelease)
        fixture.controller.perform(gate, on: item)
        await TestSupport.waitUntil("첫 실행 시작") { gate.performed == 1 }
        let second = ScriptedItemAction(outcome: .succeed)
        fixture.controller.perform(second, on: item)
        fixture.controller.perform(gate, on: item)
        // 막힌 실행은 Task 를 만들지 않으므로 바로 볼 수 있다
        #expect(second.performed == 0, "실행 중에는 다른 액션도 받지 않는다")
        #expect(gate.performed == 1)

        gate.release()
        await TestSupport.waitUntil("첫 실행 기록") { fixture.usage.stats(for: item.id)?.count == 1 }
        fixture.controller.perform(second, on: item)
        await TestSupport.waitUntil("끝난 뒤 다시 받은 실행의 기록") { fixture.usage.stats(for: item.id)?.count == 2 }
        #expect(second.performed == 1)
    }

    /// 학습을 남기지 않는 액션(`recordsUsage == false`, 기록 지우기)은 학습 없이 통계만 남긴다
    @Test func actionThatOptsOutOfLearningStillCountsInStatistics() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let action = ScriptedItemAction(outcome: .succeed, recordsUsage: false)
        fixture.controller.perform(action, on: item)
        await TestSupport.waitUntil("통계") { fixture.statistics.ledger.totalCount == 1 }
        #expect(fixture.usage.stats(for: item.id) == nil)
    }
}

extension LauncherActionFinishTests {
    /// 오류를 보일지의 판정 (리뷰 G 18): 취소는 작업 취소든 확인 창 취소든 오류가 아니고, HUD 가 이미 보인 실패는 다시 보이지 않는다
    @Test func onlyRealFailuresAreShown() {
        #expect(!LauncherController.shouldShowError(nil, shownElsewhere: false))
        #expect(!LauncherController.shouldShowError(CancellationError(), shownElsewhere: false))
        #expect(!LauncherController.shouldShowError(ConfirmationPrompt.Cancelled(), shownElsewhere: false))
        #expect(LauncherController.shouldShowError(ActionError.failed("x"), shownElsewhere: false))
        #expect(!LauncherController.shouldShowError(ActionError.failed("x"), shownElsewhere: true))
    }

    /// 다른 앱을 기다리는 액션만 시작할 때 런처를 닫는다 (리뷰 G 7·25): 휴지통 비우기·다크 모드 전환·터미널 명령
    @Test func longRunningAutomationClosesTheLauncherFirst() {
        let system = SystemCommandAction(
            commandSettings: SystemCommandSettings(defaults: TestSupport.makeDefaults("finish.system").defaults),
            system: FakeSystemControl(), confirmer: { _ in }
        )
        func item(_ command: SystemCommand) -> SearchItem {
            SearchItem(id: "system:\(command.rawValue)", title: command.title, kind: .command, payload: [SystemCommandPayload.command: command.rawValue])
        }
        #expect(system.closesLauncherBeforeRunning(item(.emptyTrash)))
        #expect(system.closesLauncherBeforeRunning(item(.toggleDarkMode)))
        #expect(!system.closesLauncherBeforeRunning(item(.showTrash)))
        #expect(!system.closesLauncherBeforeRunning(item(.toggleMute)))
        #expect(RunInTerminalAction().closesLauncherBeforeRunning(SearchItem(id: "t", title: "ls", kind: .command, payload: [TerminalPayload.command: "ls"])))
        #expect(!ScriptedItemAction(outcome: .succeed).closesLauncherBeforeRunning(item(.emptyTrash)), "기본은 닫지 않는다")
    }

    /// 패널이 열린 채 실행하면: 다른 앱을 기다리는 액션은 끝나기 전에 런처를 닫고, 보통 액션은 끝날 때까지 열어 둔다 (리뷰 G V2)
    @Test func longRunningActionClosesTheVisibleLauncherBeforeItFinishes() async throws {
        let fixture = try makeFixture()
        defer {
            fixture.controller.hide()
            fixture.cleanup()
        }
        fixture.controller.show(source: .hook, query: "trash")
        #expect(fixture.controller.isVisible)
        let slow = ScriptedItemAction(outcome: .waitForRelease, closesLauncher: true)
        fixture.controller.perform(slow, on: item)
        await TestSupport.waitUntil("실행 시작") { slow.performed == 1 }
        #expect(!fixture.controller.isVisible, "끝나기 전에 닫혔다")
        #expect(slow.finished == 0)
        slow.release()
        await TestSupport.waitUntil("기록") { fixture.usage.stats(for: item.id) != nil }

        // 보통 액션은 실행 중에 닫지 않는다 (끝나면 평소처럼 닫는다)
        fixture.controller.show(source: .hook, query: "saf")
        let plain = ScriptedItemAction(outcome: .waitForRelease)
        fixture.controller.perform(plain, on: item)
        await TestSupport.waitUntil("실행 시작") { plain.performed == 1 }
        #expect(fixture.controller.isVisible, "실행 중에는 열어 둔다")
        plain.release()
        await TestSupport.waitUntil("끝나면 닫는다") { !fixture.controller.isVisible }
    }

    /// 런처를 다시 열어 세션이 바뀐 뒤 끝난 실패도 알린다
    @Test func failureAfterTheSessionChangedIsNotified() async throws {
        let fixture = try makeFixture()
        defer { fixture.cleanup() }
        let gate = ScriptedItemAction(outcome: .failAfterRelease("권한이 필요합니다"))
        fixture.controller.perform(gate, on: item)
        await TestSupport.waitUntil("실행 시작") { gate.performed == 1 }
        fixture.controller.beginNewSessionForTesting()
        gate.release()
        await TestSupport.waitUntil("알림") { !fixture.notices.posted.isEmpty }
        #expect(fixture.notices.posted == ["정해 둔 액션: 권한이 필요합니다"])
    }
}

/// 알린 실패 (제목: 문구)
@MainActor
private final class FailureNotices {
    var posted: [String] = []
}

/// 정해 둔 결과로 끝나는 보통 액션
@MainActor
private final class ScriptedItemAction: ItemAction {
    enum Outcome {
        case succeed
        case fail(String)
        case cancel
        /// `release()` 를 부를 때까지 끝나지 않는다
        case waitForRelease
        /// `release()` 를 부르면 그 문구로 실패한다
        case failAfterRelease(String)
    }

    let id = "test.scripted"
    let title = "정해 둔 액션"
    let symbol = "pencil"
    let shortcutHint: String? = nil
    let recordsUsage: Bool
    /// 검색창에서 실행할 때 시작하자마자 런처를 닫는지 (`closesLauncherBeforeRunning`)
    let closesLauncher: Bool
    private let outcome: Outcome
    private(set) var performed = 0
    private(set) var finished = 0
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    init(outcome: Outcome, recordsUsage: Bool = true, closesLauncher: Bool = false) {
        self.outcome = outcome
        self.recordsUsage = recordsUsage
        self.closesLauncher = closesLauncher
    }

    func closesLauncherBeforeRunning(_ item: SearchItem) -> Bool { closesLauncher }

    func canHandle(_ item: SearchItem) -> Bool { true }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }

    func perform(_ item: SearchItem) async throws {
        performed += 1
        defer { finished += 1 }
        switch outcome {
        case .succeed:
            return
        case .fail(let message):
            throw ActionError.failed(message)
        case .cancel:
            throw CancellationError()
        case .waitForRelease:
            if released { return }
            await withCheckedContinuation { continuation = $0 }
        case .failAfterRelease(let message):
            if !released { await withCheckedContinuation { continuation = $0 } }
            throw ActionError.failed(message)
        }
    }
}
