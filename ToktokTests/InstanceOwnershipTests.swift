import Foundation
import Observation
import Synchronization
import Testing
@testable import Toktok

/// 실행 목록을 주입해 소유 상태 전이를 고정한다 (실제 KVO 가 LSUIElement 앱 종료에 반응하는지는 수동 실험으로 확인했다).
@MainActor
@Suite("InstanceOwnership")
struct InstanceOwnershipTests {
    private final class FakeRunning {
        var list: [InstanceGuard.Instance] = []
    }

    private let bundle = "com.jaewoolee.toktok"

    private func instance(_ pid: pid_t, launchedAt seconds: TimeInterval) -> InstanceGuard.Instance {
        InstanceGuard.Instance(pid: pid, bundleID: bundle, launchDate: Date(timeIntervalSinceReferenceDate: seconds))
    }

    /// 실제 목록처럼 나 자신을 늘 넣는다 (`others` 만 바꾼다)
    private func makeOwnership(_ running: FakeRunning, me: InstanceGuard.Instance) -> InstanceOwnership {
        InstanceOwnership(current: { me }, running: { [me] + running.list }, retryDelay: nil)
    }

    /// 먼저 뜬 인스턴스가 있음 → 안 켬 → 목록에서 사라짐 → 켬 (한 번만)
    @Test func takesOverWhenEarlierInstanceDisappears() {
        let running = FakeRunning()
        let me = instance(4242, launchedAt: 100)
        let other = instance(100, launchedAt: 50)
        running.list = [other]
        let ownership = makeOwnership(running, me: me)
        var acquired = 0

        ownership.start(observeRunningApplications: false) { acquired += 1 }
        #expect(!ownership.ownsGlobalInput)
        #expect(ownership.blockingPID == other.pid)
        #expect(acquired == 0)

        ownership.reevaluate()
        #expect(!ownership.ownsGlobalInput)
        #expect(acquired == 0)

        running.list = []
        ownership.reevaluate()
        #expect(ownership.ownsGlobalInput)
        #expect(ownership.blockingPID == nil)
        #expect(acquired == 1)

        ownership.reevaluate()
        #expect(acquired == 1)
    }

    @Test func ownsImmediatelyWhenAlone() {
        let running = FakeRunning()
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        var acquired = 0
        ownership.start { acquired += 1 }
        #expect(ownership.ownsGlobalInput)
        #expect(acquired == 1)
        // 맡았으면 실행 목록을 지켜보지 않는다
        #expect(!ownership.isObservingRunningApplications)
    }

    /// 맡은 뒤 나중에 뜬 인스턴스가 나타나도 놓지 않는다
    @Test func laterInstanceDoesNotTakeOwnershipAway() {
        let running = FakeRunning()
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        var acquired = 0
        ownership.start(observeRunningApplications: false) { acquired += 1 }
        running.list = [instance(200, launchedAt: 150)]
        ownership.reevaluate()
        #expect(ownership.ownsGlobalInput)
        #expect(ownership.blockingPID == nil)
        #expect(acquired == 1)
    }

    /// 먼저 뜬 인스턴스가 둘이면 가장 먼저 뜬 쪽을 막는 쪽으로 보이고, 그쪽이 끝나면 다음 쪽으로 바뀐다
    @Test func blockingPIDFollowsEarliestRemaining() {
        let running = FakeRunning()
        let a = instance(300, launchedAt: 10), b = instance(200, launchedAt: 20)
        running.list = [b, a]
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        var acquired = 0
        ownership.start(observeRunningApplications: false) { acquired += 1 }
        #expect(ownership.blockingPID == a.pid)

        running.list = [b]
        ownership.reevaluate()
        #expect(ownership.blockingPID == b.pid)
        #expect(!ownership.ownsGlobalInput)
        #expect(acquired == 0)

        running.list = [instance(500, launchedAt: 150)]
        ownership.reevaluate()
        #expect(ownership.ownsGlobalInput)
        #expect(acquired == 1)
    }

    /// 설정 창·상태 메뉴의 안내 한 줄: 판정 전·맡았을 때는 없고, 막혀 있으면 지금 맡고 있을 인스턴스의 pid 를 보이며 따라 바뀐다
    @Test func statusTextFollowsOwnership() {
        let running = FakeRunning()
        let a = instance(300, launchedAt: 10), b = instance(200, launchedAt: 20)
        running.list = [a, b]
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        #expect(ownership.statusText == nil)

        ownership.start(observeRunningApplications: false) {}
        #expect(ownership.statusText == "다른 톡톡 인스턴스(pid 300)가 전역 입력·클립보드 기록을 맡고 있음 — 그쪽이 끝나면 이어받음")

        running.list = [b]
        ownership.reevaluate()
        #expect(ownership.statusText?.contains("(pid 200)") == true)

        running.list = []
        ownership.reevaluate()
        #expect(ownership.statusText == nil)
    }

