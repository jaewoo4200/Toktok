import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// WorkflowEngine 이 실행하는 확장 객체 (workflows-19 유틸리티, workflows-20 액션·출력, workflows-21 External Trigger).
///
/// - 유틸리티: Transform, Replace, Split Arg, Join Args, Random, Expression(톡톡 계산기), JSON Configuration(config 덮어쓰기 포함),
///   File Conditional(입력 경로가 모두 있으면 "fileexists" 가지), Dialog Conditional(고른 버튼의 가지), Hide/Show Alfred(런처), Debug(디버그 로그).
/// - 액션·출력: Terminal Command, Browse in Terminal, Default Web Search, System Command(위험한 명령은 확인 창), Write File, Play Sound,
///   Speak, Dispatch Key Combo, Call External Trigger. 사용자 환경을 건드리는 것은 `WorkflowSystemActions` 를 거친다.
/// - External Trigger 는 들어오는 쪽(연결의 목적지)으로는 실행하지 않는다. URL·다른 워크플로가 부를 때만 그 연결을 따른다.
extension WorkflowEngine {
    /// 다른 워크플로를 부르는 깊이 한도 (서로 부르는 워크플로가 끝없이 돌지 않게)
    static let maxExternalHops = 8

    /// 확장 객체를 실행한다. 이 함수가 다루지 않는 종류면 nil.
    func executeExtended(_ object: AlfredObject, in workflow: InstalledWorkflow, input: StreamValue) async throws -> Outcome? {
        let query = input.argString
        let variables = input.variables
        let resolver = placeholders(for: workflow).resolve
        let template: (String) -> String = { AlfredTemplate.substitute($0, query: query, variables: variables, dynamic: resolver) }
        var next = input

        switch object.config {
        // MARK: 유틸리티
        case .transform(let utility):
            next.arg = [AlfredUtilities.transform(query, with: utility)]
            return .next(next, branch: .all)

        case .replace(let utility):
            switch AlfredUtilities.replace(query, with: utility) {
            case .success(let text): next.arg = [text]
            case .failure(let error): throw ActionError.failed("Replace: \(error)")
            }
            return .next(next, branch: .all)

        case .splitArgument(let utility):
            let result = AlfredUtilities.split(query, with: utility)
            next.arg = result.arguments
            for (key, value) in result.variables { next.variables[key] = value }
            return .next(next, branch: .all)

        case .joinArguments(let utility):
            next.arg = [AlfredUtilities.join(input.arg, with: utility)]
            return .next(next, branch: .all)

        case .random(var utility):
            utility.minNumber = template(utility.minNumber)
            utility.maxNumber = template(utility.maxNumber)
            utility.words = template(utility.words)
            switch AlfredUtilities.random(utility) {
            case .success(let value): next.arg = [value]
            case .failure(let error): throw ActionError.failed("Random: \(error)")
            }
            return .next(next, branch: .all)

        case .expression(var utility):
            utility.expression = template(utility.expression)
            switch AlfredUtilities.evaluate(utility) {
            case .success(let value): next.arg = [value]
            case .failure(let error): throw ActionError.failed("계산할 수 없습니다: \(utility.expression) (\(error))")
            }
            return .next(next, branch: .all)

        case .jsonConfiguration(let utility):
            // {query}·{var:} 가 따옴표·줄바꿈을 품어도 JSON 이 깨지지 않게 문자열로 이스케이프해 끼운다
            let json = AlfredTemplate.substitute(
                utility.json, query: query, variables: variables,
                queryTransform: AlfredScriptOutput.escapeForJSONString, variableTransform: AlfredScriptOutput.escapeForJSONString,
                dynamic: resolver
            )
            let output: AlfredScriptOutput
            do {
                output = try AlfredScriptOutput.parseJSONConfiguration(json)
            } catch {
                throw ActionError.failed("JSON Configuration: \(error.localizedDescription)")
            }
            next.arg = output.hasArg ? output.arg : [""]
            for (key, value) in output.variables { next.variables[key] = value }
            next.configOverride = output.config
            return .next(next, branch: .all)

        case .fileConditional(let utility):
            let paths = input.arg.map { ($0 as NSString).expandingTildeInPath }.filter { !$0.isEmpty }
            let exists = !paths.isEmpty && paths.allSatisfy { FileManager.default.fileExists(atPath: $0) }
            if exists, utility.outputsFileUTI {
                next.variables[utility.utiVariableName] = paths.map(Self.uniformTypeIdentifier(ofPath:)).joined(separator: ",")
            }
            return .next(next, branch: .condition(exists ? AlfredFileConditionalUtility.existsOutputUID : nil))

        case .dialogConditional(let utility):
            let buttons = utility.buttons
            guard !buttons.isEmpty else { return .stop }
            guard let index = await system.chooseButton(title: template(utility.title), message: template(utility.text), buttons: buttons.map(\.label)) else {
                return .stop
            }
            return .next(input, branch: .condition(buttons[index].outputUID))

        case .hideAlfred:
            bridge.hide()
            return .next(input, branch: .all)

        case .showAlfred(let utility):
            bridge.open(query: template(utility.text), caretAtStart: utility.placesCursorLeft)
            return .next(input, branch: .all)

        case .debug(let utility):
            if utility.clearsDebuggerText { WorkflowDebugLog.shared.clear(workflowID: workflow.id) }
            let text = utility.text.isEmpty ? Self.loggable(input) : template(utility.text)
            debug(workflow, object, .info, text)
            return utility.processesOutputs ? .next(input, branch: .all) : .stop

        // MARK: 액션
        case .terminalCommand(let action):
            // 끼워 넣는 값({query}·{var:}·{clipboard}·{snippet:} …)에 작성자가 고른 이스케이프 비트를 적용한다. 비트가 없으면(escaping 0) 그대로 넣는다:
            // Alfred 와 같이 친 명령을 그대로 실행하는 워크플로(`{query}`, `ssh {query}`, `cd "{query}"`)가 이 방식에 기댄다.
            let escapeValue: (String) -> String = { action.escaping.escape($0) }
            let command = AlfredTemplate.substitute(
                action.script, query: query, variables: variables,
                queryTransform: escapeValue, variableTransform: escapeValue, dynamic: { name in resolver(name).map(escapeValue) }
            )
            try await system.runInTerminal(command)
            return .next(input, branch: .all)

        case .browseInTerminal(let action):
            let path = (template(action.pathTemplate) as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard !path.isEmpty, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
                throw WorkflowFailure("폴더가 없습니다: ", userText: path)
            }
            let folder = isDirectory.boolValue ? URL(fileURLWithPath: path, isDirectory: true) : URL(fileURLWithPath: path).deletingLastPathComponent()
            try await system.openTerminal(at: folder)
            return .next(input, branch: .all)

        case .defaultWebSearch(let action):
            let url = Self.webSearchURL(searcherCode: action.searcherCode, query: query)
            try openURL(url, browser: action.browser)
            return .next(input, branch: .all)

        case .systemCommand(let action):
            guard let command = action.kind else { throw ActionError.failed("알 수 없는 시스템 명령입니다 (\(action.command))") }
            try await system.perform(command, confirms: action.confirms)
            return .next(input, branch: .all)

        // MARK: 출력
        case .writeFile(let output):
            let text = output.ignoresDynamicPlaceholders
                ? AlfredTemplate.substitute(output.text, query: query, variables: variables)
                : template(output.text)
            // 치환으로 들어온 값({query}·{var:}·동적 값)을 모아 둔다: 그 값에 `..` 경로 성분이 있으면 절대 경로 템플릿이어도 거부한다
            var inserted: [String] = []
            let record: (String) -> String = { value in
                inserted.append(value)
                return value
            }
            let name = AlfredTemplate.substitute(output.fileName, query: query, variables: variables, queryTransform: record, variableTransform: record, dynamic: { resolver($0).map(record) })
            // 값 하나에 든 `..` 뿐 아니라, 붙어 있는 자리 표시자 둘이 이어져 생긴 `..`(`{var:a}{query}` = "x/." + "./y")도 막는다:
            // 다 채운 이름의 `..` 성분이 템플릿에 원래 있던 것보다 많으면 넣은 값이 만든 것이다
            let insertedParent = inserted.contains(where: Self.containsParentComponent)
                || Self.parentComponentCount(name) > Self.parentComponentCount(output.fileName)
            if insertedParent {
                throw ActionError.failed("Write File: 파일 이름에 넣은 값에 '..' 이 있어 쓰지 않았습니다")
            }
            // plist 가 절대 경로(/, ~)를 직접 준 경우만 기준 폴더 밖에 쓸 수 있다. 치환한 값으로 밖을 가리키면 거부한다.
            let allowsOutside = output.fileName.hasPrefix("/") || output.fileName.hasPrefix("~")
            if let written = try Self.writeFile(output, name: name, text: text, base: writeBase(output.relativePathBase, workflow: workflow), allowsOutsideBase: allowsOutside) {
                next.arg = [written]
            }
            return .next(next, branch: .all)

        case .playSound(let output):
            try system.playSound(named: template(output.soundName), isSystemSound: output.isSystemSound, in: workflow.folder)
            return .next(input, branch: .all)

        case .speak(let output):
            system.speak(template(output.textTemplate))
            return .next(input, branch: .all)

        case .dispatchKeyCombo(let output):
            let keyCode: Int?
            if output.overridesWithArgument {
                keyCode = WorkflowKeyCodes.keyCode(for: query)
            } else if output.usesKeyCode {
                keyCode = output.keyCode
            } else {
                keyCode = WorkflowKeyCodes.keyCode(for: output.keyChar)
            }
            guard let keyCode else { throw ActionError.failed("보낼 키를 알 수 없습니다: \(output.overridesWithArgument ? query : output.keyChar)") }
            try system.dispatchKey(keyCode: keyCode, modifiers: output.modifiers, count: output.repeatCount)
            return .next(input, branch: .all)

        case .callExternalTrigger(let output):
            try await callExternalTrigger(output, from: workflow, input: input)
            return .next(input, branch: .all)

        case .externalTrigger:
            // 트리거는 들어오는 쪽이 아니다 (연결이 트리거로 들어오면 그 가지만 멈춘다)
            return .stop

        default:
            return nil
        }
    }

