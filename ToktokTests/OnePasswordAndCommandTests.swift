import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// `op` 대신: 정해 둔 JSON 을 돌려주고 부른 인자를 적는다 (비밀 값이 없는 합성 목록)
final class FakeOnePasswordCLI: OnePasswordCLIRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    let path: String?
    let items: String
    let accounts: String
    private var _failure: OnePasswordError?
    var failure: OnePasswordError? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    init(path: String? = "/opt/homebrew/bin/op", items: String = "[]", accounts: String = "[]", failure: OnePasswordError? = nil) {
        self.path = path
        self.items = items
        self.accounts = accounts
        self._failure = failure
    }

    var calls: [[String]] { lock.withLock { _calls } }

    func executablePath(override: String) -> String? { path }

    func run(_ executable: String, arguments: [String]) async throws -> Data {
        lock.withLock { _calls.append(arguments) }
        if let failure { throw failure }
        return Data((arguments.first == "account" ? accounts : items).utf8)
    }
}

@Suite("1Password (features-16)")
@MainActor
struct OnePasswordProviderTests {
    static let items = """
    [{"id":"i1","title":"GitHub","category":"LOGIN","vault":{"id":"v1","name":"개인"},"urls":[{"primary":true,"href":"https://github.com"}]},
     {"id":"i2","title":"공유기","category":"WIRELESS_ROUTER","vault":{"id":"v1","name":"개인"}}]
    """

    private func make(_ cli: FakeOnePasswordCLI) -> (OnePasswordProvider, OnePasswordStore) {
        let settings = makeIntegrationSettings()
        let store = OnePasswordStore(settings: settings, cli: cli)
        return (OnePasswordProvider(settings: settings, store: store), store)
    }

    private func search(_ provider: OnePasswordProvider, _ text: String) async -> [SearchItem] {
        await provider.search(QueryParser.parse(text, keywords: provider.keywords), limit: 20)
    }

    @Test func listsItemsWithWebsiteAndAppActions() async throws {
        let cli = FakeOnePasswordCLI(items: Self.items, accounts: #"[{"account_uuid":"ACC"}]"#)
        let (provider, _) = make(cli)
        let items = await search(provider, "1p git")
        #expect(items.map(\.id) == ["1password:i1"])
        let github = items[0]
        #expect(github.subtitle == "로그인 · 개인 · github.com")
        #expect(github.payload[OnePasswordPayload.website] == "https://github.com")
        #expect(github.payload[OnePasswordPayload.appURL] == "onepassword://view-item/?a=ACC&v=v1&i=i1")
        #expect(github.payload[ActionRegistry.defaultActionPayloadKey] == OpenOnePasswordWebsiteAction.actionID)

        let router = try #require(await search(provider, "1p 공유").first)
        #expect(router.payload[ActionRegistry.defaultActionPayloadKey] == OpenInOnePasswordAction.actionID)
        #expect(router.payload[OnePasswordPayload.website] == nil)

        // 목록만 읽는다 (항목 값을 읽는 명령은 부르지 않는다), 두 번째 검색은 캐시
        #expect(cli.calls == [["item", "list", "--format", "json"], ["account", "list", "--format", "json"]])
    }

    @Test func bareKeywordListsAllPlusRefresh() async {
        let (provider, _) = make(FakeOnePasswordCLI(items: Self.items))
        let items = await search(provider, "1p")
        #expect(items.map(\.id) == ["1password:i1", "1password:i2", "1password:refresh"])
        #expect(await search(provider, "1p zzz").map(\.id) == ["1password:none"])
    }

    @Test(arguments: [
        (OnePasswordError.notSignedIn, "1Password CLI 에 로그인되어 있지 않습니다"),
        (OnePasswordError.failed(exitCode: 1), "1Password CLI 가 실패했습니다 (종료 코드 1)"),
    ])
    func failuresShowHint(error: OnePasswordError, title: String) async {
        let (provider, store) = make(FakeOnePasswordCLI(failure: error))
        let items = await search(provider, "1p git")
        #expect(items.map(\.id) == ["1password:hint"])
        #expect(items[0].title == title)
        #expect(store.state == .failed(error))
    }

    /// 실패한 뒤 잠깐은 키 입력마다 op 를 다시 부르지 않는다 (잠긴 1Password 가 잠금 해제를 거듭 묻지 않게)
    @Test func failureBacksOffBeforeRetrying() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let cli = FakeOnePasswordCLI(failure: .notSignedIn)
        let store = OnePasswordStore(settings: makeIntegrationSettings(), cli: cli, now: { clock.now })
        await store.load()
        await store.load()
        #expect(cli.calls.count == 1)
        clock.now = clock.now.addingTimeInterval(OnePasswordStore.failureBackoff + 1)
        await store.load()
        #expect(cli.calls.count == 2)
        await store.load(force: true)
        #expect(cli.calls.count == 3)
    }

