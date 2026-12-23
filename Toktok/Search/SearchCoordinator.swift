import Foundation
import Observation
import ToktokCore

/// 검색 파이프라인의 중심. 질의 파싱 → 프로바이더 병렬 실행 → 공통 매칭/랭킹 → 결과 발행.
/// 입력이 바뀌면 이전 작업을 취소한다 (SPEC F-04). 결과는 프로바이더가 끝나는 대로, 그리고 `StreamingSearchProvider` 의 중간 결과가 오는 대로 점진적으로 갱신된다.
///
/// 발행 규칙:
/// - 새 질의의 첫 결과(비어 있지 않은 것)가 오면 이전 질의의 목록을 바로 바꾼다. 이전 질의의 항목이 새 질의의 결과인 것처럼 남아
///   ↩ 로 실행되는 일이 없게 한다. 그 첫 결과가 `staleGrace` 안에 오지 않으면 이전 목록을 비운다.
/// - 같은 질의 안에서는 빈 중간 결과로 목록을 비우지 않는다 (앱 프로바이더가 먼저 0개를 돌려줘도 Spotlight 를 기다린다).
/// - `resultsAreCurrent` 가 false 인 동안(이전 질의의 목록이 아직 보이는 짧은 틈) 뷰 모델은 실행·액션 목록 열기를 하지 않는다.
///   패널 높이는 `lastSettledResultCount` 로 검색이 끝날 때까지 유지해 키 입력마다 접혔다 펴지지 않게 한다.
///
/// 모드별 동작:
/// - `.default` / `.files`: 키워드 프로바이더를 뺀 모든 프로바이더를 돌리고 FuzzyMatcher + Ranker 로 순서를 매긴다.
///   `.default` 에서 결과가 비면 `FallbackSearchProvider` 의 항목(웹 검색)을 대신 보여준다.
///   파일 검색이 무의미한 질의(계산기 수식 등, `SearchPolicy.skipsFileSearch`)에서는 `FileSearchProvider` 를 부르지 않는다.
/// - `.keyword(k)`: k 를 등록한 `KeywordSearchProvider` 만 돌리고, 돌려준 순서를 그대로 쓴다 (명령 항목은 매칭 점수가 의미 없다).
/// - 경로 탐색 질의(`/`·`~` 로 시작, `SearchPolicy.isPathBrowseQuery`): `PathBrowseProvider` 만 돌리고 돌려준 순서(정렬 설정)를 그대로 쓴다. Fallback 없음.
/// - `find ` 질의(`fileIntent == .reveal`): 경로가 있는 결과의 ↩ 기본 액션을 Finder 에서 보기로 바꾼다 (`applyingFileIntent`).
@MainActor
@Observable
final class SearchCoordinator {
    private(set) var results: [RankedSearchItem] = []
    private(set) var query: ParsedQuery = ParsedQuery(raw: "", mode: .default, text: "")
    /// 진행 중인 프로바이더 수 (UI 스피너용)
    private(set) var pendingProviders = 0
    /// 지금 보이는 결과가 Fallback(웹 검색) 항목인지
    private(set) var isShowingFallback = false

    private let providers: [SearchProvider]
    private let fallbackProvider: FallbackSearchProvider?
    private let usageStore: UsageStore
    private let settings: SettingsStore
    private var currentTask: Task<Void, Never>?
    private var generation = 0
    /// `results` 가 어느 세대의 질의에서 나왔는지. `generation` 과 같으면 지금 질의의 결과다.
    private var resultsGeneration = 0
    /// 지금 보이는 결과가 현재 질의의 것인지. false 면 이전 질의의 목록이 잠시 남아 있는 상태다 (첫 결과 도착 전).
    var resultsAreCurrent: Bool { resultsGeneration == generation }
    /// 마지막으로 끝난 검색의 결과 수. 다음 검색이 끝날 때까지 패널 높이를 이 줄 수 아래로 줄이지 않는다 (높이 깜빡임 방지).
    private(set) var lastSettledResultCount = 0
    /// 마지막 발행에서 키워드 항목(프로바이더가 정한 순서, 매칭 점수 없음)으로 들어온 항목 ID. 질의별 학습에서 뺀다.
    private var keywordItemIDs: Set<String> = []
    /// 새 질의의 첫 결과가 이 시간 안에 오지 않으면 이전 질의의 목록을 비운다.
    static let staleGrace: Duration = .milliseconds(100)
    private var staleClearTask: Task<Void, Never>?
    /// 사용 통계 (F-54). 빈 검색창에서 검색이 시작될 때(키 입력마다가 아니라 입력 묶음마다) "검색" 1회를 기록한다. nil 이면 기록하지 않는다.
    @ObservationIgnored var statistics: UsageStatistics?