    // MARK: - External Trigger (workflows-21)

    /// 켜진 워크플로 중 번들 ID 가 같은 것의 External Trigger
    func externalTrigger(bundleID: String, triggerID: String) -> (workflow: InstalledWorkflow, object: AlfredObject, trigger: AlfredExternalTrigger)? {
        for workflow in store.enabledWorkflows where workflow.workflow.bundleID == bundleID {
            for object in workflow.workflow.externalTriggers {
                if case .externalTrigger(let trigger) = object.config, trigger.triggerID == triggerID {
                    return (workflow, object, trigger)
                }
            }
        }
        return nil
    }

    /// Call External Trigger 출력: 대상(이 워크플로 또는 다른 워크플로)의 트리거 연결을 따라 실행한다 (끝날 때까지 기다린다)
    func callExternalTrigger(_ output: AlfredCallExternalTriggerOutput, from workflow: InstalledWorkflow, input: StreamValue) async throws {
        guard input.externalHops < Self.maxExternalHops else {
            throw ActionError.failed("워크플로가 서로 너무 깊게 부릅니다 (\(Self.maxExternalHops)번)")
        }
        let bundleID = output.targetBundleID(currentBundleID: workflow.workflow.bundleID)
        guard let target = externalTrigger(bundleID: bundleID, triggerID: output.triggerID) else {
            throw ActionError.failed("부를 External Trigger 가 없습니다: \(bundleID) / \(output.triggerID) (꺼져 있거나 설치되지 않음)")
        }
        var value = StreamValue(arg: output.passesInputAsArgument ? input.arg : [""], variables: output.passesVariables ? input.variables : [:])
        value.isSensitive = input.isSensitive
        value.externalHops = input.externalHops + 1
        debug(workflow, nil, .info, "External Trigger 부름: \(target.workflow.name) / \(output.triggerID)")
        try await runChain(from: target.object.uid, in: target.workflow, value: value)
    }

