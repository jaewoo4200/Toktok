import AppKit
import Carbon.HIToolbox
import ToktokCore

/// WorkflowEngine 의 보조: 동적 자리 표시자, 클립보드 쓰기, Run Script 순차 실행, 설정 덮어쓰기, 디버그 기록.
extension WorkflowEngine {
    // MARK: - 자리 표시자 (workflows-13)

    /// 객체 설정 문자열의 동적 자리 표시자 (`{clipboard:N}`, `{date…}`, `{random:…}`, `{snippet:키워드}`, `{const:alfred_*}`, `{cursor}` …).
    /// `{clipboard}`/`{clipboard:0}` 은 지금 보드, `{clipboard:N}` 은 톡톡 클립보드 기록의 N 번째(최근부터, 텍스트 항목만) 앞부분.
    /// `{const:alfred_*}` 는 스크립트 환경 변수와 같은 값.
    func placeholders(for workflow: InstalledWorkflow, marksCursor: Bool = false) -> AlfredPlaceholders {
        let pasteboard = self.pasteboard
        let restore = clipboardRestore
        let constants = WorkflowEnvironment.make(for: workflow, store: store).filter { $0.key.hasPrefix("alfred_") }
        return AlfredPlaceholders(context: AlfredPlaceholderContext(
            clipboard: { index in
                Self.sensitiveUse?.used = true
                return Self.clipboardText(at: index, pasteboard: pasteboard, restore: restore)
            },
            snippet: { keyword in
                Self.sensitiveUse?.used = true
                let key = keyword.trimmingCharacters(in: .whitespaces)
                return SnippetStore.shared.snippets.first { $0.keyword.caseInsensitiveCompare(key) == .orderedSame }?.text
            },
            constants: constants,
            marksCursor: marksCursor
        ))
    }

    /// `{clipboard:N}`: 0 은 지금 보드의 글자, N ≥ 1 은 클립보드 기록에서 N 번째 이전 텍스트 (없으면 빈 문자열)
    /// `restore`: 그 보드의 복원 스케줄러. 스니펫 붙여넣기 복원을 기다리는 중이면 임시 내용 대신 복원될 원래 내용을 읽는다.
    static func clipboardText(at index: Int, pasteboard: NSPasteboard, restore: ClipboardRestoreScheduler? = nil) -> String? {
        if index <= 0 {
            if let restore, restore.pasteboard == pasteboard { return restore.currentUserString() ?? "" }
            return pasteboard.string(forType: .string) ?? ""
        }
        let texts = ClipboardHistory.shared.entries
            .filter { $0.kind == .text }
            .sorted { $0.copiedAt > $1.copiedAt }
        guard texts.indices.contains(index) else { return "" }
        let entry = texts[index]
        // 요약(앞 20,000자)이 잘렸을 수 있으면 저장소에서 전문을 읽는다
        if entry.hasFullTextPreview { return entry.textPreview }
        return ClipboardHistory.shared.store?.text(for: entry.id) ?? entry.textPreview
    }

    // MARK: - 클립보드 (workflows-14)

    /// 보드에 쓴다. `transient` 면 TransientType 표식(nspasteboard.org 관례)을 붙여 톡톡과 다른 클립보드 앱의 기록에 남지 않게 한다.
    static func copy(_ text: String, transient: Bool, to pasteboard: NSPasteboard) {
        guard transient else {
            Pasteboard.copy(text, to: pasteboard) // 선택 텍스트 ⌘C 늦은 복원 감시를 먼저 취소한다 (E-hotkeys-1)
            return
        }
        SelectedTextCapture.cancelLateRestore(on: pasteboard)
        SnippetText.writeTemporary(text, to: pasteboard)
    }

