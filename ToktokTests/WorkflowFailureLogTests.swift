import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// `WorkflowFailure` 의 로그 글과 알림 글 (순수 함수). 빌드 설정과 상관없이 보려고 `keepsText` 를 넣어 준다.
@Suite("WorkflowFailure")
struct WorkflowFailureTests {
    @Test func invalidURLLogHidesAddressRegardlessOfBuild() {
        let address = "https://example.com/?q=비밀 값"
        let failure = WorkflowFailure.invalidURL(address)
        #expect(failure.userMessage == "URL 이 아닙니다: \(address)")
        #expect(failure.localizedDescription == "URL 이 아닙니다: \(address)", "알림 글은 원문 그대로")

        let releaseLine = failure.logMessage(keepsText: false)
        #expect(releaseLine == "URL 이 아닙니다: \(DebugLog.describe(sensitive: address, keepsText: false))")
        #expect(!releaseLine.contains("비밀") && !releaseLine.contains("example.com"), "Release 는 주소 대신 길이와 글자 종류만")
        #expect(failure.logMessage(keepsText: true).contains(address), "Debug 빌드는 민감하지 않은 실행의 원문을 남긴다 (대조)")

        let sensitive = failure.markingSensitive()
        #expect(sensitive.logMessage(keepsText: true) == "URL 이 아닙니다: <\(address.count) chars, sensitive>", "민감한 실행은 빌드와 상관없이 길이만")
        #expect(sensitive.userMessage == failure.userMessage, "표식을 붙여도 알림 글은 그대로")
    }

    @Test func scriptFailureHidesStderrOnlyForSensitiveRuns() {
        let failure = WorkflowFailure.script(exitCode: 1, firstErrorLine: "token=sk-test-123")
        #expect(failure.userMessage == "스크립트 오류 (exit 1): token=sk-test-123")
        #expect(failure.logMessage(keepsText: false) == "스크립트 오류 (exit 1): token=sk-test-123", "민감하지 않은 실행의 stderr 는 scriptExitLog 처럼 남긴다")
        #expect(failure.markingSensitive().logMessage(keepsText: true) == "스크립트 오류 (exit 1): <17 chars, sensitive>")

        let bare = WorkflowFailure.appleScript(exitCode: 2, firstErrorLine: "").markingSensitive()
        #expect(bare.logMessage(keepsText: true) == "AppleScript 오류: exit 2", "바깥 글이 없으면 고정 문구 그대로")
        #expect(WorkflowFailure.appleScript(exitCode: 2, firstErrorLine: "비밀").markingSensitive().logMessage(keepsText: true) == "AppleScript 오류: <2 chars, sensitive>")
    }

    @Test func otherErrorsAreLoggedAsUserText() {
        let message = "계산할 수 없습니다: 비밀값"
        let error = ActionError.failed(message)
        #expect(WorkflowFailure.logLine(for: error, keepsText: false) == DebugLog.describe(sensitive: message, keepsText: false))
        #expect(WorkflowFailure.marking(error, sensitive: false) is ActionError, "민감하지 않은 실행의 오류는 그대로 둔다")
        #expect(WorkflowFailure.debuggerLine(for: error) == message, "민감하지 않으면 디버거는 원문")

        let marked = WorkflowFailure.marking(error, sensitive: true)
        #expect(marked.localizedDescription == message, "알림 글은 원문 그대로")
        #expect(WorkflowFailure.logLine(for: marked, keepsText: true) == "<\(message.count) chars, sensitive>")
        #expect(WorkflowFailure.debuggerLine(for: marked) == "<\(message.count) chars, sensitive>", "민감하면 디버거도 길이만")
    }
}

