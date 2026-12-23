import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 런처 열기를 기록하는 가짜 (WorkflowLauncherBridge 의 presenter)
@MainActor
final class FakeLauncherPresenter: WorkflowLauncherPresenting {
    var isVisible = false
    var currentQuery = ""
    private(set) var shownQueries: [String] = []
    private(set) var caretAtStartCount = 0

    func show(source: LauncherController.Invocation, query: String?) {
        isVisible = true
        if let query {
            currentQuery = query
            shownQueries.append(query)
        }
    }

    func hide() {
        isVisible = false
    }

    func placeCaretAtStart() {
        caretAtStartCount += 1
    }

    private(set) var sensitiveSessions = 0
    func markSensitiveSession() {
        sensitiveSessions += 1
    }
}

/// 핫키 'Show Alfred'(action 1, workflows-8)와 앞 앱 이름 변수: 가짜 registrar 로 눌림을 흉내 내고, 런처는 가짜 presenter 로 본다.
@Suite("Workflow hotkey Show Alfred")
@MainActor
final class WorkflowShowLauncherHotkeyTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let registrar = FakeHotkeyRegistrar()
    private let presenter = FakeLauncherPresenter()
    private let bridge = WorkflowLauncherBridge()
    private let controller: WorkflowHotkeyController
    private let workflow: InstalledWorkflow
    private let output: URL
    private var chainRequests: [WorkflowChainRequest] = []

    private static func showHotkey(_ uid: String, keyCode: Int, argument: Int = 3, text: String, leftCursor: Bool = false, focusedApp: Bool = false) -> [String: Any] {
        var object = WorkflowPlist.hotkey(uid, keyCode: keyCode, modifiers: [.command, .option, .control], keyString: "", argument: argument, argumentText: text, action: 1)
        var config = object["config"] as? [String: Any] ?? [:]
        config["leftcursor"] = leftCursor
        config["focusedappvariable"] = focusedApp
        object["config"] = config
        return object
    }

    init() throws {
        let env = try WorkflowTestEnvironment()
        var passWithApp = WorkflowPlist.hotkey("pass", keyCode: 5, modifiers: [.command, .option, .control], keyString: "G", argument: 3, argumentText: "x")
        var passConfig = passWithApp["config"] as? [String: Any] ?? [:]
        passConfig["focusedappvariable"] = true
        passConfig["focusedappvariablename"] = "frontapp"
        passWithApp["config"] = passConfig
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("showlauncher"),
            name: "Show Launcher",
            objects: [
                Self.showHotkey("plain", keyCode: 6, text: "d 사과"),
                Self.showHotkey("left", keyCode: 7, text: "g ", leftCursor: true),
                Self.showHotkey("toKeyword", keyCode: 8, text: "배"),
                Self.showHotkey("toChain", keyCode: 9, text: "귤"),
                Self.showHotkey("clipShow", keyCode: 11, argument: 2, text: "c "),
                Self.showHotkey("clipChain", keyCode: 12, argument: 2, text: ""),
                WorkflowPlist.scriptFilter("sfk", keyword: "frut", script: "echo '{\"items\":[]}'"),
                WorkflowPlist.scriptFilter("bare", keyword: "", script: "echo '{\"items\":[]}'"),
                passWithApp,
                WorkflowPlist.script("save", #"echo "app=${frontapp-unset}:$1" >> "$OUT""#),
            ],
            connections: [
                "toKeyword": [WorkflowPlist.connection("sfk")],
                "toChain": [WorkflowPlist.connection("bare")],
                "clipChain": [WorkflowPlist.connection("bare")],
                "pass": [WorkflowPlist.connection("save")],
            ],
            userConfiguration: [WorkflowPlist.textField("OUT", default: "")]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.SHOWLAUNCHER", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.SHOWLAUNCHER"))
        let output = env.outputFile("show.txt")
        store.setVariable("OUT", value: output.path, for: workflow)
        self.env = env
        self.store = store
        self.workflow = workflow
        self.output = output
        bridge.attach(presenter: presenter, coordinator: nil)
        controller = WorkflowHotkeyController(
            store: store, engine: WorkflowEngine(store: store, bridge: bridge), registrar: registrar,
            frontmostBundleID: { "com.example.editor" }, frontmostAppName: { "Editor" },
            workspaceCenter: NotificationCenter(), bridge: bridge,
            // 클립보드 인자는 가짜 값 (실제 클립보드를 읽지 않는다), 나머지는 실제 해석기 (고정 텍스트)
            resolveArgument: { trigger, frontmost in
                trigger.argumentKind == .clipboard ? "클립값" : await HotkeyArgumentResolver.resolve(trigger, frontmostBundleID: frontmost)
            }
        )
        bridge.chainHandler = { [weak self] request in
            self?.chainRequests.append(request)
            return "» \(request.arg)"
        }
        controller.start()
        store.setEnabled(true, for: workflow)
    }

    deinit {
        env.cleanup()
    }

    private func combo(_ keyCode: Int) -> HotkeyCombo {
        HotkeyCombo(keyCode: keyCode, modifiers: [.command, .option, .control])
    }

    private func press(_ keyCode: Int) async {
        await TestSupport.waitUntil("등록") { self.registrar.combos.contains(self.combo(keyCode)) }
        registrar.press(combo(keyCode))
    }

    @Test func showLauncherHotkeysAreRegistered() async throws {
        await TestSupport.waitUntil("등록") { self.registrar.combos.count == 7 }
        let entry = try #require(controller.plan.entry(id: HotkeyCandidate.id(workflowID: workflow.id, objectUID: "plain")))
        #expect(entry.status == .registered)
    }

    @Test func opensLauncherWithPrefixAndArgument() async {
        await press(6)
        await TestSupport.waitUntil("런처 열기") { !self.presenter.shownQueries.isEmpty }
        #expect(presenter.shownQueries == ["d 사과"])
        #expect(presenter.caretAtStartCount == 0)
        #expect(presenter.sensitiveSessions == 0, "고정 텍스트 인자는 민감하지 않다 (선택·클립보드면 입력 기록에서 뺀다)")
    }

    @Test func leftCursorPlacesCaretAtStart() async {
        await press(7)
        await TestSupport.waitUntil("런처 열기") { !self.presenter.shownQueries.isEmpty }
        #expect(presenter.shownQueries == ["g "])
        #expect(presenter.caretAtStartCount == 1)
    }

    @Test func linkedInputObjectWithKeywordAlsoContinuesAsChain() async throws {
        await press(8)
        await TestSupport.waitUntil("런처 열기") { !self.presenter.shownQueries.isEmpty }
        // 키워드가 있어도 이어지는 입력으로 보낸다 (앞 앱 변수·커서를 잃지 않게). 글자는 처리기(프로바이더)가 정한다.
        let request = try #require(chainRequests.first)
        #expect(request.objectUID == "sfk")
        #expect(request.arg == "배")
        #expect(presenter.shownQueries == ["» 배"])
    }

    @Test func keywordlessInputObjectContinuesThroughChainHandler() async throws {
        await press(9)
        await TestSupport.waitUntil("이어지는 입력") { !self.presenter.shownQueries.isEmpty }
        #expect(presenter.shownQueries == ["» 귤"])
        let request = try #require(chainRequests.first)
        #expect(request.objectUID == "bare")
        #expect(request.arg == "귤")
        #expect(request.workflowID == workflow.id)
    }

    @Test func clipboardArgumentOpensSensitiveLauncherSession() async {
        await press(11)
        await TestSupport.waitUntil("런처 열기") { !self.presenter.shownQueries.isEmpty }
        #expect(presenter.shownQueries.first?.contains("클립값") == true)
        #expect(presenter.sensitiveSessions == 1, "클립보드 인자로 연 창은 입력 기록에서 뺀다")
    }

    @Test func clipboardArgumentMarksContinuedChainSensitive() async throws {
        await press(12)
        await TestSupport.waitUntil("이어지는 입력") { !self.presenter.shownQueries.isEmpty }
        let request = try #require(chainRequests.first)
        #expect(request.arg == "클립값")
        #expect(request.isSensitive, "이어지는 입력의 결과를 실행할 때도 디버그 로그에 원문을 남기지 않게 표식을 잇는다")
        #expect(presenter.sensitiveSessions == 1)
    }

    @Test func focusedAppVariableIsPassedToTheChain() async {
        await press(5)
        await TestSupport.waitUntil(timeout: .seconds(5), "체인") { self.env.lines(of: self.output) == ["app=Editor:x"] }
    }

    @Test func finderSelectionBecomesTabSeparatedPaths() async {
        let trigger = AlfredHotkeyTrigger(argument: 1)
        let value = await HotkeyArgumentResolver.resolve(trigger, frontmostBundleID: HotkeyArgumentResolver.finderBundleID, finderSelection: { ["/tmp/a b.txt", "/tmp/c"] })
        #expect(value == "/tmp/a b.txt\t/tmp/c")
    }
}
