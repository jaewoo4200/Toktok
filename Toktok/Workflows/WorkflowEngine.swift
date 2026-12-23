import AppKit
import ToktokCore

/// 워크플로 실행 엔진. 결과 항목에서 출발 객체의 연결(connections)을 수정키에 맞춰 고르고, 목적지 객체들을 plist 순서대로 실행하며
/// 각 객체의 출력(인자·변수)을 다음 연결로 넘긴다.
///
/// - 액션: Open URL, Run Script(기본 순차, 배열 인자는 argv 여러 개), Run NSAppleScript, Open File, Launch Apps/Files, Reveal in Finder,
///   Terminal Command, Browse in Terminal, Default Web Search, System Command, Browse in Alfred(런처에 폴더 경로)
/// - 출력: Post Notification, Copy to Clipboard(transient·자동 붙여넣기·{cursor}), Large Type, Write File, Play Sound, Speak,
///   Dispatch Key Combo, Call External Trigger
/// - 유틸리티: Arg and Vars, Conditional, Filter, Delay, Junction, Transform, Replace, Split Arg, Join Args, Random, Expression,
///   JSON Configuration, File Conditional, Dialog Conditional, Hide/Show Alfred, Debug (`WorkflowEngine+Objects.swift`)
/// - 다른 입력 객체로 이어지는 연결은 런처에서 그 객체를 이어서 연다 (`WorkflowLauncherBridge.continueInLauncher`).
/// - 앞 객체가 넘긴 config(Run Script 출력·JSON Configuration)는 다음 객체 하나의 설정을 그 실행에 한해 덮어쓴다.
/// - External Trigger 는 `toktok://runtrigger/…` 와 Call External Trigger 로만 부른다.
/// - 실행은 패널이 닫힌 뒤 백그라운드에서 이어진다. 실패는 로그와 알림으로 보여준다 (`reportFailure`). 켜 둔 워크플로는 디버그 로그에도 남긴다.
///   알림에는 원문을, 로그 파일에는 가린 설명을 남긴다: 민감한 실행의 바깥 글은 길이만, 그 밖의 사용자 원문은 `DebugLog` 규칙대로 (`WorkflowFailure`).
@MainActor
final class WorkflowEngine {
    static let shared = WorkflowEngine(store: .shared)

    /// 객체 사이를 흐르는 값
    struct StreamValue {
        var arg: [String]
        var variables: [String: String]
        /// 클립보드·선택 텍스트에서 온 값이라 디버그 로그에 원문을 남기지 않는다
        var isSensitive = false
        /// 다음 객체 하나의 설정 필드를 그 실행에 한해 덮어쓸 값 (Run Script 출력·JSON Configuration 의 config, workflows-18)
        var configOverride: [String: AlfredConfigValue]?
        /// Call External Trigger 로 다른 워크플로를 부른 깊이 (서로 부르며 끝없이 돌지 않게)
        var externalHops = 0

        var argString: String { arg.joined(separator: "\t") }
    }

    /// 객체가 고른 출력 가지
    enum Branch {
        /// 보통 객체: sourceoutputuid 가 없는 연결 전부
        case all
        /// 조건 객체: 맞은 조건의 uid, 또는 nil 이면 else 가지
        case condition(String?)
    }

    enum Outcome {
        /// 이 가지는 여기서 끝
        case stop
        /// 다음 연결로 이어감
        case next(StreamValue, branch: Branch)
    }