    /// ← 를 `count` 번 보낸다 (자동 붙여넣기 뒤 `{cursor}` 자리로). 손쉬운 사용 권한이 없으면 건너뛴다.
    func moveCaretLeft(_ count: Int) {
        guard AccessibilityPermission.isTrusted, let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let left = CGKeyCode(kVK_LeftArrow)
        for _ in 0..<min(count, 2_000) {
            CGEvent(keyboardEventSource: source, virtualKey: left, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: source, virtualKey: left, keyDown: false)?.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Run Script 순차 실행 (workflows-23)

    /// `key`(워크플로/객체) 의 앞 실행이 끝난 뒤 `operation` 을 돌린다. Alfred 의 Run Script 기본(Sequential)과 같다.
    func serially(_ key: String, _ operation: @escaping @MainActor () async throws -> ScriptRunResult) async throws -> ScriptRunResult {
        let previous = scriptQueueTails[key]
        let work = Task { @MainActor () -> Result<ScriptRunResult, Error> in
            await previous?.value
            do { return .success(try await operation()) } catch { return .failure(error) }
        }
        let tail = Task { @MainActor in _ = await work.value }
        scriptQueueTails[key] = tail
        let result = await work.value
        // 뒤에 더 줄 선 실행이 없으면 줄을 지운다
        if scriptQueueTails[key] == tail { scriptQueueTails[key] = nil }
        return try result.get()
    }

    // MARK: - 설정 덮어쓰기 (workflows-18)

    /// 앞 객체가 넘긴 config 를 이 객체의 설정 원문에 합쳐 그 실행에 한해 다시 읽는다 (`AlfredObject.applyingConfigOverrides`). 없으면 그대로.
    static func applyingConfigOverride(_ override: [String: AlfredConfigValue]?, to object: AlfredObject) -> AlfredObject {
        guard let override else { return object }
        return object.applyingConfigOverrides(override)
    }

    // MARK: - 디버그 로그 (workflows-22)

    func debug(_ workflow: InstalledWorkflow, _ object: AlfredObject?, _ kind: WorkflowDebugLog.Kind, level: WorkflowDebugLog.Level = .interesting, _ message: String) {
        WorkflowDebugLog.shared.record(
            workflowID: workflow.id, objectUID: object?.uid, objectName: object?.config.displayName ?? workflow.name,
            kind: kind, level: level, message
        )
    }

    /// 로그에 남길 인자 (클립보드·선택 텍스트에서 온 값은 길이만)
    static func loggable(_ value: StreamValue) -> String {
        value.isSensitive ? WorkflowDebugLog.redacted(value.argString) : "\"\(value.argString)\""
    }

    func debugInput(_ object: AlfredObject, in workflow: InstalledWorkflow, value: StreamValue) {
        guard WorkflowDebugLog.shared.isEnabled(workflow.id) else { return }
        debug(workflow, object, .input, Self.loggable(value))
        if !value.variables.isEmpty {
            debug(workflow, object, .variables, level: .all, value.isSensitive ? "\(value.variables.count)개" : WorkflowProvider.describe(value.variables))
        }
    }

    func debugOutcome(_ object: AlfredObject, in workflow: InstalledWorkflow, outcome: Outcome, elapsedMilliseconds: Int) {
        guard WorkflowDebugLog.shared.isEnabled(workflow.id) else { return }
        switch outcome {
        case .stop:
            debug(workflow, object, .info, "여기서 멈춤 (\(elapsedMilliseconds) ms)")
        case .next(let next, let branch):
            debug(workflow, object, .output, Self.loggable(next))
            if case .condition(let matched) = branch { debug(workflow, object, .info, "가지: \(matched ?? "else")") }
            debug(workflow, object, .info, level: .all, "\(elapsedMilliseconds) ms")
        }
    }

    /// `sensitive`: 입력이 클립보드·선택 텍스트에서 왔거나 이 객체가 그런 값을 치환했다 — stdout·stderr 는 길이만
    func debugScriptResult(_ result: ScriptRunResult, object: AlfredObject, in workflow: InstalledWorkflow, sensitive: Bool = false) {
        guard WorkflowDebugLog.shared.isEnabled(workflow.id) else { return }
        debug(workflow, object, .info, level: .all, "exit \(result.exitCode)\(result.timedOut ? " (시간 초과)" : "") · \(Int(result.duration * 1000)) ms")
        if !result.stderr.isEmpty { debug(workflow, object, .stderr, sensitive ? WorkflowDebugLog.redacted(result.stderr) : result.stderr) }
        if !result.stdout.isEmpty { debug(workflow, object, .stdout, level: .all, sensitive ? WorkflowDebugLog.redacted(result.stdout) : result.stdout) }
    }
}
