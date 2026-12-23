import Foundation
import ToktokCore

/// 스크립트 필터 실행 (WorkflowProvider 의 키워드 모드 한 부분).
///
/// 계약:
/// - 인자 필수 + 입력 없음 → 안내 줄 (실행하지 않음). "인자 없음" 인데 입력이 있으면 결과 없음.
/// - 실행 전 중간 결과(workflows-4): 같은 바인딩의 이전 결과가 런처에 보이고 있으면 그것을, 아니면 실행 중 안내 줄 하나
///   (제목 = 객체 title 의 `{query}` 치환 또는 워크플로 이름, 부제 = runningsubtext, 비었으면 `defaultRunningSubtitle`, 무효 항목).
/// - queue delay(즉시/자동/사용자 지정)를 기다린 뒤 실행한다. 기다리는 동안 입력이 바뀌면(검색 취소) 실행하지 않는다.
/// - Queue Mode 1 "Wait for previous"(workflows-5): 바인딩마다 `ScriptFilterRunLane` 하나. 실행은 검색 Task 와 떨어져 돌아
///   입력이 바뀌어도 죽지 않는다. 실행 중이면 최신 입력 하나만 대기하고, 앞 실행이 끝나면 그 결과를 기다리는 검색에 중간 결과로 낸 뒤
///   대기 입력을 돌린다. 같은 입력(같은 세션 변수)은 실행 중인 것을 같이 기다린다.
/// - Queue Mode 2 "Terminate previous": 검색 Task 안에서 돌려 입력이 바뀌면(취소) 프로세스를 죽인다.
/// - rerun(workflows-11): 출력의 `rerun`(0.1–5초)이 있으면 같은 질의가 보이는 동안 그 간격으로 다시 검색하게 하고(런처 통로),
///   다시 돌 때는 출력의 세션 `variables` 를 환경 변수로 넘긴다. 질의가 바뀌거나 런처가 닫히면 멈춘다.
/// - 학습(workflows-12): `uid` 가 있는 항목은 선택 횟수(usageCount) 많은 순으로 올린다 (안정 정렬, uid 없는 항목은 0). `skipknowledge` 면 그대로.
/// - 캐시(workflows-12): `cache.seconds`(5–86400) 동안 같은 인자는 스크립트를 다시 돌리지 않고 그 결과를 쓴다. `loosereload` 면 캐시를
///   먼저 보이고 뒤에서 다시 돌려 바꾼다. rerun 으로 다시 돌 때는 캐시를 쓰지 않는다.
/// - 실행 기록은 켜진 워크플로면 `WorkflowDebugLog` 에도 남긴다 (workflows-22).
extension WorkflowProvider {
    /// 실행 중 안내 줄의 기본 부제 (runningsubtext 가 비었을 때)
    static let defaultRunningSubtitle = "실행 중…"
    /// 실행 중 안내 줄의 항목 uid
    static let runningUID = "⟨running⟩"

    /// 실행 줄의 일감: 같은 인자·같은 세션 변수면 같은 일감 (실행 중인 것을 같이 기다린다)
    struct ScriptFilterJob: Equatable {
        let argument: String
        let sessionVariables: [String: String]
    }

    /// 실행 결과 (실패도 결과로 넘겨 기다리던 검색들이 같은 오류 줄을 보게 한다)
    enum ScriptFilterRunOutcome {
        case finished(ScriptRunResult)
        case failed(String)
    }

    /// cache.seconds 결과 캐시의 최대 항목 수 (모든 바인딩 합)
    static let cacheMaxEntries = 64
    /// 이보다 항목이 많은 출력은 캐시하지 않는다
    static let cacheMaxItemsPerOutput = 500

    /// rerun 간격 범위 (초)
    static let rerunRange: ClosedRange<Double> = 0.1...5
    /// cache.seconds 범위 (초)
    static let cacheSecondsRange: ClosedRange<Double> = 5...86_400