    let store: WorkflowStore
    /// 실패 알림 (제목, 본문). 기본은 시스템 알림, 테스트는 기록하는 가짜 (실제 알림 센터·권한 요청에 닿지 않게)
    let notify: @MainActor (String, String) -> Void
    /// Delay 유틸리티의 최대 대기 (초)
    static let maxDelaySeconds: Double = 600
    /// 런처 통로 ("Don't close", 이어지는 입력 객체, Show/Hide Alfred). 테스트는 따로 만든 통로를 넣는다.
    let bridge: WorkflowLauncherBridge
    /// Copy to Clipboard 가 쓰는 보드와 `{clipboard}` 를 읽는 보드. 테스트는 이름 붙은 보드를 넣는다.
    let pasteboard: NSPasteboard
    /// 스니펫 붙여넣기의 클립보드 복원 (그 보드의 것). 기다리는 중이면 `{clipboard}` 는 임시 내용 대신 복원될 원래 내용을 읽는다.
    /// 실제 보드면 공용 스케줄러, 테스트의 이름 붙은 보드는 넣어 준 것 (없으면 보드를 그대로 읽는다).
    let clipboardRestore: ClipboardRestoreScheduler?
    /// 터미널·시스템 명령·소리·말하기·키 보내기·확인 창 (테스트는 기록하는 가짜)
    let system: WorkflowSystemActions
    /// Copy to Clipboard 자동 붙여넣기의 ⌘V. 기본은 손쉬운 사용 권한이 있을 때만 실제 키를 보낸다 (`postPasteKeystroke`).
    /// 테스트는 기록하는 클로저를 넣어 실제 키 입력을 보내지 않는다.
    let sendPasteKeystroke: @MainActor () -> Void
    /// 체인 실패의 로그 한 줄 (`reportFailure`). 기본은 로그 파일(`DebugLog`), 테스트는 기록하는 클로저를 넣어 남긴 줄을 본다.
    let logFailure: @MainActor (String) -> Void
    /// (워크플로, 객체)별 Run Script 순차 실행 줄의 끝 (concurrently 가 꺼진 Run Script, workflows-23)
    var scriptQueueTails: [String: Task<Void, Never>] = [:]
    /// 객체 하나를 실행하는 동안 `{clipboard…}`·`{snippet:}` 을 치환했는지 기록하는 표시 (실행 단위, TaskLocal 이라 동시에 도는 체인끼리 섞이지 않는다)
    final class SensitiveUse: @unchecked Sendable {
        var used = false
    }
    @TaskLocal static var sensitiveUse: SensitiveUse?
    /// 중첩 깊이 제한 (연결이 순환해도 멈추도록)
    private static let maxDepth = 48

    init(
        store: WorkflowStore, bridge: WorkflowLauncherBridge? = nil, pasteboard: NSPasteboard? = nil, system: WorkflowSystemActions? = nil,
        notify: (@MainActor (String, String) -> Void)? = nil, clipboardRestore: ClipboardRestoreScheduler? = nil,
        sendPasteKeystroke: (@MainActor () -> Void)? = nil, logFailure: (@MainActor (String) -> Void)? = nil
    ) {
        self.store = store
        let notifier = UserNotifier(identifierPrefix: "toktok.workflow")
        self.notify = notify ?? { title, body in notifier.post(title: title, body: body) }
        self.bridge = bridge ?? .shared
        self.pasteboard = pasteboard ?? .general
        self.clipboardRestore = clipboardRestore ?? (self.pasteboard == .general ? .shared : nil)
        self.system = system ?? LiveWorkflowSystemActions.shared
        self.sendPasteKeystroke = sendPasteKeystroke ?? { WorkflowEngine.postPasteKeystroke() }
        self.logFailure = logFailure ?? { DebugLog.log($0) }
    }

    // MARK: - 결과 항목에서 실행

    /// 수정키를 적용했을 때 ↩ 로 실행할 수 있는 항목인지 (mods 의 valid 가 항목의 valid 를 덮어쓴다)
    func isValid(_ item: SearchItem, modifiers: AlfredModifiers = []) -> Bool {
        var valid = item.payload[WorkflowPayload.valid] != "0"
        if !modifiers.isEmpty, let mods = decodeMods(item.payload[WorkflowPayload.mods]), let mod = mods[modifiers.modsKey],
           let modValid = mod["valid"] as? Bool {
            valid = modValid
        }
        return valid
    }