    /// 10분 지난 목록은 바로 보이고 뒤에서 다시 읽는다. 다시 읽기가 실패해도 목록은 남고 '다시 읽기' 줄에만 알린다.
    @Test func staleCacheShowsListAndKeepsItOnRefreshFailure() async throws {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let cli = FakeOnePasswordCLI(items: Self.items)
        let settings = makeIntegrationSettings()
        let store = OnePasswordStore(settings: settings, cli: cli, now: { clock.now })
        let provider = OnePasswordProvider(settings: settings, store: store)
        #expect(await provider.search(QueryParser.parse("1p git", keywords: provider.keywords), limit: 10).map(\.id) == ["1password:i1"])
        let firstCalls = cli.calls.count
        clock.now = clock.now.addingTimeInterval(OnePasswordStore.ttl + 1)
        cli.failure = .notSignedIn
        // 오래된 목록으로 바로 (기다리지 않는다)
        #expect(await provider.search(QueryParser.parse("1p git", keywords: provider.keywords), limit: 10).map(\.id) == ["1password:i1"])
        await TestSupport.waitUntil(timeout: .seconds(10), "뒤에서 다시 읽기 실패") { store.refreshError != nil }
        #expect(cli.calls.count > firstCalls)
        #expect(store.state == .loaded)
        #expect(store.refreshError == .notSignedIn)
        #expect(await provider.search(QueryParser.parse("1p git", keywords: provider.keywords), limit: 10).map(\.id) == ["1password:i1"])
        let refresh = await provider.search(QueryParser.parse("1p", keywords: provider.keywords), limit: 10).last
        #expect(refresh?.subtitle?.contains("다시 읽기 실패") == true)
    }

    @Test func missingCLIShowsInstallHint() async {
        let cli = FakeOnePasswordCLI(path: nil)
        let (provider, store) = make(cli)
        let items = await search(provider, "1p")
        #expect(items.first?.title == "1Password CLI(op)가 없습니다")
        #expect(!store.isInstalled)
        #expect(cli.calls.isEmpty)
    }

    @Test func actionsOpenWebsiteOrApp() async throws {
        let opener = FakeURLOpener()
        let item = SearchItem(id: "1password:i1", title: "GitHub", kind: .command, payload: [
            OnePasswordPayload.website: "https://github.com", OnePasswordPayload.appURL: "onepassword://view-item/?v=v1&i=i1",
        ])
        try await OpenOnePasswordWebsiteAction(opener: opener).perform(item)
        try await OpenInOnePasswordAction(opener: opener).perform(item)
        #expect(opener.opened.map(\.url.absoluteString) == ["https://github.com", "onepassword://view-item/?v=v1&i=i1"])
        // ⌘↩ 는 1Password 앱 (파일·연락처의 ⌘↩ 액션은 이 항목을 처리하지 못한다)
        let registry = ActionRegistry.makeDefault()
        #expect(registry.triggeredAction(for: item, trigger: .command_)?.id == OpenInOnePasswordAction.actionID)
    }
}

// MARK: - 사용자 정의 명령

final class FakeCommandRunner: CustomCommandScriptRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _runs: [(keyword: String, query: String, timeout: TimeInterval)] = []
    let result: ScriptRunResult

    init(stdout: String = "", stderr: String = "", exitCode: Int32 = 0, timedOut: Bool = false) {
        result = ScriptRunResult(stdout: stdout, stderr: stderr, exitCode: exitCode, timedOut: timedOut, duration: 0.01)
    }

    var runs: [(keyword: String, query: String, timeout: TimeInterval)] { lock.withLock { _runs } }

    func run(_ command: CustomCommand, query: String, timeout: TimeInterval) async throws -> ScriptRunResult {
        lock.withLock { _runs.append((command.keyword, query, timeout)) }
        return result
    }
}