    func scriptFilterItems(
        _ binding: WorkflowKeywordBinding,
        input: AlfredScriptFilterInput,
        text: String,
        raw: String,
        limit: Int,
        partial: @escaping @MainActor ([SearchItem]) -> Void
    ) async -> [SearchItem] {
        if text.isEmpty, input.argument == .required {
            return [placeholderItem(binding, title: Self.title(input.title, binding: binding), subtitle: input.subtitle)]
        }
        if !text.isEmpty, input.argument == .none {
            return []
        }
        let argument = input.argumentTrimMode == 0 ? text.trimmingCharacters(in: .whitespacesAndNewlines) : text
        let key = Self.bindingKey(binding)

        // 새 검색이 오면 앞 rerun 타이머는 멈춘다 (질의가 같으면 아래에서 다시 건다)
        rerunTasks.removeValue(forKey: key)?.cancel()
        let rerun = pendingReruns[key].flatMap { $0.argument == argument ? $0 : nil }
        pendingReruns[key] = nil

        // "Alfred filters results" 캐시: rerun 으로 다시 도는 검색은 캐시를 쓰지 않는다. 캐시를 쓸 때도 학습 순서와 rerun 은 그대로.
        if rerun == nil, input.alfredFiltersResults, let cached = filterCache[key], dependencies.now().timeIntervalSince(cached.at) < Self.filterCacheLifetime {
            let items = filteredItems(binding, output: cached.output, text: argument, mode: input.matchMode, limit: limit)
            scheduleRerun(binding, key: key, argument: argument, raw: raw, output: cached.output)
            return cached.output.skipsKnowledge ? items : learnedOrder(items)
        }

        let cacheKey = Self.outputCacheKey(key, argument: argument)
        if rerun == nil, let cached = scriptOutputCache[cacheKey], let seconds = cached.output.cacheSeconds,
           dependencies.now().timeIntervalSince(cached.at) < seconds.clamped(to: Self.cacheSecondsRange) {
            let items = itemsFromOutput(binding, input: input, argument: argument, output: cached.output, limit: limit)
            guard cached.output.loosereload else { return items }
            debug(binding, .info, level: .all, "캐시를 먼저 보이고 다시 돌림 (loosereload)")
            partial(items)
        } else {
            partial(interimItems(binding, input: input, argument: argument))
        }

        // 글자마다 프로세스를 띄우지 않는다. 입력이 바뀌면 이 Task 가 취소되어 여기서 끝난다.
        let delay = input.queueDelay(isFirstCharacter: argument.count <= 1)
        if delay > 0 {
            do {
                try await dependencies.sleep(.milliseconds(Int((delay * 1000).rounded())))
            } catch {
                return []
            }
            if Task.isCancelled { return [] }
        }

        // 세션 변수: 이어서 연 객체면 앞 객체까지의 변수, rerun 이면 출력의 변수가 덮어쓴다
        // 세션 변수: 이어서 연 객체면 앞 객체까지의 변수, 그 위에 같은 바인딩의 앞 출력 variables(런처를 닫을 때까지), rerun 이면 그 출력의 변수
        let carried = chainVariables(for: binding)
            .merging(sessionVariables[key] ?? [:]) { _, session in session }
            .merging(rerun?.variables ?? [:]) { _, rerun in rerun }
        let job = ScriptFilterJob(argument: argument, sessionVariables: carried)
        let request = runRequest(binding, input: input, job: job)
        debug(binding, .input, "\"\(argument)\" (queue mode \(input.queueMode))")
        let outcome: ScriptFilterRunOutcome?
        if input.queueMode == 2 {
            outcome = await run(request)
        } else {
            let lane = lane(for: key, binding: binding)
            // 앞 실행(다른 입력)이 끝나면 그 결과를 이 검색의 중간 결과로 보인다 (입력하는 동안 결과가 계속 바뀐다)
            let listener = lane.addListener { [weak self] finishedJob, finishedOutcome in
                guard let self, finishedJob != job else { return }
                let items = self.items(binding, input: input, argument: finishedJob.argument, outcome: finishedOutcome, limit: limit, caches: false)
                if !items.isEmpty { partial(items) }
            }
            defer { lane.removeListener(listener) }
            outcome = await lane.submit(job) { [weak self] in
                await self?.run(request) ?? .failed("워크플로 프로바이더가 없어졌습니다")
            }
        }
        guard let outcome, !Task.isCancelled else { return [] }
        let items = items(binding, input: input, argument: argument, outcome: outcome, limit: limit, caches: true, logsRun: rerun == nil)
        if case .finished(let result) = outcome, let output = try? ScriptFilterOutputParser.parse(result.stdout) {
            remember(output, cacheKey: cacheKey)
            if !output.variables.isEmpty {
                sessionVariables[key] = output.variables
                armSessionCleanup()
            }
            scheduleRerun(binding, key: key, argument: argument, raw: raw, output: output)
        }
        return items
    }