    /// 상태가 @Observable 로 바뀌어 설정 창(SwiftUI)이 따라 그린다
    @Test func statusChangeIsObservable() {
        let running = FakeRunning()
        running.list = [instance(100, launchedAt: 50)]
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        ownership.start(observeRunningApplications: false) {}
        let changed = Mutex(false)
        withObservationTracking {
            _ = ownership.statusText
        } onChange: {
            changed.withLock { $0 = true }
        }
        running.list = []
        ownership.reevaluate()
        #expect(changed.withLock { $0 })
        #expect(ownership.ownsGlobalInput)
    }

    /// 시작 전에는 판정하지 않고, 두 번 시작해도 처음 것만 쓴다
    @Test func startsOnce() {
        let running = FakeRunning()
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        ownership.reevaluate()
        #expect(!ownership.ownsGlobalInput)
        var first = 0, second = 0
        ownership.start(observeRunningApplications: false) { first += 1 }
        ownership.start(observeRunningApplications: false) { second += 1 }
        #expect(first == 1)
        #expect(second == 0)
    }

    /// 나 자신이 빠진 목록(LaunchServices 가 잠깐 주는 빈 목록)으로는 맡지 않고, 제대로 된 목록이 오면 다시 판정한다.
    /// (자신이 빠진 빈 목록을 그대로 쓰면 먼저 뜬 인스턴스가 살아 있는데 맡아 둘이 함께 갖는다: 실험에서 재현)
    @Test func ignoresSnapshotWithoutSelf() {
        let me = instance(4242, launchedAt: 100)
        let other = instance(100, launchedAt: 50)
        var list = [me, other]
        let ownership = InstanceOwnership(current: { me }, running: { list }, retryDelay: nil)
        var acquired = 0
        ownership.start(observeRunningApplications: false) { acquired += 1 }
        #expect(ownership.blockingPID == other.pid)

        list = []
        ownership.reevaluate()
        #expect(!ownership.ownsGlobalInput)
        #expect(ownership.blockingPID == other.pid)
        #expect(ownership.ignoredSnapshotCount == 1)
        #expect(acquired == 0)

        list = [me]
        ownership.reevaluate()
        #expect(ownership.ownsGlobalInput)
        #expect(acquired == 1)
    }

    /// 믿지 않은 목록 뒤에는 KVO 가 다시 오지 않을 수 있어 잠시 뒤 스스로 다시 본다
    @Test func retriesAfterIgnoredSnapshot() async throws {
        let me = instance(4242, launchedAt: 100)
        var list: [InstanceGuard.Instance] = []
        let ownership = InstanceOwnership(current: { me }, running: { list }, retryDelay: .milliseconds(20))
        var acquired = 0
        ownership.start(observeRunningApplications: false) { acquired += 1 }
        #expect(!ownership.ownsGlobalInput)
        #expect(ownership.ignoredSnapshotCount == 1)
        list = [me]
        for _ in 0..<100 where !ownership.ownsGlobalInput {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ownership.ownsGlobalInput)
        #expect(acquired == 1)
    }

    /// 막혀 있는 동안에만 실제 실행 목록을 KVO 로 지켜보고, 맡으면 관찰을 멈춘다
    @Test func observesRunningApplicationsOnlyWhileBlocked() {
        let running = FakeRunning()
        running.list = [instance(100, launchedAt: 50)]
        let ownership = makeOwnership(running, me: instance(4242, launchedAt: 100))
        ownership.start {}
        #expect(ownership.isObservingRunningApplications)
        running.list = []
        ownership.reevaluate()
        #expect(ownership.ownsGlobalInput)
        #expect(!ownership.isObservingRunningApplications)
    }
}

/// 클립보드 기록 감시도 소유 인스턴스만 켠다 (D-snippets-2: 다른 인스턴스의 감시가 맡은 쪽이 되돌린 원래 내용을 새 복사로 기록했다).
/// 감시만 끄고 기록 읽기(런처 `clip` 검색·보드에 다시 쓰기)는 맡지 않은 인스턴스에서도 된다.
@MainActor
@Suite("OwnedFeatures")
struct OwnedFeaturesTests {
    private final class Counter {
        var clipboard = 0, snippets = 0, hotkeys = 0, clipboardHotkey = 0
        var launcherHotkey = 0, snippetViewerHotkey = 0, clipboardMerge = 0
        var order: [String] = []
        /// 소유 인스턴스만 켜는 훅 7개가 불린 횟수
        var all: [Int] { [clipboard, snippets, hotkeys, clipboardHotkey, launcherHotkey, snippetViewerHotkey, clipboardMerge] }
    }

    private let bundle = "com.jaewoolee.toktok"

    private func instance(_ pid: pid_t, launchedAt seconds: TimeInterval) -> InstanceGuard.Instance {
        InstanceGuard.Instance(pid: pid, bundleID: bundle, launchDate: Date(timeIntervalSinceReferenceDate: seconds))
    }

