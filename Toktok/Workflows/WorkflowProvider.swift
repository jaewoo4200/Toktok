import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// Alfred 워크플로 키워드 프로바이더. 켜진 워크플로의 입력 객체 키워드를 SearchCoordinator 에 등록하고, `.keyword` 모드에서
/// 객체 종류별로 결과를 만든다.
///
/// 계약:
/// - Keyword 입력: 항목 하나 (title/subtext 의 `{query}` 치환, arg = 입력). 인자 필수인데 입력이 없으면 안내 줄(무효), "인자 없음"인데 입력이 있으면 결과 없음.
/// - Script Filter: 스크립트를 돌려 JSON/XML 을 파싱한다 (`WorkflowProvider+ScriptFilter.swift`). 인자 필수 + 입력 없음 → 안내 줄.
///   글자마다 프로세스를 띄우지 않도록 queue delay 를 기다린다. Queue Mode "Wait for previous"(1)는 입력이 바뀌어도 실행 중인 스크립트를
///   죽이지 않고 끝난 뒤 최신 입력으로 한 번 더 돌린다(그 사이 앞 실행의 결과를 중간 결과로 보인다). "Terminate previous"(2)는 죽인다.
///   첫 결과 전에는 실행 중 안내 줄(runningsubtext)을, 같은 바인딩의 이전 결과가 보이고 있으면 그것을 먼저 낸다.
///   "Alfred filters results" 면 한 번 돌린 결과를 60초 캐시하고 톡톡이 거른다.
/// - List Filter: 고정 목록을 질의로 거른다 (fixedorder 면 순서 유지).
/// - File Filter: mdfind 로 Spotlight 검색 (필드·범위·종류 반영), arg = 경로.
/// - 키워드만 친 상태의 안내 줄(인자 필수 Keyword 의 빈 입력, 스크립트·목록·파일 필터의 인자 대기)은 무효 항목이고 autocomplete 가 "키워드 " 라
///   ↩/Tab 이 인자 입력으로 넘어간다.
/// - 기본 검색의 키워드 접두 안내 줄 (Alfred 처럼 'remi' → remind, 'na' → nae·naf …): `hintItems(for:)` 참고.
/// - 결과 항목: kind .other, id "wf:<workflow>:<object>:<uid>", payload 는 WorkflowPayload 참고. 아이콘은 스크립트가 준 것, 없으면 입력 객체의 아이콘(`<uid>.png`),
///   그것도 없으면 워크플로 아이콘. 워크플로 폴더 기준 상대 경로를 이미지 데이터로 싣는다.
/// - rerun·uid 학습·cache·세션 variables 는 `WorkflowProvider+ScriptFilter.swift` 참고.
@MainActor
final class WorkflowProvider: StreamingSearchProvider, KeywordSearchProvider {
    let id = "workflows"
    let store: WorkflowStore
    /// 항목 ID → 학습 선택 횟수. 안내 줄이 상한보다 많을 때 고르는 순서에 쓴다 (최종 순서는 코디네이터의 Ranker 가 다시 매긴다).
    let usageCount: @MainActor (String) -> Int
    /// 이미지 아이콘 캐시 (경로 → PNG 데이터)
    private var iconCache: [String: Data] = [:]
    /// 읽어 보니 없던 객체 아이콘 경로 (`<uid>.png`). 키 입력마다 디스크를 다시 보지 않게.
    private var missingIcons: Set<String> = []
    /// 아이콘 캐시를 채울 때의 `WorkflowStore.revision`. 목록을 다시 읽으면(설치·삭제 포함) 두 캐시를 비운다.
    private var iconCacheRevision: Int?
    /// "Alfred filters results" 스크립트 필터의 결과 캐시
    var filterCache: [String: (output: ScriptFilterOutput, at: Date)] = [:]
    static let filterCacheLifetime: TimeInterval = 60
    /// 바깥 세계(스크립트 실행, 시간, 런처). 테스트는 가짜를 넣는다.
    let dependencies: WorkflowProviderDependencies
    /// 스크립트 필터 바인딩별 실행 줄 (Queue Mode "Wait for previous", workflows-5)
    var scriptFilterLanes: [String: ScriptFilterRunLane<ScriptFilterJob, ScriptFilterRunOutcome>] = [:]
    /// 스크립트가 `cache.seconds` 로 남긴 결과 (바인딩 + 인자별, workflows-12)
    var scriptOutputCache: [String: (output: ScriptFilterOutput, at: Date)] = [:]
    /// rerun 으로 다시 돌릴 바인딩 → (인자, 세션 변수) (workflows-11). 다음 같은 인자의 검색이 꺼내 쓴다.
    var pendingReruns: [String: (argument: String, variables: [String: String])] = [:]
    /// 바인딩별 rerun 타이머
    var rerunTasks: [String: Task<Void, Never>] = [:]
    /// 런처 닫힘을 기다리는 세션 정리(rerun·세션 변수)를 걸어 두었는지
    var rerunHideObserverArmed = false
    /// 스크립트 필터 출력의 세션 variables (바인딩별, 런처를 닫을 때까지 같은 바인딩의 다음 실행에 넘긴다, workflows-11)
    var sessionVariables: [String: [String: String]] = [:]
    /// 엔진이 이어서 연 입력 객체 (workflows-17)
    var activeChain: ActiveChain?