    static func outputCacheKey(_ bindingKey: String, argument: String) -> String {
        bindingKey + "\u{0}" + argument
    }

    /// `cache.seconds` 가 있으면 결과를 남긴다 (오래된 것은 버린다)
    private func remember(_ output: ScriptFilterOutput, cacheKey: String) {
        guard output.cacheSeconds != nil else {
            scriptOutputCache[cacheKey] = nil
            return
        }
        // 결과가 아주 많은 출력은 캐시하지 않는다
        guard output.items.count <= Self.cacheMaxItemsPerOutput else { return }
        let now = dependencies.now()
        scriptOutputCache = scriptOutputCache.filter { now.timeIntervalSince($0.value.at) < ($0.value.output.cacheSeconds ?? 0).clamped(to: Self.cacheSecondsRange) }
        scriptOutputCache[cacheKey] = (output, now)
        // 상한: 오래된 것부터 버린다 (입력 접두마다 쌓이지 않게)
        if scriptOutputCache.count > Self.cacheMaxEntries {
            let oldest = scriptOutputCache.sorted { $0.value.at < $1.value.at }.prefix(scriptOutputCache.count - Self.cacheMaxEntries)
            for (key, _) in oldest { scriptOutputCache[key] = nil }
        }
    }

    /// `rerun` 이 있으면 그 간격 뒤에, 같은 질의가 아직 보이면 다시 검색하게 한다 (다음 검색은 세션 변수를 넘기고 캐시를 쓰지 않는다)
    private func scheduleRerun(_ binding: WorkflowKeywordBinding, key: String, argument: String, raw: String, output: ScriptFilterOutput) {
        guard let rerun = output.rerun, rerun > 0 else { return }
        let interval = rerun.clamped(to: Self.rerunRange)
        let launcher = dependencies.launcher
        let sleep = dependencies.sleep
        let variables = output.variables
        rerunTasks[key]?.cancel()
        rerunTasks[key] = Task { [weak self] in
            do {
                try await sleep(.milliseconds(Int((interval * 1000).rounded())))
            } catch {
                return
            }
            guard let self, !Task.isCancelled, launcher.isLauncherVisible, launcher.currentQuery == raw else { return }
            self.pendingReruns[key] = (argument, variables)
            self.debug(binding, .info, level: .all, "rerun \(interval)초")
            launcher.refreshIfShowing(raw: raw)
        }
        armSessionCleanup()
    }

    /// 런처가 닫히면 rerun·세션 변수를 모두 지운다 (닫힘 알림은 한 번만 건다: 실행마다 걸면 쌓인다)
    private func armSessionCleanup() {
        guard !rerunHideObserverArmed else { return }
        rerunHideObserverArmed = true
        dependencies.launcher.whenHidden { [weak self] in
            guard let self else { return }
            self.rerunHideObserverArmed = false
            for task in self.rerunTasks.values { task.cancel() }
            self.rerunTasks.removeAll()
            self.pendingReruns.removeAll()
            self.sessionVariables.removeAll()
        }
    }

    // MARK: - 실행

    static func bindingKey(_ binding: WorkflowKeywordBinding) -> String {
        "\(binding.workflow.id)/\(binding.object.uid)"
    }

    private func lane(for key: String, binding: WorkflowKeywordBinding) -> ScriptFilterRunLane<ScriptFilterJob, ScriptFilterRunOutcome> {
        if let lane = scriptFilterLanes[key] { return lane }
        let lane = ScriptFilterRunLane<ScriptFilterJob, ScriptFilterRunOutcome>()
        let workflowID = binding.workflow.id
        let objectUID = binding.object.uid
        lane.onEvent = { event in
            let line: String
            switch event {
            case .started(let job): line = "실행 \"\(job.argument)\""
            case .joined(let job): line = "실행 중인 \"\(job.argument)\" 결과를 같이 기다림"
            case .queued(let job, let behind): line = "\"\(behind.argument)\" 가 끝날 때까지 \"\(job.argument)\" 대기"
            case .replaced(let old, let new): line = "대기 \"\(old.argument)\" → \"\(new.argument)\""
            case .dropped(let job): line = "기다리는 검색이 없어 대기 \"\(job.argument)\" 버림"
            case .finished(let job): line = "끝 \"\(job.argument)\""
            }
            WorkflowDebugLog.shared.record(workflowID: workflowID, objectUID: objectUID, objectName: "Script Filter", kind: .info, level: .all, "대기열: " + line)
        }
        scriptFilterLanes[key] = lane
        return lane
    }

