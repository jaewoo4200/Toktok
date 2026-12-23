import AppKit
import Observation

/// 이 인스턴스가 전역 입력 기능을 맡는지 정하고, 못 맡았으면 맡을 수 있게 될 때까지 지켜본다 (판정 규칙은 `InstanceGuard`).
/// 맡는 인스턴스가 켜는 기능 목록은 `OwnedFeatures` (전역 입력 + 클립보드 기록 감시).
///
/// 계약:
/// - `start(onAcquire:)` 는 한 번만 판정을 시작한다. 바로 맡으면 그 자리에서 `onAcquire` 를 부른다.
/// - 못 맡으면 `NSWorkspace.runningApplications` 를 KVO 로 지켜보며 실행 목록이 바뀔 때마다 다시 판정하고,
///   막던 인스턴스가 모두 끝나는 순간 맡는다 (`onAcquire` 는 처음 맡을 때 한 번만). 맡은 뒤에는 관찰을 멈추고 끝날 때까지 놓지 않는다.
/// - 나 자신이 빠진 실행 목록(LaunchServices 가 잠깐 주는 빈 목록)은 판정에 쓰지 않고, 상태를 그대로 둔 채 잠시 뒤 다시 본다.
/// - 종료 감지를 KVO 로 하는 이유: LSUIElement(.accessory) 앱인 톡톡의 종료에는 `didTerminateApplicationNotification` 이 오지 않는다.
///   KVO 는 정상 종료·SIGTERM·SIGKILL 모두에 불리고, 불릴 때는 이미 목록에서 빠져 있다.
///   `DispatchSource` 프로세스 종료 소스는 더 빨리 오지만 그때는 아직 목록에 남아 있고(다시 판정하면 계속 막힘),
///   `NSRunningApplication.isTerminated` KVO 는 관찰 대상(끝난 앱의 NSRunningApplication)이 해제될 때 관찰 해제에서 앱이 죽는다.
/// - 상태(`ownsGlobalInput`, `blockingPID`)는 @Observable 이라 설정 창·상태 메뉴가 따라간다.
/// - 실행 목록은 주입한다 (테스트는 가짜 목록으로 전이를 고정하고 `reevaluate()` 를 직접 부른다).
@MainActor
@Observable
final class InstanceOwnership {
    static let shared = InstanceOwnership()

    /// 이 인스턴스가 전역 입력 기능을 맡았는지
    private(set) var ownsGlobalInput = false
    /// 맡지 못하게 막고 있는 인스턴스 가운데 가장 먼저 뜬 것 (지금 맡고 있을 쪽). 맡았거나 판정 전이면 nil.
    private(set) var blockingPID: pid_t?

    @ObservationIgnored private let currentInstance: @MainActor () -> InstanceGuard.Instance
    @ObservationIgnored private let runningInstances: @MainActor () -> [InstanceGuard.Instance]
    @ObservationIgnored private let retryDelay: Duration?
    @ObservationIgnored private var onAcquire: (@MainActor () -> Void)?
    @ObservationIgnored private var runningObservation: NSKeyValueObservation?
    @ObservationIgnored private var pendingRetry: Task<Void, Never>?
    @ObservationIgnored private(set) var isStarted = false
    /// 믿지 않고 건너뛴 실행 목록 수 (테스트·로그용)
    @ObservationIgnored private(set) var ignoredSnapshotCount = 0

    /// 다른 인스턴스가 전역 입력을 맡고 있을 때 설정 창(스니펫 자동 확장·워크플로 핫키)과 상태 메뉴에 보일 한 줄.
    /// 이 인스턴스가 맡았거나 아직 판정 전이면 nil.
    var statusText: String? {
        guard !ownsGlobalInput, let blockingPID else { return nil }
        return "다른 톡톡 인스턴스(pid \(blockingPID))가 전역 입력·클립보드 기록을 맡고 있음 — 그쪽이 끝나면 이어받음"
    }

    /// 테스트용: 실행 목록을 KVO 로 지켜보는 중인지
    var isObservingRunningApplications: Bool { runningObservation != nil }

    /// 인자를 비우면 이 프로세스와 실제 실행 목록(같은 번들 ID, 자신 포함)을 쓴다.
    /// `retryDelay`: 믿지 않은 목록을 건너뛴 뒤 다시 볼 때까지 (nil 이면 다시 보지 않는다. 테스트는 `reevaluate()` 를 직접 부른다).
    init(
        current: @escaping @MainActor () -> InstanceGuard.Instance = { InstanceGuard.current() },
        running: @escaping @MainActor () -> [InstanceGuard.Instance] = { InstanceGuard.runningInstances() },
        retryDelay: Duration? = .milliseconds(300)
    ) {
        currentInstance = current
        runningInstances = running
        self.retryDelay = retryDelay
    }