    /// 키워드 접두 안내 줄: 이 글자 수부터 낸다 (한 글자로는 내지 않는다)
    static let hintMinimumLength = 2
    /// 키워드 접두 안내 줄: 질의 하나에 이만큼까지
    static let hintLimit = 8
    /// 키워드 접두 안내 줄의 종류 우선순위 (폴더와 같은 급). Ranker 는 같은 매칭 종류 안에서 `0.25 × 우선순위/100` 을 더하고
    /// 접두 일치 점수 띠의 폭은 0.10 이다. 그래서 같은 접두로 맞은 앱(100, 차이 0.10)보다는 늘 아래다. 환경설정 패널(90, 차이 0.075)은
    /// 패널 이름이 아주 길고 키워드가 질의와 거의 같으면 넘을 수 있다. 시스템 명령(85)·연락처·설정(70)은 우선순위로 앞서지만 차이가 작아
    /// 이름 길이에 따라 뒤집힐 수 있다. 파일(40)은 차이 0.05 라 대개 아래다.
    static let hintKindPriority = 60
    /// 키워드 접두 안내 줄의 항목 uid (id "wf:<workflow>:<object>:⟨hint⟩"). 스크립트·목록 필터 항목 uid 와 겹치지 않게(학습 ID 가 섞이지 않게) 꺾쇠를 붙인다.
    static let hintUID = "⟨hint⟩"

    /// - Parameter usageCount: 항목 ID 의 학습 선택 횟수 (AppDelegate 는 코디네이터와 같은 UsageStore 를 넘긴다. 테스트는 주입한다).
    /// - Parameter dependencies: 스크립트 실행·시간·런처 (기본은 실제 것, 테스트는 가짜).
    init(store: WorkflowStore, usageCount: @escaping @MainActor (String) -> Int, dependencies: WorkflowProviderDependencies? = nil) {
        self.store = store
        self.usageCount = usageCount
        self.dependencies = dependencies ?? .live
        // 엔진이 액션 뒤의 입력 객체로 이어 갈 때 런처가 그 객체를 받게 한다 (workflows-17)
        self.dependencies.launcher.chainHandler = { [weak self] request in self?.beginChain(request) }
    }

    // MARK: - 이어지는 입력 객체 (workflows-17)

    /// 엔진이 이어서 연 입력 객체. 런처가 닫히거나 다른 객체로 이어지면 바뀐다.
    struct ActiveChain: Equatable {
        let workflowID: String
        let objectUID: String
        /// 검색창에 채운 키워드 (객체 키워드, 키워드가 없는 객체면 `chainKeyword`)
        let keyword: String
        /// 앞 객체까지의 세션 변수 (그 객체의 스크립트 환경과 결과 항목에 이어 준다)
        let variables: [String: String]
        /// 클립보드·선택 텍스트에서 시작한 흐름 (결과 항목에 민감 표식)
        var isSensitive = false
    }

    /// 키워드가 없는 입력 객체를 이어서 열 때 검색창에 채우는 표식 키워드. 이어진 동안만 등록한다.
    static let chainKeyword = "⤷"

