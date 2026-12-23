import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 스크립트 필터 실행을 테스트가 끝내는 가짜 실행기. 실행 순서·취소를 기록하고, `finish` 가 불릴 때까지 기다린다.
@MainActor
final class FakeScriptFilterRunner {
    private struct Pending {
        let id: Int
        let request: ScriptFilterRunRequest
        let continuation: CheckedContinuation<ScriptRunResult, Error>
    }

    /// 실행이 시작된 순서 (질의)
    private(set) var started: [String] = []
    /// 실행 요청 전체 (환경 변수·argv 확인용)
    private(set) var requests: [ScriptFilterRunRequest] = []
    /// 취소(프로세스를 죽이는 경로)된 질의
    private(set) var cancelled: [String] = []
    private var pending: [Pending] = []
    private var nextID = 0

    var pendingQueries: [String] { pending.map(\.request.query) }

    func run(_ request: ScriptFilterRunRequest) async throws -> ScriptRunResult {
        started.append(request.query)
        requests.append(request)
        nextID += 1
        let id = nextID
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.append(Pending(id: id, request: request, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel(id: id) }
        }
    }

    /// 질의가 `query` 인 가장 오래된 실행을 끝낸다. 항목 제목들로 JSON 을 만든다.
    func finish(_ query: String, titles: [String], extra: String = "") {
        let items = titles.map { #"{"title": "\#($0)", "arg": "\#($0)"}"# }.joined(separator: ",")
        finish(query, stdout: #"{"items": [\#(items)]\#(extra)}"#)
    }

    func finish(_ query: String, stdout: String) {
        guard let index = pending.firstIndex(where: { $0.request.query == query }) else {
            Issue.record("끝낼 실행이 없다: \(query) (대기: \(pendingQueries))")
            return
        }
        let entry = pending.remove(at: index)
        entry.continuation.resume(returning: ScriptRunResult(stdout: stdout, stderr: "", exitCode: 0, timedOut: false, duration: 0.01))
    }

    private func cancel(id: Int) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let entry = pending.remove(at: index)
        cancelled.append(entry.request.query)
        entry.continuation.resume(throwing: CancellationError())
    }
}

/// 런처 쪽 가짜 (보이는 결과·질의·rerun 요청 기록)
@MainActor
final class FakeWorkflowLauncherLink: WorkflowProviderLauncherLink {
    var chainHandler: (@MainActor (WorkflowChainRequest) -> String?)?
    var isLauncherVisible = true
    var currentQuery: String?
    var visibleItems: [SearchItem] = []
    private(set) var refreshRequests: [String] = []
    private var hiddenHandlers: [@MainActor () -> Void] = []

    func refreshIfShowing(raw: String) {
        refreshRequests.append(raw)
    }

    func whenHidden(_ handler: @escaping @MainActor () -> Void) {
        hiddenHandlers.append(handler)
    }

    /// 런처가 닫혔다
    func hide() {
        isLauncherVisible = false
        let handlers = hiddenHandlers
        hiddenHandlers = []
        for handler in handlers { handler() }
    }
}

/// 가짜 실행기·가짜 런처·가짜 시계로 만든 의존성. `sleep` 은 기다리지 않고 기록만 한다 (취소면 던진다).
@MainActor
final class FakeProviderWorld {
    let runner = FakeScriptFilterRunner()
    let launcher = FakeWorkflowLauncherLink()
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    /// 연락처 File Filter 의 가짜 결과와 받은 질의
    var contactResult: WorkflowContactSearchResult = .records([])
    private(set) var contactQueries: [WorkflowContactQuery] = []
    /// File Filter 의 가짜 Spotlight 결과
    var filePaths: [String] = []
    private(set) var sleeps: [Duration] = []
    /// 걸린 sleep 을 테스트가 풀 때까지 붙잡아 둘지 (rerun 간격 확인용)
    var holdsSleeps = false
    private var heldSleeps: [CheckedContinuation<Void, Error>] = []

    var dependencies: WorkflowProviderDependencies {
        WorkflowProviderDependencies(
            runScript: { [runner] request in try await runner.run(request) },
            sleep: { [weak self] duration in
                guard let self else { return }
                self.sleeps.append(duration)
                try Task.checkCancellation()
                if self.holdsSleeps {
                    try await withCheckedThrowingContinuation { self.heldSleeps.append($0) }
                }
            },
            now: { [weak self] in self?.now ?? Date() },
            launcher: launcher,
            searchContacts: { [weak self] query in
                guard let self else { return .records([]) }
                self.contactQueries.append(query)
                return self.contactResult
            },
            searchFiles: { [weak self] _, _, limit in Array((self?.filePaths ?? []).prefix(limit)) }
        )
    }

    /// 붙잡아 둔 sleep 을 모두 푼다
    func releaseSleeps() {
        let held = heldSleeps
        heldSleeps = []
        for continuation in held { continuation.resume() }
    }

    var heldSleepCount: Int { heldSleeps.count }
}