    private func features(_ counter: Counter) -> OwnedFeatures {
        OwnedFeatures(
            startClipboardHistory: { counter.clipboard += 1; counter.order.append("clipboard") },
            startSnippetExpansion: { counter.snippets += 1; counter.order.append("snippets") },
            startWorkflowHotkeys: { counter.hotkeys += 1; counter.order.append("hotkeys") },
            startClipboardHotkey: { counter.clipboardHotkey += 1; counter.order.append("clipboardHotkey") },
            startLauncherHotkey: { counter.launcherHotkey += 1; counter.order.append("launcherHotkey") },
            startSnippetViewerHotkey: { counter.snippetViewerHotkey += 1; counter.order.append("snippetViewerHotkey") },
            startClipboardMerge: { counter.clipboardMerge += 1; counter.order.append("clipboardMerge") }
        )
    }

    /// ⌥⌥ 런처 호출과 드래그 휠도 맡는 인스턴스만 켠다 (leftovers-9: 두 인스턴스가 같은 탭에 런처·휠을 두 번 띄웠다).
    /// 먼저 뜬 인스턴스가 있으면 켜지 않고, 이어받을 때 다른 전역 입력 다음에 한 번 켠다.
    @Test func doubleTapTriggerAndDragWheelStartOnlyWhenOwner() {
        let me = instance(4242, launchedAt: 100)
        var others = [instance(100, launchedAt: 50)]
        let ownership = InstanceOwnership(current: { me }, running: { [me] + others }, retryDelay: nil)
        let counter = Counter()
        var owned = features(counter)
        owned.startDoubleTapTrigger = { counter.order.append("doubleTap") }
        owned.startDragWheel = { counter.order.append("dragWheel") }

        ownership.start(observeRunningApplications: false, features: owned)
        #expect(counter.order.isEmpty, "소유자가 아니면 ⌥⌥ 감시·드래그 휠을 켜지 않는다")

        others = []
        ownership.reevaluate()
        ownership.reevaluate()
        #expect(counter.order.suffix(2) == ["doubleTap", "dragWheel"])
        #expect(counter.order.filter { $0 == "doubleTap" || $0 == "dragWheel" }.count == 2, "이어받을 때 한 번만")
    }

    /// 먼저 뜬 인스턴스가 있으면 클립보드 감시도 켜지 않고, 이어받을 때 전역 입력과 함께 한 번 켠다
    @Test func clipboardHistoryStartsOnlyWhenOwner() {
        let me = instance(4242, launchedAt: 100)
        var others = [instance(100, launchedAt: 50)]
        let ownership = InstanceOwnership(current: { me }, running: { [me] + others }, retryDelay: nil)
        let counter = Counter()

        ownership.start(observeRunningApplications: false, features: features(counter))
        #expect(counter.all == [0, 0, 0, 0, 0, 0, 0], "소유자가 아니면 런처 호출 핫키·스니펫 뷰어 핫키·⌘C⌘C 까지 하나도 켜지 않는다")
        #expect(counter.order.isEmpty)

        others = []
        ownership.reevaluate()
        ownership.reevaluate()
        #expect(counter.all == [1, 1, 1, 1, 1, 1, 1], "이어받을 때 모두 한 번씩")
        // 클립보드 뷰어 핫키는 워크플로 핫키 계획이 선 뒤에 (같은 조합이면 워크플로가 이긴다).
        // 톡톡 핫키끼리 겹치면 먼저 등록한 쪽이 이기므로 워크플로 → 클립보드 뷰어 → 런처 호출 → 스니펫 뷰어 순서를 지킨다 (GlobalHotkeyController 주석).
        #expect(counter.order == [
            "clipboard", "snippets", "hotkeys", "clipboardHotkey", "launcherHotkey", "snippetViewerHotkey", "clipboardMerge",
        ])
    }

    @Test func soleInstanceStartsClipboardHistoryRightAway() {
        let me = instance(4242, launchedAt: 100)
        let ownership = InstanceOwnership(current: { me }, running: { [me] }, retryDelay: nil)
        let counter = Counter()
        ownership.start(observeRunningApplications: false, features: features(counter))
        #expect(counter.all == [1, 1, 1, 1, 1, 1, 1])
    }

    /// 감시를 시작하지 않은 기록(맡지 않은 인스턴스)도 같은 기록 DB 를 검색하고 보드에 다시 쓸 수 있다
    @Test func historyWithoutMonitorStillSearchesAndWrites() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let pasteboard = ClipboardFixture.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        // 맡은 인스턴스가 기록한 행
        let writer = try ClipboardStore(directory: directory)
        let recorded = try #require(writer.add(ClipboardFixture.textEntry("공유 기록 한 줄", source: ClipboardFixture.safari), at: Date()))

        let history = ClipboardHistory(settings: ClipboardFixture.makeSettings(), directory: directory, pasteboard: pasteboard, currentSource: { nil })
        #expect(history.monitor == nil)
        #expect(history.search("공유", limit: 10).map(\.id) == [recorded.id])
        try history.write(entryID: recorded.id)
        #expect(pasteboard.string(forType: .string) == "공유 기록 한 줄")
        #expect(history.monitor == nil)
    }
}