    /// `toktok://runtrigger/…`(또는 직접 들어온 `alfred://runtrigger/…`) 실행. 처리할 URL 이면 true (거절했어도 true).
    /// 트리거의 "URL 로 부를 수 있음"(`availableviaurlhandler`)이 켜진 것만 돈다: 아무 앱이나 URL 로 워크플로 스크립트를 부르지 못하게.
    /// URL 로는 인자(`argument`)만 받는다. `var:이름=값` 변수는 버린다: 웹 페이지·다른 앱이 스크립트 환경 변수(BASH_ENV, PATH …)를
    /// 정해 코드를 돌릴 수 있게 되기 때문이다 (Alfred 의 URL 도 변수를 받지 않는다).
    func runExternalTriggerURL(_ url: URL) -> Bool {
        guard let request = AlfredExternalTriggerURL(url: url) else { return false }
        guard let target = externalTrigger(bundleID: request.bundleID, triggerID: request.triggerID) else {
            DebugLog.log("workflow external trigger URL: no enabled workflow \(request.bundleID) with trigger \(request.triggerID)")
            return true
        }
        guard target.trigger.isAvailableViaURLHandler else {
            DebugLog.log("workflow external trigger URL: \(target.workflow.name) / \(request.triggerID) is not available via URL")
            notifyFailure("‘\(request.triggerID)’ 트리거는 URL 로 부를 수 없게 돼 있습니다", workflow: target.workflow)
            return true
        }
        if !request.variables.isEmpty {
            DebugLog.log("workflow external trigger URL: ignored \(request.variables.count) URL variable(s)")
        }
        DebugLog.log("workflow external trigger URL: \(target.workflow.name) / \(request.triggerID) argLength=\(request.argument?.count ?? 0)")
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.runChain(from: target.object.uid, in: target.workflow, value: StreamValue(arg: [request.argument ?? ""], variables: [:]))
            } catch {
                self.reportFailure(error, in: target.workflow, origin: "external trigger")
            }
        }
        return true
    }

    // MARK: - 도우미

    /// 웹 검색 코드(FourCC) → 주소. 알려진 것: "awgo" Google, "awty" YouTube. 모르면 Google `[가정]`.
    static func webSearchURL(searcherCode: String?, query: String) -> URL {
        let encoded = AlfredURLEncoding.encode(query)
        let string: String
        switch searcherCode {
        case "awty": string = "https://www.youtube.com/results?search_query=\(encoded)"
        default: string = "https://www.google.com/search?q=\(encoded)"
        }
        return URL(string: string) ?? URL(string: "https://www.google.com")!
    }

    static func uniformTypeIdentifier(ofPath path: String) -> String {
        let url = URL(fileURLWithPath: path)
        if let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType { return type.identifier }
        return UTType(filenameExtension: url.pathExtension)?.identifier ?? ""
    }

    /// Write File 의 상대 경로 기준 폴더
    func writeBase(_ base: AlfredRelativePathBase, workflow: InstalledWorkflow) -> URL {
        switch base {
        case .cache: store.cacheFolder(for: workflow)
        case .data: store.dataFolder(for: workflow)
        case .workflow: workflow.folder
        }
    }

    /// 경로 성분 `..` 이 들었는지 (`a/../b`, `../x`, `..`)
    static func containsParentComponent(_ value: String) -> Bool {
        parentComponentCount(value) > 0
    }

    /// 경로 성분 `..` 의 수 (`a..b` 처럼 이름 안의 점 두 개는 세지 않는다)
    static func parentComponentCount(_ value: String) -> Int {
        value.split(separator: "/", omittingEmptySubsequences: false).filter { $0 == ".." }.count
    }

    /// 경로의 실제 위치: `..` 를 정리하고, 있는 앞부분까지 링크를 푼 뒤 없는 뒷부분을 붙인다 (아직 없는 파일·폴더도 비교할 수 있게)
    static func resolvedPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.pathComponents.count > 1 {
            missing.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var resolved = existing.resolvingSymlinksInPath()
        for component in missing { resolved.appendPathComponent(component) }
        return resolved.standardizedFileURL.path
    }

    /// Write File: 파일이 있을 때 `mode`(건너뜀·덮어쓰기·덧붙이기·앞에 붙이기)대로 쓴다. 쓴(또는 건너뛴) 파일 경로, 아무것도 안 했으면 nil.
    /// 빈 글은 `allowsEmptyFiles` 일 때만 쓴다. 이름이 `/`·`~` 로 시작하면 그 경로, 아니면 `base` 기준. `addsUUID` 면 이름 끝(확장자 앞)에 UUID `[가정]`.
    static func writeFile(_ output: AlfredWriteFileOutput, name: String, text: String, base: URL, allowsOutsideBase: Bool = true) throws -> String? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw ActionError.failed("Write File: 파일 이름이 비었습니다") }
        guard !text.isEmpty || output.allowsEmptyFiles else { return nil }
        let isAbsolute = trimmedName.hasPrefix("/") || trimmedName.hasPrefix("~")
        if isAbsolute, !allowsOutsideBase {
            throw ActionError.failed("Write File: 치환한 파일 이름이 기준 폴더 밖을 가리킵니다: \(trimmedName)")
        }
        var url = isAbsolute
            ? URL(fileURLWithPath: (trimmedName as NSString).expandingTildeInPath)
            : base.appendingPathComponent(trimmedName)
        if !allowsOutsideBase {
            // `../` 로 기준 폴더를 벗어나거나, 링크를 풀면 밖인 경우도 거부한다
            let root = Self.resolvedPath(base)
            guard Self.resolvedPath(url).hasPrefix(root + "/") else {
                throw ActionError.failed("Write File: 파일 이름이 기준 폴더 밖을 가리킵니다: \(trimmedName)")
            }
        }
        if output.addsUUID {
            let ext = url.pathExtension
            let stem = url.deletingPathExtension().lastPathComponent + "-" + UUID().uuidString
            url = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? stem : "\(stem).\(ext)")
        }
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: folder.path) {
            guard output.createsIntermediateFolders else { throw ActionError.failed("Write File: 폴더가 없습니다: \(folder.path)") }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let data = Data(text.utf8)
        guard fm.fileExists(atPath: url.path) else {
            try data.write(to: url, options: .atomic)
            return url.path
        }
        // 있는 파일은 링크를 푼 실제 파일에 제자리로 쓴다 (원자적 바꿔치기는 링크를 일반 파일로 바꾸고 권한을 되돌린다)
        let target = url.resolvingSymlinksInPath()
        switch output.mode {
        case .skip:
            return url.path
        case .overwrite:
            try data.write(to: target)
        case .append:
            let handle = try FileHandle(forWritingTo: target)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        case .prepend:
            let existing = try Data(contentsOf: target)
            try (data + existing).write(to: target)
        }
        return url.path
    }
}