@MainActor
final class FakeCommandOutput: CustomCommandOutputHandling {
    var largeType: [String] = []
    var notifications: [(String, String)] = []
    var copied: [String] = []
    func showLargeType(_ text: String) { largeType.append(text) }
    func notify(title: String, body: String) { notifications.append((title, body)) }
    func copy(_ text: String) { copied.append(text) }
}

@Suite("사용자 정의 명령 (F-55)")
@MainActor
struct CustomCommandTests {
    @Test func providerListsEnabledCommandsForKeyword() async {
        let settings = makeIntegrationSettings()
        let upper = CustomCommand(keyword: "Up", title: "대문자", script: "echo \"{query}\" | tr a-z A-Z")
        settings.customCommands = [upper, CustomCommand(keyword: "off", isEnabled: false), CustomCommand(keyword: "bad key")]
        let provider = CustomCommandProvider(settings: settings)
        #expect(provider.keywords == ["up"])
        let items = await provider.search(QueryParser.parse("up hello", keywords: provider.keywords), limit: 10)
        #expect(items.map(\.id) == ["customCommand:" + upper.id.uuidString])
        #expect(items[0].title == "대문자")
        #expect(items[0].subtitle == "“hello” 로 실행 · zsh · 출력: 큰 글자")
        #expect(items[0].payload[CustomCommandPayload.query] == "hello")
        #expect(await provider.search(QueryParser.parse("off", keywords: ["off"]), limit: 10).isEmpty)
    }

    @Test(arguments: [CustomCommand.Output.largeType, .notification, .clipboard, .none])
    func outputGoesWhereConfigured(output: CustomCommand.Output) async throws {
        let runner = FakeCommandRunner(stdout: "HELLO\n")
        let sink = FakeCommandOutput()
        let executor = CustomCommandExecutor(runner: runner, output: sink, timeout: { 7 })
        try await executor.execute(CustomCommand(keyword: "up", title: "대문자", output: output), query: "hello")
        #expect(runner.runs.map(\.query) == ["hello"])
        #expect(runner.runs.map(\.timeout) == [7])
        #expect(sink.largeType == (output == .largeType ? ["HELLO"] : []))
        #expect(sink.notifications.map(\.1) == (output == .notification ? ["HELLO"] : []))
        #expect(sink.notifications.map(\.0) == (output == .notification ? ["대문자"] : []))
        #expect(sink.copied == (output == .clipboard ? ["HELLO"] : []))
    }

    @Test func failuresThrow() async {
        let sink = FakeCommandOutput()
        let failing = CustomCommandExecutor(runner: FakeCommandRunner(stderr: "boom\nmore", exitCode: 2), output: sink, timeout: { 5 })
        await #expect(throws: ActionError.self) { try await failing.execute(CustomCommand(keyword: "x"), query: "") }
        let slow = CustomCommandExecutor(runner: FakeCommandRunner(timedOut: true), output: sink, timeout: { 5 })
        await #expect(throws: ActionError.self) { try await slow.execute(CustomCommand(keyword: "x"), query: "") }
        let empty = CustomCommandExecutor(runner: FakeCommandRunner(stdout: "  \n"), output: sink, timeout: { 5 })
        await #expect(throws: ActionError.self) { try await empty.execute(CustomCommand(keyword: "x", output: .clipboard), query: "") }
        // 큰 글자는 빈 출력이면 조용히 끝난다
        await #expect(throws: Never.self) { try await empty.execute(CustomCommand(keyword: "x", output: .largeType), query: "") }
        #expect(sink.largeType.isEmpty && sink.copied.isEmpty)
    }

    /// 클립보드 출력은 자르지 않는다 (큰 글자만 4000자로)
    @Test func clipboardGetsFullOutput() async throws {
        let long = String(repeating: "가", count: 5000)
        let sink = FakeCommandOutput()
        let executor = CustomCommandExecutor(runner: FakeCommandRunner(stdout: long + "\n"), output: sink, timeout: { 5 })
        try await executor.execute(CustomCommand(keyword: "x", output: .clipboard), query: "")
        try await executor.execute(CustomCommand(keyword: "x", output: .largeType), query: "")
        #expect(sink.copied == [long])
        #expect(sink.largeType.first?.hasSuffix("…") == true)
    }