    /// 판정을 시작한다. `observeRunningApplications` 가 false 면 KVO 를 걸지 않는다 (테스트가 `reevaluate()` 를 직접 부른다).
    func start(observeRunningApplications: Bool = true, onAcquire: @escaping @MainActor () -> Void) {
        guard !isStarted else { return }
        isStarted = true
        self.onAcquire = onAcquire
        reevaluate()
        if !ownsGlobalInput, observeRunningApplications {
            runningObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) { [weak self] _, _ in
                // 목록은 메인 런루프에서 바뀌지만, 판정은 메인 액터에서 한 번 건너가 한다
                Task { @MainActor [weak self] in self?.reevaluate() }
            }
        }
    }

    /// 실행 목록이 바뀌었을 때 다시 판정한다. 이미 맡았거나 시작 전이면 아무 일도 하지 않는다.
    func reevaluate() {
        guard isStarted, !ownsGlobalInput else { return }
        let me = currentInstance()
        let running = runningInstances()
        guard InstanceGuard.isPlausibleSnapshot(running, me: me) else {
            ignoredSnapshotCount += 1
            DebugLog.log("instance ownership: ignored a running-application list without this process (\(running.map(\.pid)))")
            scheduleRetry()
            return
        }
        let blockers = InstanceGuard.blockers(of: me, among: running)
        if let first = blockers.first {
            if blockingPID != first.pid {
                blockingPID = first.pid
                DebugLog.log("another Toktok instance is running (pid \(blockers.map(\.pid))): global input features stay off here until it quits")
            }
            return
        }
        ownsGlobalInput = true
        blockingPID = nil
        runningObservation?.invalidate()
        runningObservation = nil
        pendingRetry?.cancel()
        pendingRetry = nil
        DebugLog.log("instance ownership: this instance (pid \(me.pid)) owns global input and clipboard history")
        let acquire = onAcquire
        onAcquire = nil
        acquire?()
    }

    /// 믿지 않은 목록 뒤에는 KVO 가 다시 오지 않을 수 있으므로(그사이 아무 앱도 뜨거나 끝나지 않으면) 한 번 더 본다
    private func scheduleRetry() {
        guard let retryDelay, pendingRetry == nil else { return }
        pendingRetry = Task { @MainActor [weak self] in
            try? await Task.sleep(for: retryDelay)
            guard let self, !Task.isCancelled else { return }
            self.pendingRetry = nil
            self.reevaluate()
        }
    }
}

/// 한 인스턴스만 켜는 기능들: 전역 입력(⌥⌥ 호출·드래그 휠·스니펫 자동 확장·워크플로 핫키·클립보드 뷰어 핫키)과 클립보드 기록 감시.
/// - 전역 입력: 둘이 켜면 같은 키 입력에 둘 다 반응한다 (⌫·⌘V·핫키 체인이 두 번).
/// - 클립보드 기록 감시: 둘이 감시하면 맡은 인스턴스가 되돌린 원래 내용(스니펫 임시 쓰기·⌘C 캡처 뒤 복원)을 다른 인스턴스가
///   지금 앞 앱 출처의 새 복사로 기록한다 (`noteSelfWrite` 는 자기 프로세스 감시만 건너뛴다). 제외 앱에서 복사한 비밀값이 공유 기록 DB 에 들어가는 길.
///   감시만 끈다: 런처의 `clip` 검색·붙여넣기(같은 기록 DB 읽기)는 맡지 않은 인스턴스에서도 된다.
/// AppDelegate 가 실제 기능을 넣고, 테스트는 셈하는 클로저를 넣는다.
struct OwnedFeatures {
    var startClipboardHistory: @MainActor () -> Void
    var startSnippetExpansion: @MainActor () -> Void
    var startWorkflowHotkeys: @MainActor () -> Void
    /// 클립보드 뷰어 전역 핫키. 워크플로 핫키 다음에 켠다 (같은 조합이면 워크플로 쪽이 이기도록 계획을 먼저 세운다).
    var startClipboardHotkey: @MainActor () -> Void = {}
    /// 런처 호출 핫키 (설정에서 키 조합 호출을 켰을 때). 워크플로·클립보드 뷰어 핫키 다음에 켠다.
    var startLauncherHotkey: @MainActor () -> Void = {}
    /// 스니펫 뷰어 전역 핫키
    var startSnippetViewerHotkey: @MainActor () -> Void = {}
    /// ⌘C⌘C 클립 이어 붙이기 감시 (설정에서 켰을 때 전역 키 입력을 본다)
    var startClipboardMerge: @MainActor () -> Void = {}
    /// 수정키 더블 탭(⌥⌥) 런처 호출 감시 (F-01). 둘이 켜면 같은 탭에 런처 두 개가 뜨고 나중 것이 키 입력을 가져간다.
    var startDoubleTapTrigger: @MainActor () -> Void = {}
    /// 파일 드래그 중 수정키 탭으로 여는 드래그 휠 (F-30). 둘이 켜면 휠이 두 개 뜬다.
    var startDragWheel: @MainActor () -> Void = {}

    @MainActor
    func startAll() {
        startClipboardHistory()
        startSnippetExpansion()
        startWorkflowHotkeys()
        startClipboardHotkey()
        startLauncherHotkey()
        startSnippetViewerHotkey()
        startClipboardMerge()
        startDoubleTapTrigger()
        startDragWheel()
    }
}

extension InstanceOwnership {
    /// 맡는 순간(바로 또는 이어받을 때) `features` 를 모두 한 번 켠다
    func start(observeRunningApplications: Bool = true, features: OwnedFeatures) {
        start(observeRunningApplications: observeRunningApplications) { features.startAll() }
    }
}
