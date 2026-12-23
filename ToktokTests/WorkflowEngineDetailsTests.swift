import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 엔진 세부 (workflows-13 자리 표시자, 14 transient, 15 창 유지 요청, 18 config 덮어쓰기, 22 디버그 기록, 23 Run Script argv·순차 실행).
/// 클립보드는 테스트 전용 이름 붙은 보드, 런처 통로는 따로 만든 것을 쓴다. 스크립트는 실제 bash 로 출력 파일($OUT)에 줄을 남긴다.
@Suite("WorkflowEngine details", .serialized)
@MainActor
final class WorkflowEngineDetailsTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let engine: WorkflowEngine
    private let bridge = WorkflowLauncherBridge()
    private let board: NSPasteboard
    private let workflow: InstalledWorkflow
    private let output: URL
    private let pasteKeystrokes: PasteKeystrokeLog

    /// 자동 붙여넣기의 ⌘V 대신 불린 순간의 보드 글자를 남긴다 (실제 키 입력을 보내지 않는다). 임시 표식이 있으면 " ⟨transient⟩" 를 붙인다.
    final class PasteKeystrokeLog {
        private(set) var boardContents: [String] = []

        func record(_ board: NSPasteboard) {
            let text = board.string(forType: .string) ?? ""
            let isTransient = board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true
            boardContents.append(isTransient ? text + " ⟨transient⟩" : text)
        }
    }

    private static func concurrent(_ object: [String: Any]) -> [String: Any] {
        configured(object, ["concurrently": true])
    }

    /// 객체 설정의 몇 칸을 바꾼다
    private static func configured(_ object: [String: Any], _ values: [String: Any]) -> [String: Any] {
        var object = object
        var config = object["config"] as? [String: Any] ?? [:]
        config.merge(values) { _, new in new }
        object["config"] = config
        return object
    }

    init() throws {
        let env = try WorkflowTestEnvironment()
        var transientClip = WorkflowPlist.clipboard("tclip", text: "비밀 {query}")
        var config = transientClip["config"] as? [String: Any] ?? [:]
        config["transient"] = true
        transientClip["config"] = config
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("details"),
            name: "Details Test",
            objects: [
                WorkflowPlist.keyword("kw", keyword: "det", argument: 1, text: "Details", subtext: ""),
                WorkflowPlist.clipboard("clip", text: "{const:alfred_workflow_name}|{query.uppercase}|{var:x}|{random:7..7}"),
                transientClip,
                WorkflowPlist.script("argc", #"echo "argc=$#:${1-}:${2-}" >> "$OUT""#),
                WorkflowPlist.script("slow", #"echo "start $1" >> "$OUT"; sleep 0.3; echo "end $1" >> "$OUT""#),
                Self.concurrent(WorkflowPlist.script("fast", #"echo "start $1" >> "$OUT"; sleep 0.3; echo "end $1" >> "$OUT""#)),
                WorkflowPlist.clipboard("clipsens", text: "{clipboard}!"),
                WorkflowPlist.script("emit", #"echo '{"alfredworkflow":{"arg":"from-emit","config":{"script":"echo overridden:$1 >> \"$OUT\""},"variables":{"v":"1"}}}'"#),
                WorkflowPlist.script("target", #"echo "original:$1" >> "$OUT""#),
                WorkflowPlist.script("noarg", #"printf '{"alfredworkflow":{"variables":{"w":"2"}}}'"#),
                WorkflowPlist.script("show", #"echo "show:[$1]:${w-}" >> "$OUT""#),
                WorkflowPlist.script("echoboth", #"echo "out:$1"; echo "err:$1" >&2; echo done >> "$OUT""#),
                Self.configured(WorkflowPlist.clipboard("apaste", text: "붙일 {query}"), ["autopaste": true]),
                Self.configured(WorkflowPlist.clipboard("tapaste", text: "임시 {query}"), ["autopaste": true, "transient": true]),
            ],
            connections: [
                "kw": [["destinationuid": "clip", "modifiers": 0, "modifiersubtext": "", "vitoclose": true]],
                "emit": [WorkflowPlist.connection("target")],
                "noarg": [WorkflowPlist.connection("show")],
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.DETAILS", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.DETAILS"))
        store.setEnabled(true, for: workflow)
        let output = env.outputFile()
        store.setVariable("OUT", value: output.path, for: workflow)
        let board = NSPasteboard(name: NSPasteboard.Name("toktok.tests.workflow.\(env.token)"))
        let pasteKeystrokes = PasteKeystrokeLog()
        self.board = board
        self.pasteKeystrokes = pasteKeystrokes
        self.env = env
        self.store = store
        self.workflow = workflow
        self.output = output
        engine = WorkflowEngine(store: store, bridge: bridge, pasteboard: board, sendPasteKeystroke: { pasteKeystrokes.record(board) })
    }

    deinit {
        board.releaseGlobally()
        env.cleanup()
    }

    private var lines: [String] { env.lines(of: output) ?? [] }

    /// 오브젝트 하나만 실행한다 (연결 없이 그 객체로 들어가는 가짜 출발점)
    private func run(_ uid: String, arg: [String], variables: [String: String] = [:]) async throws {
        let object = try #require(workflow.workflow.object(uid: uid))
        var info = workflow.workflow
        info.connections["⟨test⟩"] = [AlfredConnection(destinationUID: object.uid)]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        try await engine.runChain(from: "⟨test⟩", in: patched, arg: arg, variables: variables)
    }

    // MARK: - workflows-13

    @Test func clipboardTextExpandsDynamicPlaceholdersAndModifiers() async throws {
        try await run("clip", arg: ["hello"], variables: ["x": "변수"])
        #expect(board.string(forType: .string) == "Details Test|HELLO|변수|7")
    }

    // MARK: - workflows-14

    @Test func transientCopyIsMarkedSoHistoriesSkipIt() async throws {
        try await run("tclip", arg: ["1234"])
        #expect(board.string(forType: .string) == "비밀 1234")
        #expect(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == true)
        // 톡톡 클립보드 기록 규칙도 TransientType 을 건너뛴다
        let types = (board.types ?? []).map(\.rawValue)
        #expect(ClipboardPolicy.decide(types: types, sourceBundleID: nil, options: ClipboardRecordingOptions()) == .skip(.selfWrite), "자기 쓰기·임시 표식이라 기록하지 않는다")
        #expect(types.contains("org.nspasteboard.TransientType"))

        try await run("clip", arg: ["plain"])
        #expect(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == false, "transient 가 아니면 표식이 없다")
    }

    // MARK: - 자동 붙여넣기 (workflows-13·14, tests-12)

    @Test func autoPasteCopiesToBoardThenSendsPasteKeystroke() async throws {
        try await run("apaste", arg: ["사과"])
        #expect(board.string(forType: .string) == "붙일 사과")
        #expect(pasteKeystrokes.boardContents == ["붙일 사과"], "보드에 쓴 뒤 ⌘V 를 한 번 보낸다")
    }

    @Test func transientAutoPasteKeepsTransientMarkerWhenPasting() async throws {
        try await run("tapaste", arg: ["1234"])
        #expect(pasteKeystrokes.boardContents == ["임시 1234 ⟨transient⟩"], "⌘V 를 보낼 때 보드 내용에 임시 표식이 붙어 있다")
    }

    @Test func copyWithoutAutoPasteSendsNoPasteKeystroke() async throws {
        // 양성 신호: 두 복사가 모두 보드에 닿았다 (`run` 은 체인이 끝날 때까지 기다린다)
        try await run("tclip", arg: ["5678"])
        #expect(board.string(forType: .string) == "비밀 5678")
        try await run("clip", arg: ["plain"])
        #expect(board.string(forType: .string)?.hasPrefix("Details Test|PLAIN|") == true)
        #expect(pasteKeystrokes.boardContents.isEmpty, "자동 붙여넣기가 꺼져 있으면 ⌘V 를 보내지 않는다")
    }

    // MARK: - workflows-15

    @Test func dontCloseConnectionRequestsKeepOpen() throws {
        let item = SearchItem(id: "wf:\(workflow.id):kw:keyword", title: "Details", kind: .other, payload: [
            WorkflowPayload.workflowID: workflow.id,
            WorkflowPayload.objectUID: "kw",
            WorkflowPayload.arg: "x",
            WorkflowPayload.args: WorkflowPayload.encode(["x"]),
            WorkflowPayload.valid: "1",
        ])
        try engine.run(item: item, modifiers: [])
        #expect(bridge.consumeKeepOpenRequest(), "vitoclose 연결이면 창 유지를 요청한다")
        #expect(!bridge.consumeKeepOpenRequest(), "한 번만")
    }

    // MARK: - workflows-23

    @Test func runScriptPassesArrayArgumentAsSeparateArgv() async throws {
        try await run("argc", arg: ["a b", "c"])
        try await run("argc", arg: ["solo"])
        #expect(lines == ["argc=2:a b:c", "argc=1:solo:"])
    }

    @Test func runScriptIsSequentialByDefault() async throws {
        async let first: Void = run("slow", arg: ["1"])
        async let second: Void = run("slow", arg: ["2"])
        _ = try await (first, second)
        let order = lines
        #expect(order.count == 4)
        // 앞 실행이 끝난 뒤에 다음이 시작한다 (어느 쪽이 먼저든)
        #expect(order[0].hasPrefix("start") && order[1].hasPrefix("end") && order[2].hasPrefix("start") && order[3].hasPrefix("end"))
        #expect(order[0].dropFirst(6) == order[1].dropFirst(4))
    }

    @Test func concurrentRunScriptOverlaps() async throws {
        async let first: Void = run("fast", arg: ["1"])
        async let second: Void = run("fast", arg: ["2"])
        _ = try await (first, second)
        let order = lines
        #expect(order.count == 4)
        #expect(order.prefix(2).allSatisfy { $0.hasPrefix("start") }, "concurrently 면 앞 실행을 기다리지 않는다: \(order)")
    }

    @Test func clipboardPlaceholderMakesOutputSensitiveInDebugLog() async throws {
        let log = WorkflowDebugLog.shared
        log.setEnabled(true, for: workflow.id)
        defer {
            log.clear(workflowID: workflow.id)
            log.setEnabled(false, for: workflow.id)
        }
        board.clearContents()
        board.setString("비밀번호123", forType: .string)
        try await run("clipsens", arg: ["q"])
        #expect(board.string(forType: .string) == "비밀번호123!")
        let entries = log.entries(for: workflow.id, level: .all)
        #expect(!entries.contains { $0.message.contains("비밀번호") }, "클립보드 치환 값은 디버그 로그에 원문을 남기지 않는다")
        #expect(entries.contains { $0.kind == .output && $0.objectUID == "clipsens" })
    }

    @Test func clipboardPlaceholderReadsOriginalWhileSnippetRestoreIsPending() async throws {
        // 스니펫 붙여넣기가 보드에 잠깐 쓴 내용 대신 복원될 원래 내용을 읽는다 (이름 붙은 보드와 그 보드의 스케줄러)
        let restore = ClipboardRestoreScheduler(pasteboard: board, delay: .seconds(30))
        defer { restore.cancelPending() }
        let engine = WorkflowEngine(store: store, bridge: bridge, pasteboard: board, clipboardRestore: restore)
        board.clearContents()
        board.setString("원래내용", forType: .string)
        let snapshot = restore.beginTemporaryWrite()
        board.clearContents()
        board.setString("임시스니펫", forType: .string)
        restore.scheduleRestore(snapshot, changeCount: board.changeCount, afterRestore: {})
        #expect(restore.hasPendingRestore)
        var info = workflow.workflow
        info.connections["⟨test⟩"] = [AlfredConnection(destinationUID: "clipsens")]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        try await engine.runChain(from: "⟨test⟩", in: patched, arg: ["q"], variables: [:])
        #expect(board.string(forType: .string) == "원래내용!", "복원을 기다리는 동안 {clipboard} 는 원래 내용")
        #expect(WorkflowEngine.clipboardText(at: 0, pasteboard: board) == "원래내용!", "스케줄러가 없으면 보드를 그대로 읽는다")
    }

    // MARK: - workflows-18

    @Test func scriptOutputConfigOverridesNextObjectForThatRunOnly() async throws {
        try await run("emit", arg: ["q"])
        try await run("target", arg: ["direct"])
        #expect(lines == ["overridden:from-emit", "original:direct"])
    }

    @Test func scriptOutputWithoutArgClearsQuery() async throws {
        try await run("noarg", arg: ["keep?"])
        #expect(lines == ["show:[]:2"])
    }

    // MARK: - workflows-22

    @Test func debugLogRecordsObjectsWhenEnabledAndRedactsSensitiveInput() async throws {
        let log = WorkflowDebugLog.shared
        log.setEnabled(true, for: workflow.id)
        defer {
            log.clear(workflowID: workflow.id)
            log.setEnabled(false, for: workflow.id)
        }
        try await run("argc", arg: ["보임"])
        let entries = log.entries(for: workflow.id, level: .all)
        #expect(entries.contains { $0.kind == .input && $0.message.contains("보임") && $0.objectUID == "argc" })
        #expect(entries.contains { $0.kind == .info && $0.message.hasPrefix("exit 0") })
        #expect(!log.entries(for: workflow.id, level: .interesting).contains { $0.level == .all })

        log.clear(workflowID: workflow.id)
        var info = workflow.workflow
        info.connections["hk"] = [AlfredConnection(destinationUID: "argc")]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        engine.runHotkey(objectUID: "hk", in: patched, arg: "암호1234", isSensitive: true)
        await TestSupport.waitUntil("핫키 체인") { self.lines.count == 2 }
        // 스크립트가 파일을 쓴 뒤에도 엔진은 종료 결과·출력 줄을 더 남긴다: 그 객체의 마지막 줄까지 기다린 뒤 없는 것을 확인한다
        await waitForOutputLog(of: "argc", "핫키 체인의 디버그 로그")
        let hotkeyEntries = log.entries(for: workflow.id, level: .all)
        #expect(!hotkeyEntries.contains { $0.message.contains("암호1234") }, "클립보드·선택 텍스트 인자는 원문을 남기지 않는다")
        #expect(hotkeyEntries.contains { $0.kind == .input && $0.message.contains("6자") })
    }

    @Test func sensitiveRunRedactsScriptStdoutAndStderr() async throws {
        let log = WorkflowDebugLog.shared
        log.setEnabled(true, for: workflow.id)
        defer {
            log.clear(workflowID: workflow.id)
            log.setEnabled(false, for: workflow.id)
        }
        var info = workflow.workflow
        info.connections["hk"] = [AlfredConnection(destinationUID: "echoboth")]
        let patched = InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
        engine.runHotkey(objectUID: "hk", in: patched, arg: "토큰9876", isSensitive: true)
        await TestSupport.waitUntil("스크립트") { self.lines == ["done"] }
        // 스크립트가 파일을 쓴 직후가 아니라 끝난 뒤에 엔진이 stdout·stderr 를 로그에 남긴다: 그 로그까지 기다린다
        await TestSupport.waitUntil("디버그 로그") {
            let recorded = log.entries(for: self.workflow.id, level: .all)
            return recorded.contains { $0.kind == .stdout } && recorded.contains { $0.kind == .stderr }
        }
        let entries = log.entries(for: workflow.id, level: .all)
        #expect(!entries.contains { $0.message.contains("토큰9876") }, "민감한 흐름의 stdout·stderr 는 길이만 남긴다")
        #expect(entries.contains { $0.kind == .stdout && $0.message.contains("내용 숨김") })
        #expect(entries.contains { $0.kind == .stderr && $0.message.contains("내용 숨김") })
    }

    @Test func launcherRunKeepsSensitiveMarkFromPayload() async throws {
        let log = WorkflowDebugLog.shared
        log.setEnabled(true, for: workflow.id)
        defer {
            log.clear(workflowID: workflow.id)
            log.setEnabled(false, for: workflow.id)
        }
        func item(_ arg: String, sensitive: Bool) -> SearchItem {
            var payload = [WorkflowPayload.workflowID: workflow.id, WorkflowPayload.objectUID: "kw", WorkflowPayload.arg: arg]
            if sensitive { payload[WorkflowPayload.sensitive] = "1" }
            return SearchItem(id: "wf:test:\(arg)", title: arg, kind: .other, payload: payload)
        }
        // 런처를 거쳐 다시 실행한 결과(클립보드·선택 텍스트로 시작한 흐름)는 payload 의 표식으로 민감함을 잇는다
        board.clearContents()
        try engine.run(item: item("숨길값77", sensitive: true), modifiers: [])
        await TestSupport.waitUntil("클립보드 출력") { self.board.string(forType: .string)?.contains("숨길값77") == true }
        // 보드에 쓴 뒤에 남는 출력 줄까지 기다린 뒤 원문이 없는지 본다
        await waitForOutputLog(of: "clip", "민감한 실행의 디버그 로그")
        #expect(!log.entries(for: workflow.id, level: .all).contains { $0.message.contains("숨길값77") })

        log.clear(workflowID: workflow.id)
        board.clearContents()
        try engine.run(item: item("보일값55", sensitive: false), modifiers: [])
        await TestSupport.waitUntil("클립보드 출력") { self.board.string(forType: .string)?.contains("보일값55") == true }
        await waitForOutputLog(of: "clip", "평소 실행의 디버그 로그")
        #expect(log.entries(for: workflow.id, level: .all).contains { $0.message.contains("보일값55") }, "표식이 없으면 그대로 남긴다 (대조)")
    }

    @Test func debugLogIsSilentWhenDisabled() async throws {
        WorkflowDebugLog.shared.clear(workflowID: workflow.id)
        try await run("argc", arg: ["x"])
        #expect(lines == ["argc=1:x:"], "양성 신호: 체인은 끝까지 돌았다 (`run` 은 끝날 때까지 기다린다)")
        #expect(WorkflowDebugLog.shared.entries(for: workflow.id, level: .all).isEmpty)
    }

    /// 객체 하나의 디버그 기록이 끝날 때까지 기다린다. 엔진은 객체가 끝난 뒤 출력 줄(.output)을 마지막으로 남기므로(가지·시간 줄은 같은 차례에),
    /// 그 줄이 보이면 그 객체의 줄은 다 들어왔다. 백그라운드 체인(핫키·런처 실행)의 부수 효과(출력 파일·보드)는 로그보다 먼저 보이므로,
    /// 로그에 무엇이 없는지 확인하기 전에 이것을 기다린다.
    private func waitForOutputLog(of objectUID: String, _ description: String) async {
        let workflowID = workflow.id
        await TestSupport.waitUntil(timeout: .seconds(5), description) {
            WorkflowDebugLog.shared.entries(for: workflowID, level: .all).contains { $0.kind == .output && $0.objectUID == objectUID }
        }
    }
}