    /// 실제 zsh: 출력이 상한을 넘으면 head 가 끊고(SIGPIPE 141) 잘렸다고 알린다. 본문의 exit 코드는 그대로 넘어온다.
    @Test func realRunnerCapsOutputAndKeepsExitCode() async throws {
        let flood = try await WorkflowCustomCommandRunner().run(CustomCommand(keyword: "y", script: "yes"), query: "", timeout: 10)
        #expect(flood.exitCode == CustomCommandExecutor.truncatedExitCode)
        #expect(flood.stdout.utf8.count <= CustomCommandExecutor.maxOutputBytes)
        let executor = CustomCommandExecutor(runner: FakeCommandRunner(stdout: "y", exitCode: 141), output: FakeCommandOutput(), timeout: { 5 })
        await #expect(throws: ActionError.self) { try await executor.execute(CustomCommand(keyword: "y", output: .clipboard), query: "") }
        let exitThree = try await WorkflowCustomCommandRunner().run(CustomCommand(keyword: "e", script: "echo hi; exit 3"), query: "", timeout: 10)
        #expect(exitThree.exitCode == 3)
        #expect(exitThree.stdout == "hi\n")
    }

    /// 출력 상한 감싸기가 본문 안의 사용자 파이프를 바꾸지 않는다: 앞쪽 명령이 실패하거나 SIGPIPE 를 받아도 마지막 명령의 종료 코드 그대로
    @Test(arguments: [CustomCommand.Language.zsh, .bash])
    func realRunnerLeavesPipesInsideTheScriptAlone(language: CustomCommand.Language) async throws {
        let grepMiss = try await WorkflowCustomCommandRunner().run(
            CustomCommand(keyword: "g", language: language, script: "echo a | grep zzz | wc -l"), query: "", timeout: 10)
        #expect(grepMiss.exitCode == 0)
        #expect(grepMiss.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        let earlyHead = try await WorkflowCustomCommandRunner().run(
            CustomCommand(keyword: "h", language: language, script: "yes | head -1"), query: "", timeout: 10)
        #expect(earlyHead.exitCode == 0, "생산자가 SIGPIPE 를 받아도 '출력 초과'(141)로 보이지 않는다")
        #expect(earlyHead.stdout == "y\n")
        let lastFails = try await WorkflowCustomCommandRunner().run(
            CustomCommand(keyword: "f", language: language, script: "echo a | grep zzz"), query: "", timeout: 10)
        #expect(lastFails.exitCode == 1, "마지막 명령의 실패는 그대로 전한다")
        let flood = try await WorkflowCustomCommandRunner().run(CustomCommand(keyword: "y", language: language, script: "yes"), query: "", timeout: 10)
        #expect(flood.exitCode == CustomCommandExecutor.truncatedExitCode)
    }

    @Test func reservedKeywordsAreNotRegistered() {
        let settings = makeIntegrationSettings()
        settings.customCommands = [CustomCommand(keyword: "find"), CustomCommand(keyword: "in"), CustomCommand(keyword: "ok")]
        #expect(CustomCommandProvider(settings: settings).keywords == ["ok"])
    }

    /// 실제 zsh 로 `{query}` 치환과 `$1` 이 함께 들어가는지 (홈 폴더에서 echo 만 돈다)
    @Test func realRunnerSubstitutesQueryAndArgv() async throws {
        let command = CustomCommand(keyword: "echo", script: #"echo "[$1] {query}""#)
        let result = try await WorkflowCustomCommandRunner().run(command, query: #"a "b" $HOME"#, timeout: 10)
        #expect(result.exitCode == 0)
        #expect(CustomCommand.outputText(result.stdout) == #"[a "b" $HOME] a "b" $HOME"#)
    }

    @Test func actionFindsCommandBySavedID() async throws {
        let settings = makeIntegrationSettings()
        let command = CustomCommand(keyword: "up", output: .clipboard)
        settings.customCommands = [command]
        let sink = FakeCommandOutput()
        let action = RunCustomCommandAction(settings: settings, executor: CustomCommandExecutor(runner: FakeCommandRunner(stdout: "ok"), output: sink, timeout: { 3 }))
        let item = SearchItem(id: "c", title: "up", kind: .command, payload: [CustomCommandPayload.id: command.id.uuidString, CustomCommandPayload.query: "q"])
        #expect(action.canHandle(item))
        try await action.perform(item)
        #expect(sink.copied == ["ok"])
        settings.customCommands = []
        await #expect(throws: ActionError.self) { try await action.perform(item) }
    }
}
