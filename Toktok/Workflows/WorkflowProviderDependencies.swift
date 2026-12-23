import Foundation
import ToktokCore

/// 스크립트 필터 한 번 실행에 넘기는 값 (실제 실행기는 `WorkflowScriptRunner.run`, 테스트는 가짜 실행기가 받는다)
struct ScriptFilterRunRequest: Sendable, Equatable {
    var script: AlfredScript
    /// `{query}` 모드의 치환 값
    var query: String
    /// argv 모드·외부 스크립트에 넘길 값 (`WorkflowScriptRunner.argv(for:treatsEmptyAsNil:)`)
    var argv: [String]
    var workflowFolder: URL
    var environment: [String: String]
    var timeout: TimeInterval
}

/// WorkflowProvider 가 런처에 닿는 쪽. 실제는 `LiveWorkflowLauncherLink` (`WorkflowLauncherBridge.shared` 를 감싼다), 테스트는 가짜.
@MainActor
protocol WorkflowProviderLauncherLink: AnyObject {
    /// 엔진이 입력 객체로 이어 갈 때 부르는 처리기 (workflows-17). 프로바이더가 붙인다.
    var chainHandler: (@MainActor (WorkflowChainRequest) -> String?)? { get set }
    var isLauncherVisible: Bool { get }
    /// 지금 검색창 글자 (런처가 없으면 nil)
    var currentQuery: String? { get }
    /// 지금 런처에 보이는 결과 항목 (보이지 않으면 빈 배열). 이전 키 입력의 결과를 다시 내 깜빡임을 없애는 데 쓴다 (workflows-4).
    var visibleItems: [SearchItem] { get }
    /// 런처가 보이고 질의가 `raw` 그대로면 같은 질의로 다시 검색한다 (rerun, workflows-11)
    func refreshIfShowing(raw: String)
    /// 런처가 닫히면 한 번 부른다 (세션 변수·rerun·이어지는 입력을 끝내는 데 쓴다). 이미 닫혀 있으면 곧 부른다.
    func whenHidden(_ handler: @escaping @MainActor () -> Void)
}

/// WorkflowProvider 가 바깥 세계(프로세스, 시간, 런처)에 닿는 곳. 테스트는 가짜를 넣어 시간에 기대지 않고 순서를 정한다.
@MainActor
struct WorkflowProviderDependencies {
    /// 스크립트 필터 실행. 이 함수를 부른 Task 가 취소되면 프로세스를 죽여야 한다 (Queue Mode "Terminate previous").
    var runScript: @MainActor (ScriptFilterRunRequest) async throws -> ScriptRunResult
    /// 기다리기 (queue delay, rerun 간격). 취소되면 throw.
    var sleep: @MainActor (Duration) async throws -> Void
    var now: @MainActor () -> Date
    var launcher: WorkflowProviderLauncherLink
    /// 연락처를 찾는 File Filter 의 검색 (workflows-6). 실제는 CNContactStore, 테스트는 가짜 (실제 연락처·권한 대화상자에 닿지 않게).
    var searchContacts: @MainActor (WorkflowContactQuery) async -> WorkflowContactSearchResult
    /// File Filter 의 Spotlight 검색 (설정, 질의, 최대 수) → 경로들. 테스트는 임시 폴더 경로를 돌려주는 가짜.
    var searchFiles: @MainActor (AlfredFileFilterInput, String, Int) async -> [String]

    init(
        runScript: @escaping @MainActor (ScriptFilterRunRequest) async throws -> ScriptRunResult,
        sleep: @escaping @MainActor (Duration) async throws -> Void,
        now: @escaping @MainActor () -> Date,
        launcher: WorkflowProviderLauncherLink,
        searchContacts: @escaping @MainActor (WorkflowContactQuery) async -> WorkflowContactSearchResult = { _ in .records([]) },
        searchFiles: @escaping @MainActor (AlfredFileFilterInput, String, Int) async -> [String] = { _, _, _ in [] }
    ) {
        self.runScript = runScript
        self.sleep = sleep
        self.now = now
        self.launcher = launcher
        self.searchContacts = searchContacts
        self.searchFiles = searchFiles
    }

    /// 실제 앱: 실제 프로세스, 실제 시계, `WorkflowLauncherBridge.shared`
    static var live: WorkflowProviderDependencies { live(bridge: .shared) }

    /// 실제 실행기에 런처 통로만 따로 (테스트가 전역 `WorkflowLauncherBridge.shared` 를 건드리지 않게)
    static func live(bridge: WorkflowLauncherBridge) -> WorkflowProviderDependencies {
        WorkflowProviderDependencies(
            runScript: { request in
                try await WorkflowScriptRunner.run(
                    request.script,
                    query: request.query,
                    argv: request.argv,
                    workflowFolder: request.workflowFolder,
                    environment: request.environment,
                    timeout: request.timeout
                )
            },
            sleep: { duration in try await Task.sleep(for: duration) },
            now: { Date() },
            launcher: LiveWorkflowLauncherLink(bridge: bridge),
            searchContacts: { query in await WorkflowContactsSearch.search(query) },
            searchFiles: { input, query, limit in await WorkflowFileSearch.search(input, query: query, limit: limit) }
        )
    }
}

/// `WorkflowLauncherBridge` 를 WorkflowProvider 쪽 계약으로 감싼다. 런처가 닫히는 것은 알림이 없어 `whenHidden` 이 걸려 있는 동안만
/// `pollInterval` 마다 `isLauncherVisible` 을 본다 (워크플로 키워드 모드에서 세션 상태가 있을 때만 돈다).
@MainActor
final class LiveWorkflowLauncherLink: WorkflowProviderLauncherLink {
    static let pollInterval: Duration = .milliseconds(300)

    private let bridge: WorkflowLauncherBridge
    private var hiddenHandlers: [@MainActor () -> Void] = []
    private var watchTask: Task<Void, Never>?

    init(bridge: WorkflowLauncherBridge) {
        self.bridge = bridge
    }

    var chainHandler: (@MainActor (WorkflowChainRequest) -> String?)? {
        get { bridge.chainHandler }
        set { bridge.chainHandler = newValue }
    }

    var isLauncherVisible: Bool { bridge.isLauncherVisible }
    var currentQuery: String? { bridge.currentQuery }

    var visibleItems: [SearchItem] {
        guard bridge.isLauncherVisible, let coordinator = bridge.coordinator else { return [] }
        return coordinator.results.map(\.item)
    }

    func refreshIfShowing(raw: String) {
        bridge.refreshIfShowing(raw: raw)
    }

    func whenHidden(_ handler: @escaping @MainActor () -> Void) {
        hiddenHandlers.append(handler)
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.bridge.isLauncherVisible {
                    self.fireHidden()
                    return
                }
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    private func fireHidden() {
        watchTask = nil
        let handlers = hiddenHandlers
        hiddenHandlers = []
        for handler in handlers { handler() }
    }
}