    /// 직접 등록한 키워드들. `KeywordSearchProvider` 의 키워드는 따로 등록하지 않아도 합쳐진다.
    var keywords: Set<String> = []

    /// QueryParser 에 넘기는 전체 키워드 집합 (직접 등록 + 키워드 프로바이더). 설정 변경(웹 검색 키워드 편집)을 바로 반영하려고 매번 계산한다.
    var allKeywords: Set<String> {
        var all = keywords
        for provider in providers {
            if let keywordProvider = provider as? KeywordSearchProvider {
                all.formUnion(keywordProvider.keywords)
            }
        }
        return all
    }

    init(providers: [SearchProvider], usageStore: UsageStore, settings: SettingsStore) {
        self.providers = providers
        self.fallbackProvider = providers.lazy.compactMap { $0 as? FallbackSearchProvider }.first
        self.usageStore = usageStore
        self.settings = settings
    }

    func warmUp() async {
        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTask { @MainActor in await provider.warmUp() }
            }
        }
    }

    /// 입력이 바뀔 때마다 호출. 즉시 이전 작업을 취소하고 새 검색을 시작한다.
    func search(_ raw: String) {
        currentTask?.cancel()
        generation += 1
        let gen = generation
        let parsed = QueryParser.parse(raw, keywords: allKeywords)
        // 직전 질의가 실제 검색이었는지 (검색 묶음의 시작을 세는 데 쓴다)
        let wasActive = !query.isEmpty || query.keyword != nil
        query = parsed
        let startedAt = Date()
        DebugLog.log("search gen=\(gen) raw=\(DebugLog.sensitive(raw)) mode=\(parsed.mode)")

        staleClearTask?.cancel()
        staleClearTask = nil

        // 키워드만 친 경우("caf", "n")도 키워드 프로바이더에는 의미가 있다.
        guard !parsed.isEmpty || parsed.keyword != nil else {
            settle(with: [], generation: gen)
            return
        }

        let jobs = plan(for: parsed)
        guard !jobs.isEmpty else {
            settle(with: [], generation: gen)
            return
        }
        if !wasActive { statistics?.record(.search) }
        // 키워드 프로바이더가 늘린 한도(클립보드 뷰어 = 보관 개수)는 그 키워드 job 에만, 함께 도는 보통 검색 job 은 평소 한도 (리뷰 D 15)
        let keywordLimit = resultLimit(for: parsed)
        let plainLimit = max(settings.maxRankedResults, 1)
        pendingProviders = jobs.count
        let run = SearchRun(jobs: jobs)

        // 첫 결과가 늦으면(빠른 프로바이더가 모두 0개, Spotlight 만 남음) 이전 질의의 목록을 비운다.
        staleClearTask = Task { [weak self] in
            try? await Task.sleep(for: Self.staleGrace)
            guard !Task.isCancelled, let self, gen == self.generation, !self.resultsAreCurrent else { return }
            self.results = []
            self.resultsGeneration = gen
            self.keywordItemIDs = []
            self.isShowingFallback = false
        }

        currentTask = Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: (index: Int, items: [SearchItem]).self) { group in
                for (index, job) in jobs.enumerated() {
                    let limit = job.isKeyword && job.query.keyword != nil ? keywordLimit : plainLimit
                    group.addTask { @MainActor in
                        if Task.isCancelled { return (index, []) }
                        let items: [SearchItem]
                        if let streaming = job.provider as? StreamingSearchProvider {
                            items = await streaming.search(job.query, limit: limit) { [weak self] partialItems in
                                guard let self, gen == self.generation, !run.isFinished(index) else { return }
                                run.items[index] = partialItems
                                DebugLog.log("  provider \(job.provider.id) gen=\(gen) partial \(partialItems.count) items at \(Int(Date().timeIntervalSince(startedAt) * 1000)) ms")
                                self.republish(run, for: parsed, generation: gen, startedAt: startedAt, partial: true)
                            }
                        } else {
                            items = await job.provider.search(job.query, limit: limit)
                        }
                        DebugLog.log("  provider \(job.provider.id) gen=\(gen) → \(items.count) items in \(Int(Date().timeIntervalSince(startedAt) * 1000)) ms cancelled=\(Task.isCancelled)")
                        return (index, items)
                    }
                }
                for await (index, items) in group {
                    if Task.isCancelled || gen != self.generation { return }
                    run.items[index] = items
                    run.markFinished(index)
                    self.pendingProviders = max(0, self.pendingProviders - 1)
                    self.republish(run, for: parsed, generation: gen, startedAt: startedAt, partial: false)
                }
            }
            if gen == self.generation, self.pendingProviders != 0 {
                self.pendingProviders = 0
                self.republish(run, for: parsed, generation: gen, startedAt: startedAt, partial: false)
            }
        }
    }

    /// 프로바이더 하나에 보낼 질의. 키워드 항목(`isKeyword`)은 매칭 점수 없이 돌려준 순서대로 맨 위에 놓인다.
    private struct SearchJob {
        var provider: SearchProvider
        var query: ParsedQuery
        var isKeyword: Bool
    }

    /// 검색 한 번의 프로바이더별 결과 (작업 순서대로). 중간 결과(partial)는 그 자리의 배열을 통째로 바꾼다.
    @MainActor
    private final class SearchRun {
        var items: [[SearchItem]]
        let isKeyword: [Bool]
        private var finished: Set<Int> = []

        init(jobs: [SearchJob]) {
            items = Array(repeating: [], count: jobs.count)
            isKeyword = jobs.map(\.isKeyword)
        }

        func markFinished(_ index: Int) { finished.insert(index) }
        func isFinished(_ index: Int) -> Bool { finished.contains(index) }
    }

    /// 지금까지 모인 프로바이더별 결과를 합쳐(ID 중복은 먼저 온 작업 우선) 발행한다.
    private func republish(_ run: SearchRun, for parsed: ParsedQuery, generation gen: Int, startedAt: Date, partial: Bool) {
        var seen = Set<String>()
        var keywordItems: [SearchItem] = []
        var plainItems: [SearchItem] = []
        for (index, items) in run.items.enumerated() {
            for item in items where seen.insert(item.id).inserted {
                if run.isKeyword[index] { keywordItems.append(item) } else { plainItems.append(item) }
            }
        }
        // 빈 중간 결과(예: 파일 검색 중 앱 프로바이더가 먼저 0개를 돌려줌)로 목록을 비우면 키 입력마다 패널이 접혔다 펴진다.
        // 무언가 있거나 모든 프로바이더가 끝났을 때만 발행한다.
        guard !keywordItems.isEmpty || !plainItems.isEmpty || pendingProviders == 0 else { return }
        publish(keywordItems: keywordItems, plainItems: plainItems, for: parsed)
        DebugLog.log("  publish gen=\(gen) \(results.count) items pending=\(pendingProviders) partial=\(partial) at \(Int(Date().timeIntervalSince(startedAt) * 1000)) ms")
    }

    /// 모드별로 어떤 프로바이더에 어떤 질의를 보낼지 정한다.
    /// - `.keyword(k)` + 인자 있음: k 를 등록한 키워드 프로바이더만.
    /// - `.keyword(k)` + 인자 없음 ("nt", "caf"): 키워드 프로바이더 + 그 글자로 보통 검색 (키워드가 짧은 앱 이름 검색을 막지 않도록. Alfred 도 키워드 뒤 공백 전에는 보통 결과를 보여준다).
    ///   키워드 뒤에 공백까지 치면("caf ", 클립보드 뷰어 핫키가 여는 "clip ") 키워드를 확정한 것으로 보고 키워드 프로바이더만 부른다.
    ///   k 를 등록한 프로바이더는 키워드 질의만 받는다. `searchesBareKeywordAsPlainQuery` 면 보통 질의도 받는다 (워크플로: "na" 아래 "nae"·"naf" 안내 줄).
    /// - 낱말 키워드(`sharesQueryWithPlainSearch`: google, email, music …) + 글자·공백 ("google chrome", "google "): 키워드 프로바이더 +
    ///   원문 전체로 보통 검색. 키워드가 앱·파일 이름의 첫 낱말일 때 그 이름 검색을 삼키지 않게 한다 (순서는 `publish`).
    /// - `.default` / `.files`: 키워드 전용 프로바이더를 뺀 모든 프로바이더. 파일 검색이 무의미한 질의면 `FileSearchProvider` 는 뺀다.
    private func plan(for parsed: ParsedQuery) -> [SearchJob] {
        if SearchPolicy.isPathBrowseQuery(parsed) {
            return providers.compactMap { provider in
                provider is PathBrowseProvider ? SearchJob(provider: provider, query: parsed, isKeyword: true) : nil
            }
        }
        var jobs: [SearchJob] = []
        let keywordOnly = Self.isBareKeyword(parsed)
        let sharedText = sharedPlainText(for: parsed)
        let plainQuery: ParsedQuery
        if keywordOnly {
            plainQuery = ParsedQuery(raw: parsed.raw, mode: .default, text: parsed.keyword ?? "")
        } else if let sharedText {
            plainQuery = ParsedQuery(raw: parsed.raw, mode: .default, text: sharedText)
        } else {
            plainQuery = parsed
        }
        let runsPlain = parsed.keyword == nil || keywordOnly || sharedText != nil
        let skipsFileSearch = SearchPolicy.skipsFileSearch(for: plainQuery)
        for provider in providers {
            let keywordProvider = provider as? KeywordSearchProvider
            if let keyword = parsed.keyword, let keywordProvider, keywordProvider.keywords.contains(keyword) {
                if parsed.text.count >= provider.minimumQueryLength(for: parsed.mode) {
                    jobs.append(SearchJob(provider: provider, query: parsed, isKeyword: true))
                }
                guard keywordOnly, keywordProvider.searchesBareKeywordAsPlainQuery else { continue }
            }
            guard runsPlain else { continue }
            if let keywordProvider, !keywordProvider.respondsOutsideKeywordMode { continue }
            if skipsFileSearch, provider is FileSearchProvider { continue }
            if plainQuery.text.count >= provider.minimumQueryLength(for: plainQuery.mode) {
                jobs.append(SearchJob(provider: provider, query: plainQuery, isKeyword: provider is PinnedSearchProvider))
            }
        }
        return jobs
    }

    /// 키워드만 친 질의 ("caf", "google": 인자도 뒤 공백도 없음)
    private static func isBareKeyword(_ parsed: ParsedQuery) -> Bool {
        parsed.keyword != nil && parsed.text.isEmpty && parsed.raw.last?.isWhitespace != true
    }

    /// 낱말 키워드 뒤에 글자나 공백이 붙은 질의면 보통 검색에 쓸 원문 전체("google chrome", "google " → "google"), 아니면 nil.
    /// 그 키워드를 등록한 프로바이더 가운데 하나라도 `sharesQueryWithPlainSearch` 면 해당한다. 키워드만 친 질의는 기존 경로(`isBareKeyword`)다.
    private func sharedPlainText(for parsed: ParsedQuery) -> String? {
        guard let keyword = parsed.keyword, !Self.isBareKeyword(parsed) else { return nil }
        let shares = providers.contains { provider in
            guard let keywordProvider = provider as? KeywordSearchProvider, keywordProvider.keywords.contains(keyword) else { return false }
            return keywordProvider.sharesQueryWithPlainSearch(keyword: keyword)
        }
        guard shares else { return nil }
        let text = parsed.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    func clear() {
        currentTask?.cancel()
        staleClearTask?.cancel()
        staleClearTask = nil
        generation += 1
        query = ParsedQuery(raw: "", mode: .default, text: "")
        settle(with: [], generation: generation)
    }

    /// 결과 없이 바로 끝나는 검색(빈 질의, 돌릴 프로바이더 없음, clear)의 공통 처리
    private func settle(with items: [RankedSearchItem], generation gen: Int) {
        results = items
        resultsGeneration = gen
        keywordItemIDs = []
        pendingProviders = 0
        isShowingFallback = false
        lastSettledResultCount = items.count
    }

    /// 입력한 글자로 만든 Fallback(웹 검색) 항목들 (⌃↩ 용). 결과가 있든 없든 만든다. Fallback 프로바이더가 없으면 빈 배열.
    func fallbackItems(forText text: String) -> [SearchItem] {
        guard let fallbackProvider else { return [] }
        return fallbackProvider.fallbackItems(for: ParsedQuery(raw: text, mode: .default, text: text))
    }

    /// 키워드 프로바이더가 순서를 정한 항목인지 (명령·워크플로·클립보드·계산기 등 설명형 제목). Tab 제목 채움에서 제외한다.
    func isKeywordItem(_ item: SearchItem) -> Bool {
        keywordItemIDs.contains(item.id)
    }

    /// 키워드를 가진 키워드 프로바이더의 id (없으면 nil). 입력 기록에서 뺄 비공개 키워드 모드(클립보드·터미널·워크플로) 판정용.
    func keywordProviderID(for keyword: String) -> String? {
        let lowered = keyword.lowercased()
        for provider in providers {
            guard let keywordProvider = provider as? KeywordSearchProvider else { continue }
            if keywordProvider.keywords.contains(where: { $0.lowercased() == lowered }) { return provider.id }
        }
        return nil
    }

    /// 발행·프로바이더에 줄 결과 수: 설정의 결과 최대 수. 키워드 모드에서는 그 키워드 프로바이더가 더 크게 정할 수 있다 (클립보드 뷰어 = 보관 개수).
    private func resultLimit(for parsed: ParsedQuery) -> Int {
        let base = max(settings.maxRankedResults, 1)
        guard let keyword = parsed.keyword?.lowercased() else { return base }
        let owner = providers.lazy.compactMap { $0 as? KeywordSearchProvider }.first { $0.keywords.contains(keyword) }
        return max(owner?.keywordModeResultLimit(defaultLimit: base) ?? base, 1)
    }

    /// 테스트용: 학습 장부 읽기
    var usageLedgerForTesting: UsageLedger { usageStore.ledger }

    /// 선택 학습 기록 (F-05 2차). 질의 키는 `learningQuery(for:)` 로 랭킹과 같은 키를 쓴다.
    func recordSelection(_ item: SearchItem) {
        usageStore.record(itemID: item.id, query: learningQuery(for: item))
    }

    /// 항목을 고른 것을 학습에 남길 때 쓸 질의 키. 랭킹(`rank`)이 래치·질의 가중치를 찾는 키와 같아야 학습이 쌓인다.
    /// - 키워드 항목(명령·워크플로·클립보드 등 프로바이더가 순서를 정한 항목)은 랭킹을 거치지 않으므로 질의 없이("") 기록한다.
    ///   그래야 `clip sa` 에서 고른 항목이 보통 검색 `sa` 의 래치를 덮어쓰지 않는다.
    /// - 그 밖의 항목은 모드별 키(`rankingKey`): 기본 모드는 검색어, 파일 모드는 "open 검색어", 키워드만 친 질의("n")는 그 키워드.
    func learningQuery(for item: SearchItem) -> String {
        if keywordItemIDs.contains(item.id) { return "" }
        return Self.rankingKey(for: query)
    }

    /// 모드별 학습·랭킹 키. 파일 모드는 접두어(공백, `'`, `open`, `find`, `in`)와 무관하게 "open 검색어" 로 통일한다.
    static func rankingKey(for parsed: ParsedQuery) -> String {
        switch parsed.mode {
        case .default:
            return parsed.text
        case .files:
            return parsed.text.isEmpty ? "" : "open " + parsed.text
        case .keyword(let keyword):
            return parsed.text.isEmpty ? keyword : keyword + " " + parsed.text
        }
    }

    // MARK: - 발행

    private func publish(keywordItems: [SearchItem], plainItems: [SearchItem], for parsed: ParsedQuery) {
        let finished = pendingProviders == 0
        // 키워드 명령은 프로바이더가 정한 순서가 곧 의미다 (예: "caf" → 끄기, 무기한, 30분…). 보통 결과는 그 아래에 매칭 점수순.
        // 낱말 키워드 + 글자("google chrome")는 예외: 원문 전체가 이름의 앞부분과 맞은 보통 결과(Google Chrome 앱)를 키워드 줄보다 위에 둔다.
        // 한도는 종류별로: 키워드 줄은 그 키워드의 한도(클립보드 뷰어는 기록 개수까지), 보통 결과는 평소 한도.
        let sharedText = sharedPlainText(for: parsed)
        let plainText = sharedText ?? (parsed.keyword != nil && parsed.text.isEmpty ? (parsed.keyword ?? "") : parsed.text)
        let keywordLimit = resultLimit(for: parsed)
        let plainLimit = max(settings.maxRankedResults, 1)
        let keywordRanked = keywordItems.prefix(keywordLimit).map { RankedSearchItem(item: $0, score: 1, match: Self.plainMatch) }
        let plainRanked = Array(rank(plainItems, text: plainText, learningKey: Self.rankingKey(for: parsed)).prefix(plainLimit))
        var ranked: [RankedSearchItem]
        if sharedText != nil {
            let leading = plainRanked.filter(Self.matchesWholeQueryFromStart)
            let trailing = plainRanked.filter { !Self.matchesWholeQueryFromStart($0) }
            ranked = leading + keywordRanked + trailing
        } else {
            ranked = keywordRanked + plainRanked
        }
        ranked = Self.applyingFileIntent(Array(ranked.prefix(max(keywordLimit, plainLimit))), of: parsed)
        var fallback = false
        if finished, ranked.isEmpty, parsed.mode == .default, !SearchPolicy.isPathBrowseQuery(parsed), let fallbackProvider {
            ranked = fallbackProvider.fallbackItems(for: parsed).prefix(max(settings.maxRankedResults, 1)).map {
                RankedSearchItem(item: $0, score: 0, match: Self.plainMatch)
            }
            fallback = !ranked.isEmpty
        }
        // 같은 질의 안에서는 아직 끝나지 않았는데 목록이 줄어들면 이전 발행을 유지한다 (결과는 세대 안에서 쌓이기만 하므로 거의 없다).
        // 이전 질의의 목록은 새 질의의 첫 결과로 바로 바꾼다.
        if finished || !resultsAreCurrent || ranked.count >= results.count {
            results = ranked
            resultsGeneration = generation
            keywordItemIDs = Set(keywordItems.map(\.id))
            isShowingFallback = fallback
        }
        if finished { lastSettledResultCount = results.count }
    }

    /// 원문 전체가 이름과 같거나 이름의 앞부분인 결과 ("google ch" → Google Chrome). 낱말 키워드 질의에서 키워드 줄보다 위에 둘 보통 결과.
    /// 낱말 중간·띄엄띄엄 맞은 결과와 이름 외 필드로 찾은 결과(fuzzy 바닥 매칭)는 해당하지 않는다.
    private static func matchesWholeQueryFromStart(_ ranked: RankedSearchItem) -> Bool {
        ranked.match.kind >= .prefix
    }

    /// `find ` 질의의 결과: 경로가 있고 기본 액션을 따로 정하지 않은 항목의 ↩ 를 Finder 에서 보기(`reveal`)로 바꾼다 (Alfred 관례).
    /// 다른 질의는 그대로. ⌘O 는 여전히 기본 앱으로 열기다.
    static func applyingFileIntent(_ items: [RankedSearchItem], of parsed: ParsedQuery) -> [RankedSearchItem] {
        guard parsed.mode == .files, parsed.fileIntent == .reveal else { return items }
        return items.map { ranked in
            guard ranked.item.path?.isEmpty == false, ranked.item.payload[ActionRegistry.defaultActionPayloadKey] == nil else { return ranked }
            var revealed = ranked
            revealed.item.payload[ActionRegistry.defaultActionPayloadKey] = RevealInFinderAction.actionID
            return revealed
        }
    }

    // MARK: - 매칭 + 랭킹

    /// 매칭 정보 없이 보여주는 항목(키워드 명령, Fallback)의 자리 표시 값
    private static let plainMatch = MatchResult(kind: .exact, score: 1, ranges: [], keyIndex: 0)

    /// 보통 결과를 FuzzyMatcher + Ranker 로 순서 매긴다. 정렬 키는 Ranker 설명 그대로: 래치 → 같은 질의 선택 수 → 최근 7일 선택 수 →
    /// base(매칭 점수 + 종류 가중치) → 파일 날짜 → 톡톡 마지막 사용 → 제목. 그 뒤 Ranker 가 **날짜 재배치**를 한다: 파일·폴더(`item.recency`
    /// 있음)는 학습 기록이 없으면 같은 매칭 종류의 파일끼리 차지한 자리를 최근에 쓰거나 고친 것부터 다시 채운다 (앱 등 날짜 없는 항목의 자리는
    /// 그대로). 자판 오타 보정 변형으로만 맞아 할인한 매칭에는 날짜를 넘기지 않는다 (할인한 항목이 제대로 맞은 파일의 자리를 차지하지 않게).
    /// 이름 외 필드로 찾은 항목(내용 일치)은 ranges 가 빈 바닥 매칭이라 이름 매칭과 다른 무리로 자기들끼리만 날짜 순이다.
    /// - Parameters:
    ///   - text: 매칭에 쓰는 검색어 (키워드만 친 질의면 키워드 글자)
    ///   - learningKey: 래치·질의 가중치를 찾는 키 (`rankingKey(for:)`). 기록도 같은 키로 한다.
    private func rank(_ items: [SearchItem], text: String, learningKey: String) -> [RankedSearchItem] {
        guard !items.isEmpty else { return [] }
        // primary(원문, 자모 분해형)는 그대로 점수를 매기고, fallback(한영 오타 보정)은 원문이 전혀 맞지 않을 때만 할인해서 쓴다.
        // 와일드카드 `*` 는 빼고 매긴다: 조각이 순서대로 든 이름(프로바이더가 거른 결과)에는 남은 글자가 늘 부분 수열로 맞는다.
        let variants = QueryVariants.expand(WildcardPattern.strippingWildcards(text))
        let now = Date()
        var candidates: [RankCandidate<String>] = []
        candidates.reserveCapacity(items.count)
        var byID: [String: SearchItem] = [:]
        // 같은 질의로 고정(latch)된 항목은 횟수와 무관하게 맨 위 (RE-02)
        let latchedItemID = usageStore.ledger.latch(for: learningKey)?.itemID

        for item in items {
            byID[item.id] = item
            var best: MatchResult?
            var discounted = false
            for variant in variants.primary {
                if let m = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys), best == nil || m.score > best!.score { best = m }
            }
            if best == nil {
                for variant in variants.fallback {
                    if var m = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys) {
                        m.score *= Self.layoutVariantDiscount
                        if best == nil || m.score > best!.score { best = m }
                        discounted = true
                    }
                }
            }
            // 프로바이더(Spotlight 등)가 이름 외의 필드로 찾아낸 항목은 바닥 점수로 뒤에 둔다 (matchedByName=false 라 Ranker 의 날짜 재배치에서 이름 매칭과 섞이지 않는다).
            let match = best ?? Self.nonNameMatch
            candidates.append(RankCandidate(
                id: item.id,
                match: match,
                kindPriority: item.kindPriority,
                usage: usageStore.stats(for: item.id),
                title: item.title,
                isLatched: latchedItemID == item.id,
                recency: discounted ? nil : item.recency,
                matchedByName: best != nil
            ))
        }

        let ranked = Ranker.rank(candidates, query: learningKey, now: now)
        return ranked.prefix(max(settings.maxRankedResults, 1)).compactMap { r in
            guard let item = byID[r.id] else { return nil }
            return RankedSearchItem(item: item, score: r.score, match: r.match)
        }
    }

    /// 자판 오타 보정 변형(variant)으로만 맞은 항목에 곱하는 할인율
    private static let layoutVariantDiscount = 0.8
    /// 이름이 검색어와 맞지 않는 항목(내용 일치 등 프로바이더가 이름 외 필드로 찾은 것)의 바닥 매칭. 같은 우선순위에서는 fuzzy 띠(0.20~) 아래
    /// (종류 가중치 차이가 크면 — 폴더 60 대 깊은 파일 20 — 이름 매칭보다 앞설 수 있다).
    static let nonNameMatch = MatchResult(kind: .fuzzy, score: 0.15, ranges: [], keyIndex: 0)
}

/// UI 에 넘기는 결과 한 줄: 항목 + 점수 + 하이라이트 정보
struct RankedSearchItem: Identifiable, Equatable {
    var item: SearchItem
    var score: Double
    var match: MatchResult
    var id: String { item.id }
}
