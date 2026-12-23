import Foundation

/// 스크립트 필터 바인딩(워크플로+객체) 하나의 실행 줄 (Run Behaviour 의 Queue Mode "Wait for previous to finish", workflows-5).
///
/// 계약:
/// - 실행은 검색 Task 와 묶이지 않은 별도 Task 에서 돈다. 키를 빨리 쳐서 검색이 취소돼도 실행 중인 스크립트를 죽이지 않는다.
/// - 실행 중에 다른 일감이 오면 대기열 한 칸(`pending`)에 넣는다. 대기는 늘 최신 하나뿐이라 새 일감이 오면 앞 대기를 버린다
///   (버려진 대기를 기다리던 쪽은 nil 을 받는다).
/// - 실행이 끝나면 그 일감을 기다리던 쪽에 결과를 주고, 다른 일감을 기다리는 쪽(리스너)에는 중간 결과로 알린 뒤, 대기 일감을 바로 돌린다.
/// - 같은 일감(인자·환경이 같은)이 이미 돌고 있으면 새로 돌리지 않고 그 결과를 같이 기다린다.
/// - 기다리던 검색이 취소되면 nil 을 받고 빠진다. 그 대기 일감을 더 기다리는 쪽이 없으면 대기에서 지운다 (돌릴 이유가 없다).
/// - 메인 액터에서만 쓴다. 시간에 기대지 않으므로 테스트는 가짜 실행기의 완료 시점으로 순서를 정한다.
@MainActor
final class ScriptFilterRunLane<Job: Equatable, Outcome> {
    /// 기록용 사건 (디버그 로그의 대기열 줄)
    enum Event: Equatable {
        /// 일감을 바로 돌리기 시작함
        case started(Job)
        /// 실행 중인 같은 일감의 결과를 같이 기다림
        case joined(Job)
        /// 앞 실행(첫 값)이 끝날 때까지 대기 (두 번째 값)
        case queued(Job, behind: Job)
        /// 대기 일감(첫 값)을 새 일감(두 번째 값)으로 바꿈
        case replaced(Job, by: Job)
        /// 기다리는 쪽이 모두 빠져 대기 일감을 버림
        case dropped(Job)
        /// 실행이 끝남
        case finished(Job)
    }

    private struct Waiter {
        let job: Job
        let continuation: CheckedContinuation<Outcome?, Never>
    }

    private struct Pending {
        let job: Job
        let start: @MainActor () async -> Outcome
    }

    private(set) var running: Job?
    private var pending: Pending?
    private var waiters: [Int: Waiter] = [:]
    private var listeners: [Int: @MainActor (Job, Outcome) -> Void] = [:]
    private var nextID = 0
    /// 사건 알림 (디버그 로그). 없어도 된다.
    var onEvent: (@MainActor (Event) -> Void)?

    init() {}

    /// 대기 중인 일감 (테스트·로그용)
    var pendingJob: Job? { pending?.job }

    /// `job` 의 결과를 기다린다. 아무것도 돌고 있지 않으면 `start` 로 바로 돌리고, 다른 일감이 돌고 있으면 대기열에 넣는다.
    /// 기다리던 Task 가 취소되거나 대기 일감이 더 새 일감으로 바뀌면 nil.
    func submit(_ job: Job, start: @escaping @MainActor () async -> Outcome) async -> Outcome? {
        let id = makeID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Outcome?, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                waiters[id] = Waiter(job: job, continuation: continuation)
                enqueue(job, start: start)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.withdraw(id) }
        }
    }

    /// 실행이 끝날 때마다 (어느 일감이든) 불린다. `removeListener` 로 뗀다.
    func addListener(_ listener: @escaping @MainActor (Job, Outcome) -> Void) -> Int {
        let id = makeID()
        listeners[id] = listener
        return id
    }

    func removeListener(_ id: Int) {
        listeners[id] = nil
    }

    // MARK: - 내부

    private func makeID() -> Int {
        nextID += 1
        return nextID
    }

    private func enqueue(_ job: Job, start: @escaping @MainActor () async -> Outcome) {
        if let running {
            if running == job {
                onEvent?(.joined(job))
                return
            }
            if let previous = pending {
                guard previous.job != job else { return }
                pending = Pending(job: job, start: start)
                onEvent?(.replaced(previous.job, by: job))
                resolve(previous.job, with: nil)
            } else {
                pending = Pending(job: job, start: start)
                onEvent?(.queued(job, behind: running))
            }
            return
        }
        begin(Pending(job: job, start: start))
    }

    private func begin(_ work: Pending) {
        running = work.job
        onEvent?(.started(work.job))
        Task { @MainActor [weak self] in
            let outcome = await work.start()
            self?.finish(work.job, outcome: outcome)
        }
    }

    private func finish(_ job: Job, outcome: Outcome) {
        running = nil
        onEvent?(.finished(job))
        resolve(job, with: outcome)
        for listener in listeners.values { listener(job, outcome) }
        if let next = pending {
            pending = nil
            begin(next)
        }
    }

    /// `job` 을 기다리던 쪽 모두에 값을 준다
    private func resolve(_ job: Job, with outcome: Outcome?) {
        for (id, waiter) in waiters where waiter.job == job {
            waiters[id] = nil
            waiter.continuation.resume(returning: outcome)
        }
    }

    /// 취소된 검색을 뺀다. 대기 일감을 기다리는 쪽이 더 없으면 대기도 지운다.
    private func withdraw(_ id: Int) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.continuation.resume(returning: nil)
        if let pending, pending.job == waiter.job, !waiters.values.contains(where: { $0.job == pending.job }) {
            self.pending = nil
            onEvent?(.dropped(pending.job))
        }
    }
}