    /// 엔진이 입력 객체로 이어 가려 한다: 그 객체를 받을 검색창 글자 ("키워드 인자" 또는 "⤷ 인자"). 받을 수 없으면 nil.
    func beginChain(_ request: WorkflowChainRequest) -> String? {
        guard let workflow = store.workflow(id: request.workflowID), store.isEnabled(workflow),
              let object = workflow.workflow.object(uid: request.objectUID), let traits = object.config.keywordInputTraits else { return nil }
        let keyword = store.keywordBindings(of: workflow).first { $0.objectUID == object.uid }?.keyword
        let chain = ActiveChain(workflowID: workflow.id, objectUID: object.uid, keyword: keyword ?? Self.chainKeyword, variables: request.variables, isSensitive: request.isSensitive)
        activeChain = chain
        dependencies.launcher.whenHidden { [weak self] in
            if self?.activeChain == chain { self?.activeChain = nil }
        }
        DebugLog.log("workflow chain → \(workflow.name) \(object.config.displayName) \(object.uid.prefix(8)) keyword=\(keyword ?? "(표식)")")
        WorkflowDebugLog.shared.record(workflowID: workflow.id, objectUID: object.uid, objectName: object.config.displayName, kind: .info, "런처에서 이어서 엶")
        let separator = keyword == nil || traits.withSpace ? " " : ""
        return chain.keyword + separator + request.arg
    }

    /// 지금 이어진 객체가 이 바인딩이면 그 세션 변수
    func chainVariables(for binding: WorkflowKeywordBinding) -> [String: String] {
        guard let chain = activeChain, chain.workflowID == binding.workflow.id, chain.objectUID == binding.object.uid else { return [:] }
        return chain.variables
    }

    var keywords: Set<String> {
        var all = store.enabledKeywords
        if activeChain?.keyword == Self.chainKeyword { all.insert(Self.chainKeyword) }
        return all
    }
    /// 기본 검색에서 키워드 접두 안내 줄을 낸다
    var respondsOutsideKeywordMode: Bool { true }
    /// 키워드만 친 질의("na")에서도 같은 글자로 시작하는 다른 키워드("nae", "naf" …)의 안내 줄을 낸다
    var searchesBareKeywordAsPlainQuery: Bool { true }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int {
        if case .keyword = mode { return 0 }
        return Self.hintMinimumLength
    }

    /// 항목이 키워드 접두 안내 줄인지
    static func isHint(_ item: SearchItem) -> Bool {
        item.payload[WorkflowPayload.hint] == "1"
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        await search(query, limit: limit, partial: { _ in })
    }

    /// 스크립트 필터가 도는 동안 실행 중 안내 줄·앞 실행의 결과를 `partial` 로 먼저 낸다 (workflows-4, 5)
    func search(_ query: ParsedQuery, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem] {
        switch query.mode {
        case .keyword(let keyword):
            return await keywordModeItems(keyword: keyword, text: query.text, raw: query.raw, limit: limit, partial: partial)
        case .default:
            let hints = hintItems(for: query)
            let glued = await gluedKeywordItems(for: query, limit: limit, partial: { partial(hints + $0) })
            return hints + glued
        case .files:
            return []
        }
    }

    private func keywordModeItems(keyword: String, text: String, raw: String, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem] {
        var bindings = store.bindings(for: keyword)
        // 키워드가 없는 입력 객체를 이어서 연 상태 (표식 키워드)
        if keyword == Self.chainKeyword, let chain = activeChain, chain.keyword == Self.chainKeyword,
           let workflow = store.workflow(id: chain.workflowID), let object = workflow.workflow.object(uid: chain.objectUID) {
            bindings = [WorkflowKeywordBinding(workflow: workflow, object: object, keyword: Self.chainKeyword)]
        }
        guard !bindings.isEmpty else { return [] }
        var items: [SearchItem] = []
        for binding in bindings {
            if Task.isCancelled { return [] }
            // 중간 결과는 프로바이더 전체의 스냅샷이어야 한다: 앞 바인딩의 결과 + 이 바인딩의 중간 결과
            let done = items
            items += await search(binding, text: text, raw: raw, limit: limit, partial: { partial(done + $0) })
        }
        return items
    }

    private func search(_ binding: WorkflowKeywordBinding, text: String, raw: String, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem] {
        switch binding.object.config {
        case .keyword(let input):
            return keywordItems(binding, input: input, text: text)
        case .scriptFilter(let input):
            return await scriptFilterItems(binding, input: input, text: text, raw: raw, limit: limit, partial: partial)
        case .listFilter(let input):
            return listFilterItems(binding, input: input, text: text, limit: limit)
        case .fileFilter(let input):
            return await fileFilterItems(binding, input: input, text: text, limit: limit)
        default:
            return []
        }
    }

    // MARK: - 공백 없이 붙여 쓴 인자 (withspace=false, leftovers-10)

