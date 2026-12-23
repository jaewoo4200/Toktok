import Foundation
import ToktokCore

/// 1Password CLI 오류. 문구에 `op` 의 출력(계정 이메일이 들어 있을 수 있다)을 싣지 않는다.
enum OnePasswordError: LocalizedError, Equatable {
    case notInstalled
    case notSignedIn
    case failed(exitCode: Int32)
    case timedOut
    case unreadable

    var errorDescription: String? {
        switch self {
        case .notInstalled: return "1Password CLI(op)가 없습니다"
        case .notSignedIn: return "1Password CLI 에 로그인되어 있지 않습니다"
        case .failed(let code): return "1Password CLI 가 실패했습니다 (종료 코드 \(code))"
        case .timedOut: return "1Password CLI 가 응답하지 않습니다"
        case .unreadable: return "1Password 목록을 읽지 못했습니다"
        }
    }
}

/// `op` 실행 (테스트는 가짜). 표준 출력만 돌려주고, 실패는 `OnePasswordError` 로.
protocol OnePasswordCLIRunning: Sendable {
    /// 실행 파일 경로 (없으면 nil)
    func executablePath(override: String) -> String?
    func run(_ executable: String, arguments: [String]) async throws -> Data
}

/// 기본 구현: Homebrew·/usr/local 의 `op` 를 워크플로 스크립트와 같은 실행기로 돌린다.
/// 1Password 앱의 CLI 연동을 켜 두었으면 처음 한 번 1Password 가 잠금 해제(Touch ID)를 묻는다.
struct SystemOnePasswordCLI: OnePasswordCLIRunning {
    static let candidates = ["/opt/homebrew/bin/op", "/usr/local/bin/op", "/usr/bin/op"]
    static let timeout: TimeInterval = 30

    func executablePath(override: String) -> String? {
        let manual = (override as NSString).expandingTildeInPath
        let paths = (manual.isEmpty ? [] : [manual]) + Self.candidates
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func run(_ executable: String, arguments: [String]) async throws -> Data {
        let result = try await WorkflowScriptRunner.launch(
            executable: executable,
            arguments: arguments,
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser,
            environment: [:],
            timeout: Self.timeout
        )
        if result.timedOut { throw OnePasswordError.timedOut }
        guard result.exitCode == 0 else {
            let stderr = result.stderr.lowercased()
            if stderr.contains("not signed in") || stderr.contains("sign in") || stderr.contains("no accounts") || stderr.contains("signin") {
                throw OnePasswordError.notSignedIn
            }
            throw OnePasswordError.failed(exitCode: result.exitCode)
        }
        return Data(result.stdout.utf8)
    }
}

/// 1Password 항목 목록 캐시 (`op item list --format json`, `op account list --format json`).
///
/// - 목록에는 비밀 값이 없다. 읽은 출력은 메모리에만 두고, 로그에는 개수와 상태만 남긴다.
/// - `ttl` 동안 다시 읽지 않는다. 같은 때 두 번 부르면 한 번만 읽는다. 실패한 상태(로그인 안 됨 등)는 다음 검색 때 다시 시도한다.
@MainActor
final class OnePasswordStore {
    static let shared = OnePasswordStore(settings: .shared)
    static let ttl: TimeInterval = 10 * 60
    /// 실패한 뒤 다시 부르지 않는 시간 (잠긴 1Password 에 키 입력마다 잠금 해제를 묻지 않게)
    static let failureBackoff: TimeInterval = 20

    enum State: Equatable {
        case idle
        case loaded
        case failed(OnePasswordError)
    }

    private(set) var items: [OnePasswordItem] = []
    private(set) var accountID: String?
    private(set) var state: State = .idle
    private(set) var loadedAt: Date?
    /// 가진 목록을 다시 읽다가 실패했을 때 (목록은 그대로 둔다)
    private(set) var refreshError: OnePasswordError?
    private var failedAt: Date?
    private var loadTask: Task<Void, Never>?

    private let settings: IntegrationSettings
    private let cli: OnePasswordCLIRunning
    private let now: () -> Date

    init(settings: IntegrationSettings, cli: OnePasswordCLIRunning = SystemOnePasswordCLI(), now: @escaping () -> Date = Date.init) {
        self.settings = settings
        self.cli = cli
        self.now = now
    }

    /// `op` 가 있는지 (설정 창 안내용)
    var isInstalled: Bool { cli.executablePath(override: settings.onePasswordCLIPath) != nil }

    /// 캐시가 새로우면 그대로. 오래됐으면 가진 목록을 바로 쓰고 뒤에서 다시 읽는다 (실패해도 목록은 남는다). 목록이 없으면 읽고 기다린다.
    func load(force: Bool = false) async {
        let backingOff = failedAt.map { now().timeIntervalSince($0) < Self.failureBackoff } ?? false
        if !force, state == .loaded, let loadedAt {
            guard now().timeIntervalSince(loadedAt) >= Self.ttl, !backingOff, loadTask == nil else { return }
            let task = Task { [weak self] in
                guard let self else { return }
                await self.read()
            }
            loadTask = task
            Task { [weak self] in
                await task.value
                self?.loadTask = nil
            }
            return
        }
        if !force, case .failed = state, backingOff { return }
        if let loadTask { return await loadTask.value }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.read()
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    func invalidate() {
        loadedAt = nil
    }

    private func read() async {
        guard let executable = cli.executablePath(override: settings.onePasswordCLIPath) else {
            state = .failed(.notInstalled)
            return
        }
        do {
            let data = try await cli.run(executable, arguments: ["item", "list", "--format", "json"])
            guard let parsed = OnePasswordItem.parseList(data) else { throw OnePasswordError.unreadable }
            // 계정 UUID 는 앱에서 여는 주소에만 쓴다. 계정이 여럿이면 어느 계정 항목인지 몰라 넣지 않는다.
            let accounts = (try? await cli.run(executable, arguments: ["account", "list", "--format", "json"])).map(OnePasswordAccounts.accountIDs) ?? []
            items = parsed
            accountID = accounts.count == 1 ? accounts[0] : nil
            state = .loaded
            loadedAt = now()
            failedAt = nil
            refreshError = nil
            DebugLog.log("1password: \(parsed.count) items, \(accounts.count) accounts")
        } catch let error as OnePasswordError {
            fail(error)
            DebugLog.log("1password: \(error)")
        } catch {
            fail(.unreadable)
            DebugLog.log("1password: launch failed")
        }
    }

    /// 이미 목록이 있으면 그 목록을 지키고 다시 읽기 실패만 기록한다
    private func fail(_ error: OnePasswordError) {
        failedAt = now()
        if state == .loaded, !items.isEmpty {
            refreshError = error
        } else {
            state = .failed(error)
        }
    }
}