/// 체인 실패의 로그 줄과 알림 (findings #3·#4·#6): 민감한 실행(클립보드·선택 텍스트로 시작했거나 `{clipboard}` 를 치환한 체인)이 실패하면
/// 로그 파일에 남길 줄에는 비밀값이 없고, 사용자에게 보이는 알림에는 원문이 그대로 있다. 런처 실행·핫키·External Trigger URL 세 시작점을 다 본다.
/// 로그 줄은 엔진에 넣은 기록 클로저(`logFailure`)로, 알림은 가짜 알림으로 받는다 (실제 toktok.log·알림 센터에 닿지 않는다).
/// 보드는 테스트 전용 이름 붙은 보드, 스크립트는 실제 bash 로 입력을 stderr 에 되울리고 exit 1 로 끝난다.
@Suite("Workflow failure log", .serialized)
@MainActor
final class WorkflowFailureLogTests {
    /// 엔진이 남긴 실패 로그 줄과 알림
    @MainActor
    final class FailureRecorder {
        var logLines: [String] = []
        var notifications: [(title: String, body: String)] = []
    }

    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let engine: WorkflowEngine
    private let board: NSPasteboard
    private let workflow: InstalledWorkflow
    private let recorder: FailureRecorder

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("failure-log"),
            name: "Failure Log Test",
            objects: [
                WorkflowPlist.keyword("kw", keyword: "flog", argument: 1, text: "Failure log", subtext: ""),
                WorkflowPlist.object("ext", "alfred.workflow.trigger.external", ["triggerid": "incoming", "availableviaurlhandler": true]),
                // 입력을 stderr 로 되울리고 실패한다 (stdout 이 비어 있어야 엔진이 오류로 본다)
                WorkflowPlist.script("echofail", #"echo "err:$1" >&2; exit 1"#),
                // 클립보드를 읽어 인자로 넘긴다 → 그 뒤의 값은 민감하다 (체인 가운데서 민감해진다)
                WorkflowPlist.argument("fromclip", argument: "{clipboard}", variables: [:]),
                // 이 객체 안에서 {clipboard} 를 치환한 뒤 계산에 실패한다 (WorkflowFailure 가 아닌 오류)
                WorkflowPlist.object("calcclip", "alfred.workflow.utility.expression", ["expression": "{clipboard} * * ("]),
            ],
            connections: [
                "kw": [WorkflowPlist.connection("echofail")],
                "ext": [WorkflowPlist.connection("fromclip")],
                "fromclip": [WorkflowPlist.connection("echofail")],
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.FAILURELOG", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.FAILURELOG"))
        store.setEnabled(true, for: workflow)
        let board = ClipboardFixture.makePasteboard()
        let recorder = FailureRecorder()
        self.env = env
        self.store = store
        self.workflow = workflow
        self.board = board
        self.recorder = recorder
        engine = WorkflowEngine(
            store: store, bridge: WorkflowLauncherBridge(), pasteboard: board, system: FakeWorkflowSystemActions(),
            notify: { title, body in recorder.notifications.append((title, body)) },
            sendPasteKeystroke: {},
            logFailure: { line in recorder.logLines.append(line) }
        )
    }

    deinit {
        board.releaseGlobally()
        env.cleanup()
    }

    /// `start` 객체로 들어가는 가짜 핫키 출발점(⟨hk⟩)을 단 워크플로
    private func hotkeyStart(to start: String) -> InstalledWorkflow {
        var info = workflow.workflow
        info.connections["⟨hk⟩"] = [AlfredConnection(destinationUID: start)]
        return InstalledWorkflow(id: workflow.id, folder: workflow.folder, source: workflow.source, workflow: info, iconPath: nil)
    }

    private func putOnBoard(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }

    /// 백그라운드 체인이 실패를 알릴 때까지 기다린 뒤 (로그 줄, 알림 본문). 엔진은 로그를 먼저 남기고 알린다.
    private func waitForFailure(_ description: String) async throws -> (log: String, body: String) {
        await TestSupport.waitUntil(timeout: .seconds(5), description) { self.recorder.notifications.count == 1 }
        #expect(recorder.logLines.count == 1, "실패 하나에 로그 한 줄")
        let notification = try #require(recorder.notifications.first)
        #expect(notification.title == "워크플로 오류 · Failure Log Test")
        let line = try #require(recorder.logLines.first)
        return (line, notification.body)
    }

    /// 민감한 stderr 첫 줄("err:<입력>")의 로그 표기
    private static func hiddenStderr(echoing input: String) -> String {
        WorkflowFailure.sensitiveLength("err:" + input)
    }

    // MARK: - 민감하게 시작한 체인

    @Test func sensitiveHotkeyFailureHidesStderrInLogButNotInNotification() async throws {
        let secret = "암호1234"
        engine.runHotkey(objectUID: "⟨hk⟩", in: hotkeyStart(to: "echofail"), arg: secret, isSensitive: true)

        let failure = try await waitForFailure("핫키 체인 실패")
        let hidden = Self.hiddenStderr(echoing: secret)
        #expect(hidden == "<10 chars, sensitive>")
        #expect(!failure.log.contains(secret), "민감한 실행의 stderr 는 로그에 남지 않는다")
        #expect(failure.log == "workflow Failure Log Test hotkey failed: 스크립트 오류 (exit 1): " + hidden)
        #expect(failure.body == "스크립트 오류 (exit 1): err:" + secret, "알림에는 원문 그대로")
    }

    @Test func plainHotkeyFailureKeepsStderrInLog() async throws {
        engine.runHotkey(objectUID: "⟨hk⟩", in: hotkeyStart(to: "echofail"), arg: "보통값", isSensitive: false)

        let failure = try await waitForFailure("핫키 체인 실패")
        #expect(failure.log == "workflow Failure Log Test hotkey failed: 스크립트 오류 (exit 1): err:보통값", "대조: 민감하지 않은 실행의 stderr 는 scriptExitLog 처럼 남긴다")
        #expect(failure.body == "스크립트 오류 (exit 1): err:보통값")
    }

    @Test func launcherRunOfSensitiveItemHidesStderr() async throws {
        let secret = "숨길값77"
        let payload = [
            WorkflowPayload.workflowID: workflow.id, WorkflowPayload.objectUID: "kw",
            WorkflowPayload.arg: secret, WorkflowPayload.sensitive: "1",
        ]
        try engine.run(item: SearchItem(id: "wf:test:failure", title: secret, kind: .other, payload: payload), modifiers: [])

        let failure = try await waitForFailure("런처 실행 실패")
        #expect(!failure.log.contains(secret))
        #expect(failure.log.hasPrefix("workflow Failure Log Test failed: 스크립트 오류 (exit 1): <"))
        #expect(failure.body.contains(secret), "알림에는 원문 그대로")
    }

    // MARK: - 체인 가운데서 민감해짐

    @Test func clipboardReadEarlierInChainHidesLaterScriptError() async throws {
        let secret = "클립비밀55"
        putOnBoard(secret)
        engine.runHotkey(objectUID: "⟨hk⟩", in: hotkeyStart(to: "fromclip"), arg: "평범한 입력", isSensitive: false)

        let failure = try await waitForFailure("클립보드를 읽은 체인 실패")
        #expect(!failure.log.contains(secret), "앞 객체가 {clipboard} 를 치환했으면 뒤 객체의 실패도 가린다")
        #expect(failure.log == "workflow Failure Log Test hotkey failed: 스크립트 오류 (exit 1): " + Self.hiddenStderr(echoing: secret))
        #expect(failure.body == "스크립트 오류 (exit 1): err:" + secret)
    }

    @Test func clipboardSubstitutedInFailingObjectIsHidden() async throws {
        let secret = "비밀토큰42"
        putOnBoard(secret)
        engine.runHotkey(objectUID: "⟨hk⟩", in: hotkeyStart(to: "calcclip"), arg: "", isSensitive: false)

        let failure = try await waitForFailure("계산 실패")
        #expect(!failure.log.contains(secret), "실패한 객체 안에서 {clipboard} 를 치환했으면 그 실패도 가린다")
        #expect(failure.log.hasPrefix("workflow Failure Log Test hotkey failed: <"))
        #expect(failure.log.hasSuffix("chars, sensitive>"))
        #expect(failure.body.contains(secret), "알림에는 원문 그대로 (WorkflowFailure 가 아닌 오류도)")
    }

    @Test func externalTriggerURLChainHidesClipboardInLog() async throws {
        let secret = "트리거비밀9"
        putOnBoard(secret)
        let url = try #require(URL(string: "toktok://runtrigger/\(workflow.workflow.bundleID)/incoming/?argument=x"))
        #expect(engine.handleExternalTriggerURL(url))

        let failure = try await waitForFailure("External Trigger 체인 실패")
        #expect(!failure.log.contains(secret))
        #expect(failure.log == "workflow Failure Log Test external trigger failed: 스크립트 오류 (exit 1): " + Self.hiddenStderr(echoing: secret))
        #expect(failure.body == "스크립트 오류 (exit 1): err:" + secret)
    }
}