    private func runRequest(_ binding: WorkflowKeywordBinding, input: AlfredScriptFilterInput, job: ScriptFilterJob) -> ScriptFilterRunRequest {
        let environment = WorkflowEnvironment.make(for: binding.workflow, store: store, keyword: binding.keyword, sessionVariables: job.sessionVariables)
        // argv 모드: "빈 인자를 nil 로" 면 빈 인자일 때 argv 를 넘기지 않는다 (workflows-23)
        let argv = WorkflowScriptRunner.argv(for: [job.argument], treatsEmptyAsNil: input.treatsEmptyQueryAsNil)
        return ScriptFilterRunRequest(
            script: input.script, query: job.argument, argv: argv, workflowFolder: binding.workflow.folder,
            environment: environment, timeout: store.scriptTimeout
        )
    }

    private func run(_ request: ScriptFilterRunRequest) async -> ScriptFilterRunOutcome {
        do {
            return .finished(try await dependencies.runScript(request))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - 결과

    /// 실행 결과 → 항목. `caches` 면 "Alfred filters results" 캐시에 넣는다 (중간 결과로 보일 때는 넣지 않는다).
    private func items(
        _ binding: WorkflowKeywordBinding,
        input: AlfredScriptFilterInput,
        argument: String,
        outcome: ScriptFilterRunOutcome,
        limit: Int,
        caches: Bool,
        logsRun: Bool = true
    ) -> [SearchItem] {
        let result: ScriptRunResult
        switch outcome {
        case .failed(let message):
            DebugLog.log("workflow \(binding.workflow.name) scriptfilter \(binding.keyword): \(message)")
            debug(binding, .error, message)
            return [errorItem(binding, title: "워크플로 스크립트를 실행하지 못했습니다", subtitle: message)]
        case .finished(let finished):
            result = finished
        }
        // rerun 으로 도는 실행은 로그 파일에 남기지 않는다 (0.1초 간격이면 몇 분 만에 로그가 밀려난다). 인자는 길이만.
        if logsRun { DebugLog.log("workflow \(binding.workflow.name) scriptfilter \(binding.keyword) argLength=\(argument.count) exit=\(result.exitCode) timedOut=\(result.timedOut) \(Int(result.duration * 1000)) ms stdout=\(result.stdout.utf8.count)B stderr=\(result.firstErrorLine.prefix(200))") }
        if caches { recordRun(binding, result: result) }

        if result.timedOut {
            return [errorItem(binding, title: "워크플로 스크립트가 \(Int(store.scriptTimeout))초 안에 끝나지 않았습니다", subtitle: binding.workflow.name)]
        }
        let output: ScriptFilterOutput
        do {
            output = try ScriptFilterOutputParser.parse(result.stdout)
        } catch {
            if caches { debug(binding, .error, "출력을 읽지 못함: \(error.localizedDescription)") }
            if result.exitCode != 0 {
                return [errorItem(binding, title: "워크플로 스크립트 오류 (exit \(result.exitCode))", subtitle: result.firstErrorLine.isEmpty ? error.localizedDescription : result.firstErrorLine)]
            }
            if case ScriptFilterParseError.empty = error { return [] }
            return [errorItem(binding, title: "워크플로 출력을 읽을 수 없습니다", subtitle: error.localizedDescription)]
        }
        if caches {
            debug(binding, .output, "항목 \(output.items.count)개" + (output.rerun.map { ", rerun \($0)초" } ?? ""))
            if !output.variables.isEmpty { debug(binding, .variables, level: .all, Self.describe(output.variables)) }
        }
        if input.alfredFiltersResults, caches { filterCache[Self.bindingKey(binding)] = (output, dependencies.now()) }
        return itemsFromOutput(binding, input: input, argument: argument, output: output, limit: limit)
    }

    /// 파싱한 출력 → 항목 (Alfred filters results 면 톡톡이 거르고, uid 학습 순서를 적용한다)
    private func itemsFromOutput(_ binding: WorkflowKeywordBinding, input: AlfredScriptFilterInput, argument: String, output: ScriptFilterOutput, limit: Int) -> [SearchItem] {
        let items: [SearchItem]
        if input.alfredFiltersResults {
            items = filteredItems(binding, output: output, text: argument, mode: input.matchMode, limit: limit)
        } else {
            items = output.items.filter(Self.keepsScriptItem).prefix(limit).enumerated().map { index, item in
                makeItem(binding, scriptItem: item, index: index, sessionVariables: output.variables)
            }
        }
        return output.skipsKnowledge ? items : learnedOrder(items)
    }

    /// uid 가 있는 항목을 학습 선택 횟수 많은 순으로 (안정 정렬). uid 없는 항목의 횟수는 0 으로 본다.
    func learnedOrder(_ items: [SearchItem]) -> [SearchItem] {
        let counts = items.map { $0.payload[WorkflowPayload.itemUID] == nil ? 0 : usageCount($0.id) }
        guard counts.contains(where: { $0 > 0 }) else { return items }
        return zip(items, counts).enumerated()
            .sorted { lhs, rhs in lhs.element.1 != rhs.element.1 ? lhs.element.1 > rhs.element.1 : lhs.offset < rhs.offset }
            .map(\.element.0)
    }

    func filteredItems(_ binding: WorkflowKeywordBinding, output: ScriptFilterOutput, text: String, mode: AlfredResultsMatchMode, limit: Int) -> [SearchItem] {
        let matches = AlfredResultsFilter.filter(output.items.filter(Self.keepsScriptItem), query: text, mode: mode, fixedOrder: true) { $0.match ?? $0.title }
        return matches.prefix(limit).enumerated().map { index, match in
            makeItem(binding, scriptItem: match.element, index: index, sessionVariables: output.variables)
        }
    }

    /// 실행 전에 낼 중간 결과: 같은 바인딩의 이전 결과가 보이면 그것, 아니면 실행 중 안내 줄
    private func interimItems(_ binding: WorkflowKeywordBinding, input: AlfredScriptFilterInput, argument: String) -> [SearchItem] {
        let prefix = "wf:\(binding.workflow.id):\(binding.object.uid):"
        let skipped: Set<String> = [prefix + Self.runningUID, prefix + "placeholder", prefix + "error"]
        let previous = dependencies.launcher.visibleItems.filter { $0.id.hasPrefix(prefix) && !skipped.contains($0.id) }
        if !previous.isEmpty { return previous }
        return [runningItem(binding, input: input, argument: argument)]
    }

    private func runningItem(_ binding: WorkflowKeywordBinding, input: AlfredScriptFilterInput, argument: String) -> SearchItem {
        let title = AlfredTemplate.substitute(Self.title(input.title, binding: binding), query: argument)
        let subtitle = input.runningSubtitle.isEmpty ? Self.defaultRunningSubtitle : AlfredTemplate.substitute(input.runningSubtitle, query: argument)
        return makeItem(binding, uid: Self.runningUID, title: title, subtitle: subtitle, arg: [], valid: false, autocomplete: nil)
    }

    // MARK: - 디버그 로그

    private func debug(_ binding: WorkflowKeywordBinding, _ kind: WorkflowDebugLog.Kind, level: WorkflowDebugLog.Level = .interesting, _ message: String) {
        WorkflowDebugLog.shared.record(workflowID: binding.workflow.id, objectUID: binding.object.uid, objectName: "Script Filter", kind: kind, level: level, message)
    }

    private func recordRun(_ binding: WorkflowKeywordBinding, result: ScriptRunResult) {
        guard WorkflowDebugLog.shared.isEnabled(binding.workflow.id) else { return }
        debug(binding, .info, level: .all, "exit \(result.exitCode)\(result.timedOut ? " (시간 초과)" : "") · \(Int(result.duration * 1000)) ms")
        if !result.stderr.isEmpty { debug(binding, .stderr, result.stderr) }
        if !result.stdout.isEmpty { debug(binding, .stdout, level: .all, result.stdout) }
    }

    static func describe(_ variables: [String: String]) -> String {
        variables.keys.sorted().map { "\($0)=\(variables[$0] ?? "")" }.joined(separator: ", ")
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}