    /// `withspace` 가 꺼진 키워드에 인자를 붙여 친 질의("g" + "foo" = "gfoo"): 그 바인딩을 나머지 글자를 인자로 돌린다.
    /// QueryParser 는 공백으로 키워드를 가르므로 기본 검색으로 들어온다. 항목은 질의 전체를 매칭 키로 삼아 맨 위에 오게 한다.
    func gluedKeywordItems(for query: ParsedQuery, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem] {
        let raw = query.text
        guard !raw.isEmpty, !raw.contains(where: \.isNewline) else { return [] }
        var items: [SearchItem] = []
        for binding in gluedBindings(for: raw) {
            if Task.isCancelled { return [] }
            let remainder = String(raw.dropFirst(binding.keyword.count))
            // 기본 검색에는 실행 중 안내 줄을 내지 않는다 (앱·파일 결과를 가리지 않게)
            let found = await search(binding, text: remainder, raw: query.raw, limit: limit, partial: { _ in })
            items += Self.rankedBelowExactMatches(found, raw: raw, binding: binding)
        }
        return items
    }

    /// 질의가 그 키워드로 시작하고 더 긴, withspace 가 꺼진 키워드 바인딩들
    private func gluedBindings(for raw: String) -> [WorkflowKeywordBinding] {
        let lowered = raw.lowercased()
        var result: [WorkflowKeywordBinding] = []
        for installed in store.enabledWorkflows {
            for keywordBinding in store.keywordBindings(of: installed) {
                let keyword = keywordBinding.keyword
                guard lowered.count > keyword.count, lowered.hasPrefix(keyword.lowercased()),
                      let object = installed.workflow.object(uid: keywordBinding.objectUID),
                      let traits = object.config.keywordInputTraits, !traits.withSpace else { continue }
                // 한 객체에 키워드가 여럿('g||go')이면 가장 긴 키워드 하나만 (같은 항목 ID 로 겹치지 않게)
                if let index = result.firstIndex(where: { $0.workflow.id == installed.id && $0.object.uid == object.uid }) {
                    if keyword.count > result[index].keyword.count { result[index] = WorkflowKeywordBinding(workflow: installed, object: object, keyword: keyword) }
                    continue
                }
                result.append(WorkflowKeywordBinding(workflow: installed, object: object, keyword: keyword))
            }
        }
        return result
    }

    /// 기본 검색 랭킹에서 보이되 질의와 정확히 맞는 앱·파일보다 위로 오지 않게: 매칭 키는 "질의 워크플로이름"(질의가 접두로 맞음),
    /// 종류 우선순위는 안내 줄과 같은 `hintKindPriority`
    private static func rankedBelowExactMatches(_ items: [SearchItem], raw: String, binding: WorkflowKeywordBinding) -> [SearchItem] {
        items.map { item in
            var copy = item
            copy.matchKeys = ["\(raw) \(binding.workflow.name)"]
            copy.kindPriority = hintKindPriority
            return copy
        }
    }

    // MARK: - 키워드 접두 안내 줄 (기본 검색)