    /// 결과 항목의 수정키 조합에 해당하는 연결이나 mods 가 있는지 (수정키 액션의 canHandle 용)
    func hasPath(for item: SearchItem, modifiers: AlfredModifiers) -> Bool {
        guard let id = item.payload[WorkflowPayload.workflowID], let workflow = store.workflow(id: id),
              let sourceUID = item.payload[WorkflowPayload.objectUID] else { return false }
        if !workflow.workflow.connections(from: sourceUID, modifiers: modifiers).isEmpty { return true }
        if !modifiers.isEmpty, let mods = decodeMods(item.payload[WorkflowPayload.mods]), mods[modifiers.modsKey] != nil { return true }
        return false
    }

    /// 수정키를 누르고 있을 때 보여줄 부제: 항목 mods 의 subtitle → 연결의 modifiersubtext → nil
    func modifierSubtitle(for item: SearchItem, modifiers: AlfredModifiers) -> String? {
        if let mods = decodeMods(item.payload[WorkflowPayload.mods]), let mod = mods[modifiers.modsKey], let subtitle = mod["subtitle"] as? String, !subtitle.isEmpty {
            return subtitle
        }
        guard let id = item.payload[WorkflowPayload.workflowID], let workflow = store.workflow(id: id),
              let sourceUID = item.payload[WorkflowPayload.objectUID] else { return nil }
        let subtext = workflow.workflow.connections(from: sourceUID, modifiers: modifiers).first?.modifierSubtext ?? ""
        return subtext.isEmpty ? nil : subtext
    }