    /// 기본 검색에서 질의로 시작하는 워크플로 키워드마다 안내 줄 하나 (Alfred 처럼 키워드 일부 'remi' 만 쳐도 remind 가 보인다).
    ///
    /// - 질의가 공백 없는 한 토큰(두 글자 이상)일 때만. 끝에 공백을 쳤으면 내지 않는다.
    /// - 켜진 워크플로의 키워드 바인딩(`{var:…}` 치환 뒤) 중 질의로 시작하고(대소문자 무시) 질의와 같지 않은 것. 키워드를 정확히 친 경우("na")는
    ///   키워드 모드 결과가 따로 나오고, 여기서는 같은 글자로 시작하는 다른 키워드("nae", "naf" …)만 낸다.
    ///   공백 든 키워드, 그리고 예약어(`QueryParser.reservedKeywords`)와 같고 withspace 가 켜진 키워드는 뺀다 (채워 줘도 그 키워드로 검색되지 않는다).
    /// - 제목은 입력 객체의 안내 제목(`{query}` 는 "…"), 비면 워크플로 이름. 부제는 "키워드 · 부제(없으면 실행 중 부제, 워크플로 이름)".
    /// - ↩: 인자 없는 Keyword 입력은 바로 실행(빈 인자). 그 밖(인자 필요·선택, 스크립트·목록·파일 필터)은 무효 항목이라 autocomplete
    ///   "키워드 " (withspace 가 꺼져 있으면 "키워드") 를 검색창에 채운다. 필터는 결과를 보여 줘야 하므로 인자 없음이어도 채운다. Tab 은 늘 채운다.
    /// - 질의당 `hintLimit` 개까지: 학습 횟수 많은 순 → 키워드 짧은 순 → 워크플로 이름 순으로 고른다. 최종 순서는 코디네이터의 Ranker 가
    ///   `matchKeys = [키워드]`(접두 일치) 와 `hintKindPriority` 로 다시 매긴다.
    func hintItems(for query: ParsedQuery) -> [SearchItem] {
        let token = query.text
        guard query.mode == .default, token.count >= Self.hintMinimumLength, !token.contains(where: \.isWhitespace),
              query.raw.last?.isWhitespace != true else { return [] }
        let prefix = token.lowercased()

        struct Candidate {
            var binding: WorkflowKeywordBinding
            var traits: AlfredKeywordInputTraits
            var uses: Int
            var isPrimary: Bool
        }
        var candidates: [Candidate] = []
        for installed in store.enabledWorkflows {
            let allBindings = store.keywordBindings(of: installed)
            for keywordBinding in allBindings {
                let keyword = keywordBinding.keyword.lowercased()
                // 공백 든 키워드는 첫 토큰만 키워드로 읽혀 채워 줘도 닿지 못한다
                guard keyword.hasPrefix(prefix), keyword != prefix, !keyword.contains(where: \.isWhitespace),
                      let object = installed.workflow.object(uid: keywordBinding.objectUID),
                      let traits = object.config.keywordInputTraits else { continue }
                // 예약어(open/find/in)는 "키워드 " 를 채우면 파일 검색이 된다. withspace 가 꺼져 공백 없이 "find" 를 채우는 키워드는 키워드로 닿으므로 남긴다.
                if traits.withSpace, QueryParser.reservedKeywords.contains(keyword) { continue }
                let binding = WorkflowKeywordBinding(workflow: installed, object: object, keyword: keywordBinding.keyword)
                let isPrimary = allBindings.first { $0.objectUID == object.uid }?.keyword == keywordBinding.keyword
                candidates.append(Candidate(binding: binding, traits: traits, uses: usageCount(Self.hintID(binding, isPrimaryKeyword: isPrimary)), isPrimary: isPrimary))
            }
        }
        guard !candidates.isEmpty else { return [] }

        candidates.sort { a, b in
            if a.uses != b.uses { return a.uses > b.uses }
            if a.binding.keyword.count != b.binding.keyword.count { return a.binding.keyword.count < b.binding.keyword.count }
            let byName = a.binding.workflow.name.localizedStandardCompare(b.binding.workflow.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            if a.binding.keyword != b.binding.keyword { return a.binding.keyword < b.binding.keyword }
            return a.binding.object.uid < b.binding.object.uid
        }
        if candidates.count > Self.hintLimit {
            DebugLog.log("workflow hints (\(token.count)자): \(candidates.count) keywords, showing \(Self.hintLimit) (dropped \(candidates.count - Self.hintLimit))")
        }
        return candidates.prefix(Self.hintLimit).map { hintItem($0.binding, traits: $0.traits, isPrimaryKeyword: $0.isPrimary) }
    }

    /// 안내 줄의 항목 ID ("wf:<workflow>:<object>:⟨hint⟩"). 한 객체의 둘째 이후 키워드('a||b' 의 b)는 "⟨hint⟩:b" 로 나눈다
    /// (첫 키워드는 예전 ID 그대로라 쌓인 학습이 이어진다).
    static func hintID(_ binding: WorkflowKeywordBinding, isPrimaryKeyword: Bool = true) -> String {
        "wf:\(binding.workflow.id):\(binding.object.uid):\(hintUID(binding, isPrimaryKeyword: isPrimaryKeyword))"
    }

    static func hintUID(_ binding: WorkflowKeywordBinding, isPrimaryKeyword: Bool) -> String {
        isPrimaryKeyword ? hintUID : "\(hintUID):\(binding.keyword)"
    }

    private func hintItem(_ binding: WorkflowKeywordBinding, traits: AlfredKeywordInputTraits, isPrimaryKeyword: Bool) -> SearchItem {
        let title = AlfredTemplate.substitute(traits.title.isEmpty ? binding.workflow.name : traits.title, query: "…")
        var detail = traits.subtitle
        if detail.isEmpty { detail = Self.runningSubtitle(of: binding.object.config) }
        // 제목이 이미 워크플로 이름이면 부제에 되풀이하지 않는다
        if detail.isEmpty, !traits.title.isEmpty { detail = binding.workflow.name }
        detail = AlfredTemplate.substitute(detail, query: "…")
        let subtitle = detail.isEmpty ? binding.keyword : "\(binding.keyword) · \(detail)"

        // 인자 없는 Keyword 입력만 ↩ 로 바로 실행한다. 필터는 결과 목록을 보여 줘야 하니 키워드를 채운다.
        var runsDirectly = false
        if case .keyword(let input) = binding.object.config, input.argument == .none { runsDirectly = true }

        var item = makeItem(binding, uid: Self.hintUID(binding, isPrimaryKeyword: isPrimaryKeyword), title: title, subtitle: subtitle, arg: [], valid: runsDirectly, autocomplete: nil)
        item.payload[WorkflowPayload.autocomplete] = binding.keyword + (traits.withSpace ? " " : "")
        item.payload[WorkflowPayload.hint] = "1"
        item.matchKeys = [binding.keyword]
        item.kindPriority = Self.hintKindPriority
        return item
    }

    private static func runningSubtitle(of config: AlfredObjectConfig) -> String {
        switch config {
        case .scriptFilter(let input): return input.runningSubtitle
        case .listFilter(let input): return input.runningSubtitle
        default: return ""
        }
    }

    // MARK: - Keyword

    private func keywordItems(_ binding: WorkflowKeywordBinding, input: AlfredKeywordInput, text: String) -> [SearchItem] {
        if text.isEmpty {
            // 인자가 필수면 안내만(↩ 는 "키워드 " 를 채워 인자 입력으로), 아니면 빈 인자로 실행할 수 있는 항목. Tab 은 둘 다 "키워드 ".
            let valid = input.argument != .required
            return [makeItem(binding, uid: "keyword", title: Self.title(input.title, binding: binding), subtitle: input.subtitle, arg: [], valid: valid, autocomplete: "")]
        }
        guard input.argument != .none else { return [] }
        let title = AlfredTemplate.substitute(Self.title(input.title, binding: binding), query: text)
        let subtitle = AlfredTemplate.substitute(input.subtitle, query: text)
        return [makeItem(binding, uid: "keyword", title: title, subtitle: subtitle, arg: [text], valid: true, autocomplete: nil)]
    }

    /// 안내 줄 제목이 비어 있으면 워크플로 이름
    static func title(_ title: String, binding: WorkflowKeywordBinding) -> String {
        title.isEmpty ? binding.workflow.name : title
    }

    // MARK: - List Filter

    private func listFilterItems(_ binding: WorkflowKeywordBinding, input: AlfredListFilterInput, text: String, limit: Int) -> [SearchItem] {
        if text.isEmpty, input.argument == .required {
            return [placeholderItem(binding, title: Self.title(input.title, binding: binding), subtitle: input.subtitle)]
        }
        if !text.isEmpty, input.argument == .none { return [] }
        let matches = AlfredResultsFilter.filter(input.items, query: text, mode: .exactFromStartOrWhitespace, fixedOrder: input.fixedOrder) { $0.matchText }
        let imagesFolder = binding.workflow.folder.appendingPathComponent("List Filter Images", isDirectory: true)
        return matches.prefix(limit).enumerated().map { index, match in
            let item = match.element
            var icon: IconHint = objectIcon(binding)
            if !item.imageFile.isEmpty {
                let path = item.imageFile.hasPrefix("/") ? item.imageFile : imagesFolder.appendingPathComponent(item.imageFile).path
                icon = imageIcon(path) ?? icon
            }
            return makeItem(
                binding,
                uid: item.uid.isEmpty ? "list\(index)" : item.uid,
                title: item.title,
                subtitle: item.subtitle,
                arg: [item.arg],
                valid: true,
                autocomplete: nil,
                icon: icon,
                variables: item.variables
            )
        }
    }

    // MARK: - 항목 만들기

    /// 인자를 기다리는 안내 줄. autocomplete "키워드 " 라 "키워드" 만 친 상태의 ↩/Tab 이 공백을 넣어 인자 입력으로 넘어간다 (이미 "키워드 " 면 그대로).
    func placeholderItem(_ binding: WorkflowKeywordBinding, title: String, subtitle: String) -> SearchItem {
        makeItem(binding, uid: "placeholder", title: title, subtitle: subtitle.isEmpty ? "이어서 입력하세요" : subtitle, arg: [], valid: false, autocomplete: "")
    }

    func errorItem(_ binding: WorkflowKeywordBinding, title: String, subtitle: String) -> SearchItem {
        makeItem(binding, uid: "error", title: title, subtitle: subtitle, arg: [], valid: false, autocomplete: nil, icon: .systemSymbol("exclamationmark.triangle"))
    }

    func makeItem(_ binding: WorkflowKeywordBinding, scriptItem item: ScriptFilterItem, index: Int, sessionVariables: [String: String]) -> SearchItem {
        var variables = sessionVariables
        for (key, value) in item.variables { variables[key] = value }
        var mods: [String: Any] = [:]
        for (key, mod) in item.mods {
            var entry: [String: Any] = [:]
            if let arg = mod.arg { entry["arg"] = arg }
            if let subtitle = mod.subtitle { entry["subtitle"] = subtitle }
            if let valid = mod.valid { entry["valid"] = valid }
            if let modVariables = mod.variables { entry["variables"] = modVariables }
            // 수정키를 누르는 동안 바꿔 보일 아이콘 (workflows-10). 상대 이미지 경로는 워크플로 폴더 기준 절대 경로로.
            if let modIcon = mod.icon { entry["icon"] = Self.modIconPayload(modIcon, workflow: binding.workflow) }
            mods[key] = entry
        }
        var payload: [String: String] = [:]
        if !mods.isEmpty { payload[WorkflowPayload.mods] = WorkflowPayload.encode(mods) }
        if let copy = item.copyText { payload[WorkflowPayload.copyText] = copy }
        if let large = item.largeTypeText { payload[WorkflowPayload.largeTypeText] = large }
        // ⌘L 큰 글자(공용 LargeTypeAction): text.largetype, 없으면 arg (Alfred 의 기본 동작). 둘 다 없으면 제목.
        let largeType = item.largeTypeText ?? ScriptFilterItem.join(item.arg ?? [])
        if !largeType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { payload[LargeTypePayload.text] = largeType }
        if let quickLook = item.quickLookURL { payload[WorkflowPayload.quickLookURL] = quickLook }
        if let uid = item.uid { payload[WorkflowPayload.itemUID] = uid }

        let icon: IconHint
        if let scriptIcon = item.icon {
            icon = resolveIcon(scriptIcon, workflow: binding.workflow)
        } else {
            icon = objectIcon(binding)
        }
        return makeItem(
            binding,
            uid: item.uid ?? "item\(index)",
            title: item.title,
            subtitle: item.subtitle,
            arg: item.arg ?? [],
            valid: item.valid,
            autocomplete: item.autocomplete,
            icon: icon,
            variables: variables,
            extraPayload: payload,
            path: Self.filePath(of: item)
        )
    }

    /// type "file"/"file:skipcheck" 항목의 파일 경로 (첫 arg, ~ 펼침). 파일 항목이 아니거나 arg 가 없으면 nil (workflows-7)
    static func filePath(of item: ScriptFilterItem) -> String? {
        guard item.isFile, let first = item.arg?.first?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty else { return nil }
        return (first as NSString).expandingTildeInPath
    }

    /// 결과에 남길 항목인지: type "file" 은 파일이 있어야 한다 ("file:skipcheck" 와 그 밖의 항목은 확인하지 않는다)
    static func keepsScriptItem(_ item: ScriptFilterItem) -> Bool {
        guard item.type == "file" else { return true }
        guard let path = filePath(of: item) else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    /// mods.icon 을 payload 에 싣는 모양: {"type": "image|fileicon|filetype", "path": 절대 경로 또는 UTI}
    static func modIconPayload(_ icon: ScriptFilterIcon, workflow: InstalledWorkflow) -> [String: String] {
        let expanded = (icon.path as NSString).expandingTildeInPath
        let path: String
        switch icon.kind {
        case .fileType: path = icon.path
        case .fileIcon: path = expanded
        case .image: path = expanded.hasPrefix("/") ? expanded : workflow.folder.appendingPathComponent(icon.path).path
        }
        return ["type": icon.kind.rawValue, "path": path]
    }

    func makeItem(
        _ binding: WorkflowKeywordBinding,
        uid: String,
        title: String,
        subtitle: String,
        arg: [String],
        valid: Bool,
        autocomplete: String?,
        icon: IconHint? = nil,
        variables: [String: String] = [:],
        extraPayload: [String: String] = [:],
        path: String? = nil
    ) -> SearchItem {
        var payload = extraPayload
        // 이어서 연 입력 객체면 앞 객체까지의 세션 변수를 깔고 항목 변수가 덮어쓴다
        let variables = chainVariables(for: binding).merging(variables) { _, item in item }
        if let chain = activeChain, chain.isSensitive, chain.workflowID == binding.workflow.id, chain.objectUID == binding.object.uid {
            payload[WorkflowPayload.sensitive] = "1"
        }
        payload[WorkflowPayload.workflowID] = binding.workflow.id
        payload[WorkflowPayload.objectUID] = binding.object.uid
        payload[WorkflowPayload.arg] = ScriptFilterItem.join(arg)
        payload[WorkflowPayload.args] = WorkflowPayload.encode(arg)
        payload[WorkflowPayload.valid] = valid ? "1" : "0"
        if !variables.isEmpty { payload[WorkflowPayload.variables] = WorkflowPayload.encode(variables) }
        if !valid { payload[WorkflowPayload.invalid] = "1" }
        if let autocomplete {
            // Tab(또는 무효 항목의 ↩)으로 검색창에 채울 전체 문자열: "키워드 자동완성"
            payload[WorkflowPayload.autocomplete] = "\(binding.keyword) \(autocomplete)"
        }
        payload[ActionRegistry.defaultActionPayloadKey] = WorkflowRunAction.actionID
        // ⌘L / "크게 보기": Alfred 처럼 `text.largetype`, 없으면 arg, 그것도 없으면 제목 (톡톡 공용 LargeTypeAction 이 이 키를 읽는다)
        let argString = ScriptFilterItem.join(arg)
        payload[LargeTypePayload.text] = extraPayload[WorkflowPayload.largeTypeText] ?? (argString.isEmpty ? title : argString)
        return SearchItem(
            id: "wf:\(binding.workflow.id):\(binding.object.uid):\(uid)",
            title: title,
            subtitle: subtitle.isEmpty ? nil : subtitle,
            kind: .other,
            path: path,
            matchKeys: [title],
            icon: icon ?? objectIcon(binding),
            payload: payload,
            kindPriority: 100
        )
    }

    // MARK: - 아이콘

    private func workflowIcon(_ workflow: InstalledWorkflow) -> IconHint {
        if let path = workflow.iconPath, let icon = imageIcon(path) { return icon }
        return .systemSymbol("shippingbox")
    }

    /// 입력 객체의 아이콘: 워크플로 폴더의 `<객체 uid>.png` (Alfred 편집기에서 객체마다 붙인 그림). 없으면 워크플로 아이콘.
    /// 한 워크플로에 키워드가 여럿이면(Naver `na*` 42개) 안내 줄·결과가 객체마다 다른 아이콘으로 보인다.
    func objectIcon(_ binding: WorkflowKeywordBinding) -> IconHint {
        resetIconCachesIfStoreReloaded()
        let path = binding.workflow.folder.appendingPathComponent("\(binding.object.uid).png").path
        if !missingIcons.contains(path) {
            if let icon = imageIcon(path) { return icon }
            if missingIcons.count > 400 { missingIcons.removeAll() }
            missingIcons.insert(path)
        }
        return workflowIcon(binding.workflow)
    }

    private func resolveIcon(_ icon: ScriptFilterIcon, workflow: InstalledWorkflow) -> IconHint {
        let expanded = (icon.path as NSString).expandingTildeInPath
        switch icon.kind {
        case .fileIcon:
            return .fileAtPath(expanded)
        case .fileType:
            if let type = UTType(icon.path), let data = Self.pngData(NSWorkspace.shared.icon(for: type)) {
                return .imageData(data)
            }
            return workflowIcon(workflow)
        case .image:
            let path = expanded.hasPrefix("/") ? expanded : workflow.folder.appendingPathComponent(icon.path).path
            return imageIcon(path) ?? workflowIcon(workflow)
        }
    }

    /// 이미지 파일을 PNG 데이터로 (한 번 읽어 캐시). 없거나 이미지가 아니면 nil.
    private func imageIcon(_ path: String) -> IconHint? {
        resetIconCachesIfStoreReloaded()
        if let cached = iconCache[path] { return .imageData(cached) }
        guard let image = NSImage(contentsOfFile: path), let data = Self.pngData(image) else { return nil }
        if iconCache.count > 400 { iconCache.removeAll() }
        iconCache[path] = data
        return .imageData(data)
    }

    /// 워크플로 목록을 다시 읽었으면(설정 창 "다시 읽기", 설치·삭제, 경로 변경) 아이콘 캐시와 "없던 아이콘" 캐시를 비운다 (바뀐·새로 생긴 그림을 다시 읽게)
    private func resetIconCachesIfStoreReloaded() {
        guard iconCacheRevision != store.revision else { return }
        iconCache.removeAll()
        missingIcons.removeAll()
        iconCacheRevision = store.revision
    }

    private static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