    /// 결과 항목을 실행한다 (↩ 는 빈 modifiers). 끝날 때까지 기다리지 않고 백그라운드에서 체인을 이어간다.
    func run(item: SearchItem, modifiers: AlfredModifiers) throws {
        guard let id = item.payload[WorkflowPayload.workflowID], let workflow = store.workflow(id: id),
              let sourceUID = item.payload[WorkflowPayload.objectUID] else {
            throw ActionError.failed("워크플로 항목이 아닙니다")
        }
        guard store.isEnabled(workflow) else { throw ActionError.failed("꺼진 워크플로입니다: \(workflow.name)") }

        var value = StreamValue(
            arg: WorkflowPayload.decodeList(item.payload[WorkflowPayload.args]) ?? [item.payload[WorkflowPayload.arg] ?? ""],
            variables: WorkflowPayload.decodeDictionary(item.payload[WorkflowPayload.variables])
        )
        // 클립보드·선택 텍스트로 시작한 흐름(런처를 거쳐 이어짐)이면 민감 표식을 잇는다
        value.isSensitive = item.payload[WorkflowPayload.sensitive] == "1"
        var valid = item.payload[WorkflowPayload.valid] != "0"
        if !modifiers.isEmpty, let mods = decodeMods(item.payload[WorkflowPayload.mods]), let mod = mods[modifiers.modsKey] {
            if let modValid = mod["valid"] as? Bool { valid = modValid }
            if let arg = mod["arg"] as? [String] { value.arg = arg } else if let arg = mod["arg"] as? String { value.arg = [arg] }
            // mods 의 변수는 세션·항목 변수 위에 덮어쓴다 (통째로 바꾸면 앞 객체·세션의 변수가 사라진다)
            if let variables = mod["variables"] as? [String: String] { value.variables.merge(variables) { _, mod in mod } }
        }
        guard valid else { throw ActionError.failed("이 항목은 실행할 수 없습니다") }

        let connections = workflow.workflow.connections(from: sourceUID, modifiers: modifiers)
        guard !connections.isEmpty else {
            if modifiers.isEmpty { return } // Battery 처럼 보여주기만 하는 워크플로
            throw ActionError.failed("\(modifiers.symbols)↩ 에 연결된 동작이 없습니다")
        }
        // 인자 원문(검색어·클립보드에서 온 값일 수 있다)은 로그 파일에 남기지 않는다 (길이만)
        DebugLog.log("workflow run \(workflow.name) from \(sourceUID.prefix(8)) mods=\(modifiers.rawValue) argLength=\(value.argString.count) → \(connections.count) connections")
        // 연결의 "Don't close"(vitoclose, workflows-15): 런처가 이 액션을 끝낼 때 닫지 않는다 (LauncherController 가 한 번 꺼내 본다)
        if connections.contains(where: \.keepsWindowOpen) { bridge.requestKeepOpen() }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.follow(connections, in: workflow, value: value, depth: 0)
            } catch {
                self.reportFailure(error, in: workflow)
            }
        }
    }

    /// 핫키 트리거에서 체인을 실행한다 (WorkflowHotkeyController). 끝날 때까지 기다리지 않고, 실패는 로그와 알림으로 보여준다.
    /// `arg` 는 핫키의 인자 종류(선택 텍스트, 고정 텍스트, 클립보드 …)로 이미 정해진 값.
    func runHotkey(objectUID: String, in workflow: InstalledWorkflow, arg: String, isSensitive: Bool = true, variables: [String: String] = [:]) {
        guard store.isEnabled(workflow) else { return }
        let connections = workflow.workflow.connections(from: objectUID)
        guard !connections.isEmpty else {
            DebugLog.log("workflow hotkey \(workflow.name): no connections from \(objectUID.prefix(8))")
            return
        }
        DebugLog.log(WorkflowHotkeyLog.run(workflowName: workflow.name, objectUID: objectUID, arg: arg, connectionCount: connections.count))
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.follow(connections, in: workflow, value: StreamValue(arg: [arg], variables: variables, isSensitive: isSensitive), depth: 0)
            } catch {
                self.reportFailure(error, in: workflow, origin: "hotkey")
            }
        }
    }

    /// External Trigger URL (`toktok://runtrigger/<bundleid>/<trigger>/?argument=…`, workflows-21). 처리했으면 true.
    /// 계약 스텁: URL 스킴 등록·AppDelegate 연결은 따로 하고, 해석·실행은 이 함수가 맡는다.
    @discardableResult
    func handleExternalTriggerURL(_ url: URL) -> Bool {
        runExternalTriggerURL(url)
    }

    /// 입력 객체 없이 바로 체인을 돌린다 (테스트·개발 훅용). 끝날 때까지 기다린다.
    func runChain(from sourceUID: String, in workflow: InstalledWorkflow, modifiers: AlfredModifiers = [], arg: [String], variables: [String: String] = [:]) async throws {
        try await runChain(from: sourceUID, in: workflow, modifiers: modifiers, value: StreamValue(arg: arg, variables: variables))
    }

    /// `sourceUID` 에서 나가는 연결을 `value` 로 따라간다 (External Trigger·Call External Trigger 가 쓴다). 끝날 때까지 기다린다.
    func runChain(from sourceUID: String, in workflow: InstalledWorkflow, modifiers: AlfredModifiers = [], value: StreamValue) async throws {
        let connections = workflow.workflow.connections(from: sourceUID, modifiers: modifiers)
        try await follow(connections, in: workflow, value: value, depth: 0)
    }

    /// 실패를 알림으로 보인다
    func notifyFailure(_ message: String, workflow: InstalledWorkflow) {
        notify("워크플로 오류 · \(workflow.name)", message)
    }

    /// 백그라운드 체인의 실패를 알린다: 로그에는 가린 설명(`WorkflowFailure.logLine`), 알림에는 원문 그대로.
    /// `origin`: 로그 줄에 적을 시작점 (런처 실행은 nil, "hotkey", "external trigger")
    func reportFailure(_ error: Error, in workflow: InstalledWorkflow, origin: String? = nil) {
        let source = origin.map { " \($0)" } ?? ""
        logFailure("workflow \(workflow.name)\(source) failed: \(WorkflowFailure.logLine(for: error))")
        notifyFailure(error.localizedDescription, workflow: workflow)
    }

    /// 실행 순서 미리보기 (테스트용): 연결을 따라 방문할 객체 uid 를 깊이 우선으로 나열한다. 조건·필터는 평가하지 않고 모든 가지를 포함한다.
    nonisolated static func plan(from sourceUID: String, in workflow: AlfredWorkflow, modifiers: AlfredModifiers = []) -> [String] {
        var visited: [String] = []
        func visit(_ connections: [AlfredConnection], depth: Int) {
            guard depth < maxDepth else { return }
            for connection in connections {
                guard let object = workflow.object(uid: connection.destinationUID), !visited.contains(object.uid) else { continue }
                visited.append(object.uid)
                visit(workflow.connections[object.uid] ?? [], depth: depth + 1)
            }
        }
        visit(workflow.connections(from: sourceUID, modifiers: modifiers), depth: 0)
        return visited
    }

    // MARK: - 체인

    private func follow(_ connections: [AlfredConnection], in workflow: InstalledWorkflow, value: StreamValue, depth: Int) async throws {
        guard depth < Self.maxDepth else {
            DebugLog.log("workflow \(workflow.name): chain too deep, stopping")
            return
        }
        for connection in connections {
            guard let object = workflow.workflow.object(uid: connection.destinationUID) else {
                DebugLog.log("workflow \(workflow.name): connection to unknown object \(connection.destinationUID)")
                continue
            }
            let started = Date()
            let target = Self.applyingConfigOverride(value.configOverride, to: object)
            var input = value
            input.configOverride = nil
            debugInput(target, in: workflow, value: input)
            var outcome: Outcome
            let sensitiveUse = SensitiveUse()
            do {
                outcome = try await Self.$sensitiveUse.withValue(sensitiveUse) {
                    try await execute(target, in: workflow, input: input)
                }
            } catch {
                // 민감한 실행(민감 표식 입력, 또는 이 객체가 {clipboard}·{snippet:} 을 치환)에서 난 실패는 로그·디버거에 바깥 글을 길이만 남긴다.
                // 앞 객체가 치환한 값은 input.isSensitive 로 이어져 온다 (체인 가운데서 민감해진 경우). 알림 글은 그대로다.
                let failure = WorkflowFailure.marking(error, sensitive: input.isSensitive || sensitiveUse.used)
                debug(workflow, target, .error, WorkflowFailure.debuggerLine(for: failure))
                throw failure
            }
            // 클립보드·스니펫 내용이 섞인 값은 그 뒤로 민감 값으로 다룬다 (디버그 로그에 길이만)
            if sensitiveUse.used, case .next(var sensitive, let branch) = outcome {
                sensitive.isSensitive = true
                outcome = .next(sensitive, branch: branch)
            }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            DebugLog.log("workflow \(workflow.name): \(object.config.displayName) \(object.uid.prefix(8)) done in \(elapsed) ms")
            debugOutcome(target, in: workflow, outcome: outcome, elapsedMilliseconds: elapsed)
            guard case .next(let next, let branch) = outcome else { continue }
            let outgoing = (workflow.workflow.connections[object.uid] ?? []).filter { $0.modifiers.isEmpty && Self.matchesBranch($0, branch: branch, objectUID: object.uid) }
            try await follow(outgoing, in: workflow, value: next, depth: depth + 1)
        }
    }

    /// 객체에서 나가는 연결 고르기.
    /// - 보통 객체: sourceoutputuid 가 없는 연결 전부.
    /// - 조건 객체, 조건이 맞음: sourceoutputuid 가 그 조건 uid 인 연결만.
    /// - 조건 객체, else: sourceoutputuid 가 없거나 "else"/객체 자신인 연결. `[가정]` else 연결의 표기 방식은 문서에 없어 세 경우를 모두 받는다.
    private static func matchesBranch(_ connection: AlfredConnection, branch: Branch, objectUID: String) -> Bool {
        switch branch {
        case .all:
            return connection.sourceOutputUID == nil
        case .condition(let matched?):
            return connection.sourceOutputUID == matched
        case .condition(nil):
            guard let source = connection.sourceOutputUID else { return true }
            return source == "else" || source == objectUID
        }
    }

    // MARK: - 객체 실행

    private func execute(_ object: AlfredObject, in workflow: InstalledWorkflow, input: StreamValue) async throws -> Outcome {
        let query = input.argString
        let variables = input.variables

        switch object.config {
        case .openURL(let action):
            let string = AlfredTemplate.substitute(
                action.url,
                query: query,
                variables: variables,
                queryTransform: { action.skipsQueryEncoding ? $0 : AlfredURLEncoding.encode($0, spaces: action.spaces) },
                variableTransform: { action.skipsVariableEncoding ? $0 : AlfredURLEncoding.encode($0, spaces: action.spaces) },
                dynamic: placeholders(for: workflow).resolve
            )
            guard let url = URL(string: string) else { throw WorkflowFailure.invalidURL(string) }
            try openURL(url, browser: action.browser)
            return .next(input, branch: .all)

        case .script(let script):
            let environment = WorkflowEnvironment.make(for: workflow, store: store, sessionVariables: variables)
            // 배열 인자는 argv 여러 개로 (workflows-23)
            let argv = WorkflowScriptRunner.argv(for: input.arg, treatsEmptyAsNil: false)
            let timeout = store.scriptTimeout
            let run = { @MainActor in
                try await WorkflowScriptRunner.run(script, query: query, argv: argv, workflowFolder: workflow.folder, environment: environment, timeout: timeout)
            }
            // 기본은 순차 실행: 같은 Run Script 의 앞 실행이 끝날 때까지 기다린다. concurrently 면 바로 (workflows-23)
            let result = script.runsConcurrently ? try await run() : try await serially("\(workflow.id)/\(object.uid)", run)
            let sensitive = input.isSensitive || (Self.sensitiveUse?.used ?? false)
            DebugLog.log(Self.scriptExitLog(workflowName: workflow.name, kind: "script", result: result, sensitive: sensitive))
            debugScriptResult(result, object: object, in: workflow, sensitive: sensitive)
            if result.timedOut { throw WorkflowFailure("스크립트가 \(Int(store.scriptTimeout))초 안에 끝나지 않았습니다") }
            let output = AlfredScriptOutput.parse(result.stdout)
            var next = input
            // {"alfredworkflow": …} 에서 arg 를 빼면 다음 객체의 query 는 빈 값이다 (workflows-18)
            next.arg = output.hasArg ? output.arg : [""]
            for (key, value) in output.variables { next.variables[key] = value }
            next.configOverride = output.config
            if result.exitCode != 0, result.stdout.isEmpty, !result.stderr.isEmpty {
                throw WorkflowFailure.script(exitCode: result.exitCode, firstErrorLine: result.firstErrorLine)
            }
            return .next(next, branch: .all)

        case .appleScript(let action):
            let result = try await WorkflowScriptRunner.runAppleScript(
                action.source, query: query, workflowFolder: workflow.folder,
                environment: WorkflowEnvironment.make(for: workflow, store: store, sessionVariables: variables),
                timeout: max(store.scriptTimeout, 30)
            )
            DebugLog.log(Self.scriptExitLog(workflowName: workflow.name, kind: "applescript", result: result, sensitive: input.isSensitive || (Self.sensitiveUse?.used ?? false)))
            if result.exitCode != 0 {
                throw WorkflowFailure.appleScript(exitCode: result.exitCode, firstErrorLine: result.firstErrorLine)
            }
            var next = input
            next.arg = AlfredScriptOutput.parse(result.stdout).arg
            return .next(next, branch: .all)

        case .openFile(let action):
            let path = (action.sourceFile.isEmpty ? query : AlfredTemplate.substitute(action.sourceFile, query: query, variables: variables)) as NSString
            let url = URL(fileURLWithPath: path.expandingTildeInPath)
            if action.openWith.isEmpty {
                guard NSWorkspace.shared.open(url) else { throw WorkflowFailure("열 수 없습니다: ", userText: url.path) }
            } else {
                let app = try applicationURL(for: action.openWith)
                try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            }
            return .next(input, branch: .all)

        case .launchFiles(let action):
            for raw in action.paths {
                let path = (AlfredTemplate.substitute(raw, query: query, variables: variables) as NSString).expandingTildeInPath
                let url = URL(fileURLWithPath: path)
                if url.pathExtension.lowercased() == "app" {
                    try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                } else if !NSWorkspace.shared.open(url) {
                    throw WorkflowFailure("열 수 없습니다: ", userText: path)
                }
            }
            return .next(input, branch: .all)

        case .revealFile:
            let urls = input.arg.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
            return .next(input, branch: .all)

        case .notification(let output):
            if output.onlyShowIfQueryPopulated, query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .next(input, branch: .all)
            }
            var text = query
            if output.lastPathComponent { text = (text as NSString).lastPathComponent }
            if output.removesExtension { text = (text as NSString).deletingPathExtension }
            let title = AlfredTemplate.substitute(output.title, query: text, variables: variables, dynamic: placeholders(for: workflow).resolve)
            let body = AlfredTemplate.substitute(output.text, query: text, variables: variables, dynamic: placeholders(for: workflow).resolve)
            notify(title.isEmpty ? workflow.name : title, body)
            return .next(input, branch: .all)

        case .clipboard(let output):
            // 자동 붙여넣기면 {cursor} 자리를 기억했다가 붙여넣은 뒤 ← 로 옮긴다 (workflows-13)
            let marksCursor = output.autoPastes && !output.ignoresDynamicPlaceholders
            let placeholders = placeholders(for: workflow, marksCursor: marksCursor)
            let substituted = AlfredTemplate.substitute(
                output.text, query: query, variables: variables,
                dynamic: output.ignoresDynamicPlaceholders ? { _ in nil } : placeholders.resolve
            )
            let expanded = marksCursor ? AlfredPlaceholders.locateCursor(in: substituted) : AlfredExpandedText(text: substituted)
            // transient 면 클립보드 기록(톡톡·다른 클립보드 앱)에 남지 않게 TransientType 표식을 붙인다 (workflows-14)
            Self.copy(expanded.text, transient: output.isTransient, to: pasteboard)
            if output.autoPastes {
                try? await Task.sleep(for: .milliseconds(120))
                sendPasteKeystroke()
                if let back = expanded.charactersAfterCursor, back > 0 {
                    try? await Task.sleep(for: .milliseconds(60))
                    moveCaretLeft(back)
                }
            }
            return .next(input, branch: .all)

        case .largeType(let output):
            let text = AlfredTemplate.substitute(output.text, query: query, variables: variables, dynamic: placeholders(for: workflow).resolve)
            LargeTypeController.shared.show(text)
            return .next(input, branch: .all)

        case .argument(let utility):
            var next = input
            if !utility.passesThroughArgument {
                next.arg = [AlfredTemplate.substitute(utility.argument, query: query, variables: variables, dynamic: placeholders(for: workflow).resolve)]
            }
            for (key, template) in utility.variables {
                next.variables[key] = AlfredTemplate.substitute(template, query: query, variables: variables, dynamic: placeholders(for: workflow).resolve)
            }
            return .next(next, branch: .all)

        case .conditional(let utility):
            let matched = AlfredConditionEvaluator.firstMatchingCondition(utility, query: query, variables: variables)
            DebugLog.log("workflow \(workflow.name): conditional → \(matched?.outputLabel ?? utility.elseLabel)")
            return .next(input, branch: .condition(matched?.uid))

        case .filter(let utility):
            return AlfredConditionEvaluator.passes(utility, query: query, variables: variables) ? .next(input, branch: .all) : .stop

        case .delay(let utility):
            // plist·config 덮어쓰기 값이 무한·음수·아주 큰 수여도 죽지 않게 (최대 Self.maxDelaySeconds)
            guard utility.seconds.isFinite else {
                debug(workflow, object, .error, "Delay: 초 값이 숫자가 아닙니다 (\(utility.seconds))")
                return .stop
            }
            try await Task.sleep(for: .milliseconds(Int(min(max(0, utility.seconds), Self.maxDelaySeconds) * 1000)))
            return .next(input, branch: .all)

        case .junction:
            return .next(input, branch: .all)

        case .browseInAlfred:
            // 파일이면 그 폴더, 폴더면 그대로를 런처에 경로로 채운다 (런처의 경로 탐색이 받는다, workflows-17)
            let path = ((input.arg.first ?? query) as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw WorkflowFailure("Browse in Alfred: 경로가 없습니다: ", userText: path)
            }
            let folder = isDirectory.boolValue ? path : (path as NSString).deletingLastPathComponent
            bridge.open(query: (folder as NSString).abbreviatingWithTildeInPath + "/")
            return .stop

        case .keyword, .scriptFilter, .fileFilter, .listFilter:
            // 액션 뒤에 이어진 입력 객체는 런처에서 이어서 연다 (workflows-17). 변수는 그 객체의 실행과 결과 항목으로 이어진다.
            // 클립보드·선택에서 시작했거나 앞 객체가 {clipboard}·{snippet:} 을 치환한 흐름이면 민감 표식도 잇는다
            // (그 객체의 결과를 실행할 때 로그에 원문을 남기지 않고, 런처 세션을 입력 기록에서 뺀다)
            let request = WorkflowChainRequest(
                workflowID: workflow.id, objectUID: object.uid, arg: query, variables: variables, isSensitive: input.isSensitive
            )
            if !bridge.continueInLauncher(request, sensitive: input.isSensitive) {
                DebugLog.log("workflow \(workflow.name): no launcher to continue into \(object.config.displayName) \(object.uid.prefix(8))")
            }
            return .stop

        case .hotkey:
            return .stop

        case .unsupported(let type):
            DebugLog.log("workflow \(workflow.name): unsupported object \(type) skipped")
            return .stop

        default:
            if let outcome = try await executeExtended(object, in: workflow, input: input) { return outcome }
            DebugLog.log("workflow \(workflow.name): object \(object.config.displayName) not executed, branch skipped")
            return .stop
        }
    }

    // MARK: - 도우미

    private func decodeMods(_ raw: String?) -> [String: [String: Any]]? {
        guard let raw, let data = raw.data(using: .utf8),
              let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return nil }
        return dictionary
    }

    func openURL(_ url: URL, browser: String) throws {
        if browser.isEmpty {
            guard NSWorkspace.shared.open(url) else { throw WorkflowFailure("열 수 없습니다: ", userText: url.absoluteString) }
            return
        }
        let app = try applicationURL(for: browser)
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            // 오류 설명에 주소(검색어가 든)가 들어갈 수 있다
            if let error { DebugLog.log("workflow open url with \(browser): \(DebugLog.sensitive(error.localizedDescription))") }
        }
    }

    /// 번들 ID 또는 경로 → 앱 URL
    private func applicationURL(for identifier: String) throws -> URL {
        if identifier.hasPrefix("/") || identifier.hasPrefix("~") {
            return URL(fileURLWithPath: (identifier as NSString).expandingTildeInPath)
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else {
            throw ActionError.failed("앱을 찾을 수 없습니다: \(identifier)")
        }
        return url
    }

    /// 스크립트 종료 로그 한 줄. 민감한 실행(민감 표식 입력·`{clipboard}` 를 읽은 체인)이면 stderr 첫 줄 대신 길이만 남긴다
    /// (스크립트가 받은 비밀값을 오류로 되울려도 로그 파일에 남지 않게).
    nonisolated static func scriptExitLog(workflowName: String, kind: String, result: ScriptRunResult, sensitive: Bool) -> String {
        let firstLine = result.firstErrorLine
        let stderr = sensitive ? WorkflowFailure.sensitiveLength(firstLine) : String(firstLine.prefix(WorkflowFailure.maxLoggedScriptOutput))
        return "workflow \(workflowName) \(kind) exit=\(result.exitCode) timedOut=\(result.timedOut) stderr=\(stderr)"
    }

    /// ⌘V 를 보낸다 (손쉬운 사용 권한 필요). 권한이 없으면 조용히 건너뛴다. `sendPasteKeystroke` 의 기본값.
    /// `PasteKeystroke.send()` 와 합치지 않는다: 이쪽은 HID 탭에 보내고 사용자가 누르고 있는 키를 막지 않는다 (동작이 다르다).
    private static func postPasteKeystroke() {
        guard AccessibilityPermission.isTrusted, let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let keyV: CGKeyCode = 9
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false) else { return }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
