import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// F-04 파일/폴더 검색. NSMetadataQuery 로 홈 폴더(+ 설정의 추가 경로) 안에서 찾는다.
///
/// 계약:
/// - `.default` 모드: `settings.defaultFileKinds` 에 해당하는 종류만, 파일 이름(kMDItemFSName)의 단어 접두. `.keyword`: 빈 배열.
///   (표시 이름 kMDItemDisplayName 비교는 같은 결과에 10배 느리다: 실측 360ms 대 35ms. docs/file-search-diagnosis.md)
/// - `.files` 모드 (모든 종류): `fileMatch` 에 따라
///   - `.wordPrefix` (앞 공백, `open `): 파일 이름 또는 표시 이름의 단어 접두. 확장자를 숨긴 파일·표시 이름이 다른 항목도 찾는다.
///   - `.substring` (앞 `'`): 이름 어디든 부분 일치.
///   - `.contents` (`in `): 파일 내용(kMDItemTextContent). 부제 앞에 "내용 일치" 를 붙인다.
///   - `.tags` (`tags `): Finder 태그(kMDItemUserTags)의 접두. 부제 앞에 그 파일의 태그 이름을 붙인다. 앱 번들도 찾는다 (앱 색인은 태그를 모른다).
/// - 단어 접두 검색은 이름 말고도 Finder 태그(접두)와 Spotlight 주석(kMDItemFinderComment, 단어 접두)으로도 찾는다 (이름이 맞지 않으면 바닥 점수).
/// - 토큰 안의 `*` 는 와일드카드다 (모르는 부분 건너뛰기, `WildcardPattern`): 조각마다 조건을 AND 하고 순서는 앱에서 거른다
///   (`wildcardPredicate`). 그 밖의 특수 문자는 글자 그대로 찾는다.
/// - 한글 토큰: Spotlight 는 한글 이름을 형태소 토큰 단위로만 비교해서 "머신러닝노트_3장" 를 "머신" 으로 못 찾는다(접두·부분 일치 모두).
///   그래서 한글이 든 토큰은 음절마다 CONTAINS 를 AND 한 넓은 집합(`supersetPredicate`)도 함께 묻고, 이름에 토큰이 실제로 들어 있는지는
///   앱에서 거른다(`NameContainsFilter`). 결과적으로 한글 토큰은 이름 어디든 부분 일치가 된다.
/// - 보강: 단어 접두 검색(`.default`, `.files`+`.wordPrefix`)의 결과가 `augmentThreshold` 개 미만이고 한글이 없는 토큰이 있으면
///   같은 조건의 부분 일치로 한 번 더 찾아 뒤에 덧붙인다. 두 질의를 합쳐 `searchTimeout`(2초) 안에 끝낸다.
/// - 토큰마다 조건을 AND. 첫 가져오기(DidFinishGathering)에서 멈추고 이후 라이브 업데이트는 받지 않는다.
/// - 점진 발행(StreamingSearchProvider): 첫 가져오기가 끝나기 전에도 GatheringProgress 단계의 결과를 120ms 간격으로 `partial` 에 넘긴다
///   (본 질의 결과 + 보강 질의의 중간 결과 순). 최종 결과는 반환값. 새 검색이 시작된 뒤 도착한 중간 결과는 버린다.
/// - 파일 검색 표식(FileSearchProvider): 계산기 수식·키워드 명령에서는 SearchCoordinator 가 부르지 않는다.
/// - 취소: 새 검색이 오거나 Task 가 취소되면 진행 중인 NSMetadataQuery 를 멈춘다.
/// - SearchItem.id = "file:" + 경로. kind 는 UTType(+ 확장자)으로 판정 (folder/image/textFile/document/file). kindPriority 폴더 60, 그 외 40 (깊이 감점).
///   subtitle = 홈을 `~` 로 줄인 상위 폴더 경로. matchKeys: 표시 이름, 확장자 제외 이름, 파일 이름, 한글 보조 키.
///   recency = 최근 사용 시각과 내용 수정 시각 중 늦은 것 (학습 기록 없는 파일을 같은 매칭 종류 안에서 최근 것부터, Ranker).
/// - `.app` 번들은 AppIndexProvider 가 담당하므로 제외한다.
@MainActor
final class SpotlightProvider: SearchProvider, StreamingSearchProvider, FileSearchProvider {
    let id = "spotlight"
    private let settings: SettingsStore
    /// 진행 중인 질의. 새 검색이 오면 먼저 멈춘다.
    private var activeSearch: MetadataSearch?
    /// 검색 호출마다 1씩 늘어난다. 늦게 도착한 중간 결과가 다음 검색에 섞이지 않게 한다.
    private var searchSerial = 0

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func warmUp() async {
        #if DEBUG
        SpotlightDiagnostics.install(provider: self)
        #endif
    }

    /// 1글자 질의는 Spotlight 가 2초 안에 끝나지 않는 경우가 많아 기본 모드에서는 건너뛴다. 파일 모드(`open`, 앞 공백, `'`, `in`)에서는 1글자도 허용.
    func minimumQueryLength(for mode: QueryMode) -> Int {
        mode == .files ? 1 : 2
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        await search(query, limit: limit) { _ in }
    }

    func search(_ query: ParsedQuery, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem] {
        activeSearch?.cancel()
        activeSearch = nil
        searchSerial += 1
        let serial = searchSerial

        guard limit > 0, !Task.isCancelled, let plan = makePlan(for: query) else { return [] }
        FolderAccess.requestStandardFoldersOnce()

        let started = ContinuousClock.now
        let deadline = started + Self.searchTimeout
        let primary = await run(
            plan.primary, plan: plan, deadline: deadline,
            progress: makeProgress(serial: serial, base: [], queryText: query.text, limit: limit, started: started, partial: partial)
        )
        DebugLog.log("    spotlight \(plan.label) \(primary.report.summary)")
        var items = primary.items

        if let augment = plan.augment, items.count < Self.augmentThreshold, !Task.isCancelled,
           deadline - ContinuousClock.now > Self.minimumAugmentTime {
            let extra = await run(
                augment, plan: plan, deadline: deadline,
                progress: makeProgress(serial: serial, base: items, queryText: query.text, limit: limit, started: started, partial: partial)
            )
            DebugLog.log("    spotlight augment \(extra.report.summary)")
            var seen = Set(items.map(\.id))
            items += extra.items.filter { seen.insert($0.id).inserted }
        }
        guard !Task.isCancelled else { return [] }
        let ranked = await Self.preRankOffMain(items, queryText: query.text, limit: limit)
        DebugLog.log("    spotlight done \(items.count)→\(ranked.count) in \(Self.milliseconds(ContinuousClock.now - started))ms")
        return ranked
    }

    /// MetadataSearch 의 중간 결과(전용 큐에서 옴)를 `base`(앞선 질의의 결과) 뒤에 붙이고 사전 순위를 매겨 메인 액터에서 `partial` 에 넘긴다.
    /// 그 사이 새 검색이 시작됐으면(serial 불일치) 버린다.
    private func makeProgress(
        serial: Int,
        base: [SearchItem],
        queryText: String,
        limit: Int,
        started: ContinuousClock.Instant,
        partial: @escaping @MainActor ([SearchItem]) -> Void
    ) -> @Sendable ([SearchItem]) -> Void {
        { [weak self] items in
            Task { @MainActor in
                guard let self, self.searchSerial == serial else { return }
                var seen = Set(base.map(\.id))
                let merged = base + items.filter { seen.insert($0.id).inserted }
                let ranked = await Self.preRankOffMain(merged, queryText: queryText, limit: limit)
                guard self.searchSerial == serial else { return }
                DebugLog.log("    spotlight partial \(merged.count)→\(ranked.count) at \(Self.milliseconds(ContinuousClock.now - started))ms")
                partial(ranked)
            }
        }
    }

    /// 질의 하나를 실행한다. 새 검색이 오면 `activeSearch` 로 멈출 수 있게 등록해 둔다.
    func run(
        _ query: SearchPlan.Query,
        plan: SearchPlan,
        deadline: ContinuousClock.Instant,
        scopes: [Any]? = nil,
        tracePath: String? = nil,
        progress: (@Sendable ([SearchItem]) -> Void)? = nil
    ) async -> MetadataSearch.Outcome {
        let search = MetadataSearch(
            predicate: query.predicate,
            scopes: scopes ?? plan.scopes,
            limit: Self.scanLimit,
            filter: plan.filter,
            nameFilter: query.nameFilter,
            deadline: deadline,
            transform: plan.transform,
            readsUserTags: plan.readsUserTags,
            progress: progress
        )
        search.tracePath = tracePath
        activeSearch = search
        let outcome = await search.run()
        if activeSearch === search { activeSearch = nil }
        return outcome
    }

    // MARK: - 계획

    /// 한 질의를 어떻게 실행할지: 술어(본 질의, 보강 질의), 범위, 결과 거르기, 항목 변환.
    struct SearchPlan {
        /// Spotlight 술어 + 결과를 앱에서 한 번 더 거를 이름 조건
        struct Query {
            var predicate: NSPredicate
            var nameFilter: NameContainsFilter?
        }

        var label: String
        var tokens: [String]
        var primary: Query
        /// 본 질의 결과가 적을 때 덧붙일 부분 일치 질의
        var augment: Query?
        /// 기본 모드의 종류 제한 (nil 이면 모든 종류)
        var contentTypeTrees: [String]?
        var scopes: [Any]
        var filter: ResultPathFilter
        var transform: @Sendable (MetadataResultValues) -> SearchItem
        /// 결과마다 Finder 태그(kMDItemUserTags)도 꺼내 `MetadataResultValues.userTags` 에 담는다 (태그 검색의 부제)
        var readsUserTags = false
    }

    func makePlan(for query: ParsedQuery) -> SearchPlan? {
        if case .keyword = query.mode { return nil }
        // 수식("1+2*3", "200+10%")은 계산기 줄이 바로 고정된다. 파일 이름에 수식이 있을 리 없으니 Spotlight(최대 2초)를 돌리지 않는다.
        // 파일 모드(앞 공백·open·')에서는 사용자가 파일을 찾겠다고 한 것이므로 그대로 돈다. 숫자 하나("2024")는 수식이 아니라 그대로 돈다.
        // 함수 이름에 수를 붙인 한 낱말(`exp1`, `log2023`)은 파일·폴더 이름일 수 있어 그대로 돈다 (SearchPolicy.isCalculatorOnlyQuery).
        if query.mode == .default, SearchPolicy.isCalculatorOnlyQuery(query.text) { return nil }
        let tokens = Self.tokens(of: query.text)
        guard !tokens.isEmpty else { return nil }

        var typeTrees: [String]?
        if query.mode == .default {
            typeTrees = Self.contentTypeTrees(for: settings.defaultFileKinds)
            if typeTrees?.isEmpty == true { return nil }
        }

        // 홈 폴더 하나를 범위로 주는 편이 최상위 폴더 수십 개를 나열하는 것보다 시작이 빠르고 수집도 빠르다.
        // ~/Library 는 결과 단계에서 걸러내되, 설정에 명시된 하위 경로(iCloud, CloudStorage 등)는 통과시킨다.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let match: FileMatch = query.mode == .default ? .wordPrefix : query.fileMatch
        // 태그 검색은 앱 색인이 태그를 모르므로 앱 검색 폴더(/Applications 등)도 Spotlight 범위에 넣는다 (태그 붙은 앱)
        let appScopes = match == .tags ? settings.resolvedAppScopes : []
        let extraScopes = settings.extraFileScopes.map(SettingsStore.expand).filter { FileManager.default.fileExists(atPath: $0) } + appScopes
        var scopes: [Any] = extraScopes
        if settings.includeHomeFolders { scopes.insert(NSMetadataQueryUserHomeScope, at: 0) }
        guard !scopes.isEmpty else { return nil }
        let libraryPrefix = home + "/Library/"
        let filter = ResultPathFilter(
            libraryPrefix: libraryPrefix,
            allowedLibraryPrefixes: extraScopes.filter { $0.hasPrefix(libraryPrefix) }.map { $0 + "/" },
            includeHome: settings.includeHomeFolders,
            extraScopes: extraScopes
        )

        let fields = Self.nameFields(for: query)
        let primary = SearchPlan.Query(
            predicate: Self.predicate(tokens: tokens, match: match, fields: fields, contentTypeTrees: typeTrees),
            nameFilter: Self.nameFilter(tokens: tokens, match: match)
        )
        // 한글 토큰은 본 질의가 이미 부분 일치이므로, 보강은 한글이 없는 토큰이 있을 때만 의미가 있다
        var augment: SearchPlan.Query?
        if match == .wordPrefix, tokens.contains(where: { !Self.containsHangul($0) }) {
            augment = SearchPlan.Query(
                predicate: Self.predicate(tokens: tokens, match: .substring, fields: fields, contentTypeTrees: typeTrees),
                nameFilter: Self.nameFilter(tokens: tokens, match: .substring)
            )
        }
        let transform: @Sendable (MetadataResultValues) -> SearchItem
        switch match {
        case .contents:
            transform = { SpotlightProvider.makeItem($0, matchedInContents: true) }
        case .tags:
            transform = { SpotlightProvider.makeTaggedItem($0) }
        case .wordPrefix, .substring:
            transform = { SpotlightProvider.makeItem($0, matchedInContents: false) }
        }
        return SearchPlan(
            label: "\(query.mode == .default ? "default" : "files")/\(match)",
            tokens: tokens,
            primary: primary,
            augment: augment,
            contentTypeTrees: typeTrees,
            scopes: scopes,
            filter: filter,
            transform: transform,
            readsUserTags: match == .tags
        )
    }

    nonisolated static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    /// 공백으로 나눈 NFC 토큰. `*` 만으로 된 토큰은 아무것도 거르지 않으므로 뺀다.
    nonisolated static func tokens(of text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace)
            .map { String($0).precomposedStringWithCanonicalMapping }
            .filter { WildcardPattern($0)?.pieces.isEmpty != true }
    }

    /// 단어 접두로 비교할 이름 속성. 기본 모드는 파일 이름만(키 입력마다 도는 질의라 가벼워야 한다. 표시 이름은 10배 느리다),
    /// `open `/앞 공백 파일 모드는 표시 이름도 함께 본다(현지화된 폴더 이름처럼 표시 이름만 다른 항목).
    nonisolated static func nameFields(for query: ParsedQuery) -> [String] {
        query.mode == .files && query.fileMatch == .wordPrefix
            ? [NSMetadataItemFSNameKey, NSMetadataItemDisplayNameKey]
            : [NSMetadataItemFSNameKey]
    }

    /// 두 질의(본 + 보강)를 합친 안전 시간. 넘기면 그때까지 모은 결과를 쓴다.
    static let searchTimeout: Duration = .seconds(2)
    /// 본 질의 결과가 이보다 적으면 부분 일치로 보강한다
    static let augmentThreshold = 3
    /// 보강 질의에 남은 시간이 이보다 짧으면 하지 않는다
    static let minimumAugmentTime: Duration = .milliseconds(150)

    /// Spotlight 결과 중 이름으로 변환해 둘 최대 개수. 정렬(최근 사용순)만 믿고 앞부분만 자르면 ~/Downloads 같은
    /// 정확 일치 폴더가 뒤로 밀려 사라지므로, 넉넉히 가져와서 이름 매칭 점수로 다시 고른다.
    static let scanLimit = 800

    /// `preRank` 를 메인 스레드 밖에서 돌린다. 800개 × 변형 수만큼 퍼지 매칭을 하므로 메인에서 하면 입력이 끊긴다.
    nonisolated static func preRankOffMain(_ items: [SearchItem], queryText: String, limit: Int) async -> [SearchItem] {
        guard items.count > limit else { return items }
        return await Task.detached(priority: .userInitiated) {
            preRank(items, queryText: queryText, limit: limit)
        }.value
    }

    /// 이름 매칭 점수(원문·자모 분해형·오타 보정 변형)로 상위 limit 개만 남긴다. 동점이면 Spotlight 가 준 순서(최근 사용순)를 유지한다.
    /// 원문·자모 분해형 매칭은 파일 날짜(`recency`)로 띠 안의 위치를 다시 매긴다 (`Ranker.recencyAdjustedScore`). 최종 순위(Ranker)는 같은
    /// 매칭 종류의 파일끼리 자리를 최근 것부터 다시 채우는데, "re" 처럼 넓은 질의에서 이름이 긴 최근 파일이 여기서 잘리면 그 자리에 가지도 못한다.
    nonisolated static func preRank(_ items: [SearchItem], queryText: String, limit: Int, now: Date = Date()) -> [SearchItem] {
        guard items.count > limit else { return items }
        let variants = QueryVariants.expand(WildcardPattern.strippingWildcards(queryText))
        let scored: [(index: Int, score: Double)] = items.enumerated().map { index, item in
            var bestMatch: MatchResult?
            for variant in variants.primary {
                if let m = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys), m.score > (bestMatch?.score ?? 0) { bestMatch = m }
            }
            var best = bestMatch.map { Ranker.recencyAdjustedScore($0, recency: item.recency, now: now) } ?? 0
            if best == 0 {
                for variant in variants.fallback {
                    if let m = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys) { best = max(best, m.score * 0.8) }
                }
            }
            // 얕은 경로를 조금 우대 (kindPriority 에 깊이 감점이 반영돼 있다)
            return (index, best + Double(item.kindPriority) / 1000)
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .prefix(limit)
            .map { items[$0.index] }
    }

    // MARK: - 질의 구성

    /// Spotlight 의 kMDItemContentTypeTree 에 상위 형식(public.composite-content)이 빠져 있어 트리로는 문서로 걸리지 않는 형식들.
    /// 실측(2026-10-21): hwp/hwpx 는 [형식, public.data, public.item] 만 기록되고, doc(com.microsoft.word.doc)·odt 는 composite 를 따르지 않는다.
    /// 형식 식별자는 실행 중인 시스템이 이 확장자에 붙인 것(설치된 앱이 선언한 형식, 없으면 동적 형식)을 쓴다. Spotlight 도 색인할 때 같은 값을 기록한다.
    nonisolated static let extraDocumentExtensions: [String] = ["hwp", "hwpx", "hwt", "hml", "doc", "dot", "odt", "ods", "odp"]

    nonisolated static var extraDocumentTypeIdentifiers: [String] {
        var seen = Set<String>()
        return extraDocumentExtensions
            .compactMap { UTType(filenameExtension: $0)?.identifier }
            .filter { seen.insert($0).inserted }
    }

    /// 기본 모드에서 허용할 kMDItemContentTypeTree 값들. `.file` 이 들어 있으면 모든 종류(nil).
    nonisolated static func contentTypeTrees(for kinds: Set<ItemKind>) -> [String]? {
        if kinds.contains(.file) { return nil }
        var trees: [String] = []
        if kinds.contains(.folder) { trees.append(UTType.folder.identifier) }
        if kinds.contains(.image) { trees.append(UTType.image.identifier) }
        if kinds.contains(.textFile) { trees.append(UTType.text.identifier) }
        if kinds.contains(.document) {
            trees += [UTType.pdf, .compositeContent, .presentation, .spreadsheet].map(\.identifier)
            trees += extraDocumentTypeIdentifiers.filter { !trees.contains($0) }
        }
        return trees
    }

    /// 기본 모드(파일 이름 단어 접두) 술어. 테스트와 진단에서 쓰는 축약형.
    nonisolated static func predicate(tokens: [String], contentTypeTrees: [String]?) -> NSPredicate {
        predicate(tokens: tokens, match: .wordPrefix, fields: [NSMetadataItemFSNameKey], contentTypeTrees: contentTypeTrees)
    }

    /// 토큰마다 조건을 AND 하고, 앱 번들 제외와 종류 제한을 붙인다.
    /// - 단어 접두: `fields` 중 하나라도 `== "tok*"wcd`. 한글이 든 토큰은 여기에 음절 상위 집합을 OR 로 붙인다 (`nameFilter` 로 좁힌다).
    /// - 부분 일치: 음절(과 영문·숫자 덩어리) 상위 집합. 한글이 없으면 `FSName == "*tok*"cd` 하나와 같다. `nameFilter` 로 좁힌다.
    /// - 내용: `kMDItemTextContent == "tok*"cd` (내용 색인은 단어 단위). `fields` 는 쓰지 않는다.
    /// - 태그: `kMDItemUserTags == "tok*"cd` (태그 하나하나의 접두). `fields` 는 쓰지 않고 앱 번들도 빼지 않는다 (태그 붙은 앱).
    /// - 단어 접두에는 Finder 태그 접두와 Spotlight 주석 단어 접두를 OR 로 더한다 (`annotationTerms`).
    /// 토큰 안의 `*` 는 와일드카드 (`wildcardPredicate`, 부분 일치는 상위 집합이 이미 `*` 에서 나뉜다), `\`·`"`·`?` 는 이스케이프해 글자 그대로 찾는다.
    nonisolated static func predicate(tokens: [String], match: FileMatch, fields: [String], contentTypeTrees: [String]?) -> NSPredicate {
        var parts = tokens.map { token -> NSPredicate in
            if match != .substring, let pattern = WildcardPattern(token), !pattern.pieces.isEmpty {
                return wildcardPredicate(pattern, match: match, fields: fields)
            }
            switch match {
            case .contents:
                return term(token: token, match: .contents, field: contentsKey)
            case .tags:
                return term(token: token, match: .tags, field: userTagsKey)
            case .substring:
                return supersetPredicate(token: token)
            case .wordPrefix:
                let perField = fields.map { term(token: token, match: .wordPrefix, field: $0) }
                var alternatives = perField
                if containsHangul(token) { alternatives.append(supersetPredicate(token: token)) }
                return anyOf(alternatives + annotationTerms(token: token))
            }
        }
        if match != .tags {
            parts.append(NSPredicate(format: "%K != %@", NSMetadataItemContentTypeKey, UTType.applicationBundle.identifier))
        }
        if let contentTypeTrees {
            parts.append(anyOf(contentTypeTrees.map { type in
                NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, type)
            }))
        }
        return allOf(parts)
    }

    /// NSMetadataQuery 는 하위 술어가 하나뿐이거나 없는 복합 술어를 받으면 ObjC 예외로 앱을 끝낸다 (실측: 기본 종류를 하나만 고르면 OR 하나짜리가 됐다).
    /// 하나면 그대로 돌려준다. 빈 배열은 넘기지 않는다.
    nonisolated static func allOf(_ parts: [NSPredicate]) -> NSPredicate {
        precondition(!parts.isEmpty, "빈 AND")
        return parts.count == 1 ? parts[0] : NSCompoundPredicate(andPredicateWithSubpredicates: parts)
    }

    nonisolated static func anyOf(_ parts: [NSPredicate]) -> NSPredicate {
        precondition(!parts.isEmpty, "빈 OR")
        return parts.count == 1 ? parts[0] : NSCompoundPredicate(orPredicateWithSubpredicates: parts)
    }

    /// `*` 가 든 토큰의 술어. Spotlight 원시 문법의 가운데 `*` 는 NSPredicate 로 옮기면 글자 그대로가 돼 NSMetadataQuery 가 와일드카드로 쓰지 않는다
    /// (실측 2026-11-15: `"SP*C*"wcd` 는 SPEC.md 를 못 찾고 `"SPEC*"` 는 찾는다). 그래서 조각마다 조건을 AND 하고 조각의 순서는 `nameFilter` 가 본다.
    /// - 단어 접두: 첫 조각은 이름 단어 접두(토큰이 `*` 로 시작하면 부분 일치), 나머지 조각은 파일 이름 상위 집합(부분 일치).
    /// - 내용·태그: 조각마다 접두 (순서는 보지 않는다).
    nonisolated static func wildcardPredicate(_ pattern: WildcardPattern, match: FileMatch, fields: [String]) -> NSPredicate {
        switch match {
        case .contents, .tags:
            let field = match == .contents ? contentsKey : userTagsKey
            return allOf(pattern.pieces.map { term(token: $0, match: match, field: field) })
        case .substring:
            return allOf(pattern.pieces.map(supersetPredicate))
        case .wordPrefix:
            let parts = pattern.pieces.enumerated().map { index, piece -> NSPredicate in
                guard index == 0, !pattern.startsWithWildcard else { return supersetPredicate(token: piece) }
                var alternatives = fields.map { term(token: piece, match: .wordPrefix, field: $0) }
                if containsHangul(piece) { alternatives.append(supersetPredicate(token: piece)) }
                return anyOf(alternatives)
            }
            return allOf(parts)
        }
    }

    /// 결과를 앱에서 한 번 더 거를 이름 조건. 부분 일치는 모든 토큰, 단어 접두는 한글이 든 토큰과 와일드카드 토큰만
    /// (그 토큰은 상위 집합·조각으로 넓게 가져오므로).
    nonisolated static func nameFilter(tokens: [String], match: FileMatch) -> NameContainsFilter? {
        switch match {
        case .contents, .tags: return nil
        case .substring: return NameContainsFilter(tokens: tokens)
        // 단어 접두는 태그·주석으로도 찾으므로, 이름에 없어도 태그·주석에 있으면 받는다
        case .wordPrefix:
            let filtered = tokens.filter { containsHangul($0) || WildcardPattern.containsWildcard($0) }
            return NameContainsFilter(tokens: filtered, acceptsAnnotations: true)
        }
    }

    /// 단어 접두 질의에 더하는 태그·주석 조건 (토큰 하나): Finder 태그 접두, Spotlight 주석 단어 접두
    nonisolated static func annotationTerms(token: String) -> [NSPredicate] {
        [term(token: token, match: .tags, field: userTagsKey), term(token: token, match: .wordPrefix, field: finderCommentKey)]
    }

    /// 토큰을 Spotlight 가 늘 맞추는 조각으로 나눠 조각마다 `FSName == "*조각*"cd` 를 AND 한다. 조각: 한글 음절 하나씩, 영문 덩어리, 숫자 덩어리.
    /// 한글 음절 하나의 CONTAINS 는 그 음절이 든 형태소 토큰과 늘 맞지만 두 음절 이상은 토큰 경계에 걸리면 놓친다(실측: 코퍼스 한글 실패 108건 모두 이 방식으로 찾음).
    /// 결과는 토큰이 실제로 든 이름의 상위 집합이므로 `NameContainsFilter` 로 좁혀 쓴다. 파일 이름만 본다 (표시 이름까지 보면 질의가 1초로 늘어난다).
    nonisolated static func supersetPredicate(token: String) -> NSPredicate {
        let terms = pieces(of: token).map { term(token: $0, match: .substring, field: NSMetadataItemFSNameKey) }
        if terms.isEmpty { return term(token: token, match: .substring, field: NSMetadataItemFSNameKey) }
        return allOf(terms)
    }

    /// 상위 집합 질의에 쓸 조각들 (중복 제거, 순서 유지). 문장 부호와 입력기 조합 중인 낱자는 버린다 (앱 거르기에서 문장 부호는 다시 본다).
    nonisolated static func pieces(of token: String) -> [String] {
        var pieces: [String] = []
        var run = ""
        var runIsDigits = false
        func flush() {
            if !run.isEmpty, !pieces.contains(run) { pieces.append(run) }
            run = ""
        }
        for character in token.precomposedStringWithCanonicalMapping {
            if isHangulSyllable(character) {
                flush()
                if !pieces.contains(String(character)) { pieces.append(String(character)) }
            } else if isCompatibilityJamo(character) {
                flush()
            } else if character.isNumber || character.isLetter {
                let isDigit = character.isNumber
                if !run.isEmpty, isDigit != runIsDigits { flush() }
                runIsDigits = isDigit
                run.append(character)
            } else {
                flush()
            }
        }
        flush()
        return pieces
    }

    nonisolated static func containsHangul(_ text: String) -> Bool {
        text.contains(where: isHangulSyllable)
    }

    nonisolated static func isHangulSyllable(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1 && (0xAC00...0xD7A3).contains(character.unicodeScalars.first!.value)
    }

    /// 호환 자모 (ㄱ…ㅎ, ㅏ…ㅣ): 입력기가 조합 중인 글자
    nonisolated static func isCompatibilityJamo(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { (0x3131...0x318E).contains($0.value) }
    }

    nonisolated static func removingCompatibilityJamo(_ token: String) -> String {
        String(token.precomposedStringWithCanonicalMapping.filter { !isCompatibilityJamo($0) })
    }

    /// 내용 색인 속성 (Foundation 에 NSMetadataItem 상수가 없다)
    nonisolated static let contentsKey = "kMDItemTextContent"
    /// Finder 태그 (여러 값)
    nonisolated static let userTagsKey = "kMDItemUserTags"
    /// Spotlight 주석 (Finder 정보 가져오기의 '설명')
    nonisolated static let finderCommentKey = "kMDItemFinderComment"

    /// 토큰 하나를 속성 하나와 비교하는 술어
    nonisolated static func term(token: String, match: FileMatch, field: String) -> NSPredicate {
        // `\` 로 끝나는 토큰: 원시 문법 해석기가 끝의 `\\*` 를 "백슬래시 + 와일드카드" 가 아니라 리터럴 `\*` 로 읽어
        // 접두·부분 일치가 `foo\*` 와의 정확 일치가 된다 (tests-8). 같은 비교를 자리 표시 토큰으로 해석해 연산자·옵션
        // (단어 단위 `w` 같은 공개되지 않은 비트 포함)·수식어를 얻고, 값만 원래 토큰으로 바꾼다.
        if token.hasSuffix("\\"),
           let template = term(token: "x", match: match, field: field) as? NSComparisonPredicate,
           template.predicateOperatorType != .like {
            return NSComparisonPredicate(
                leftExpression: template.leftExpression,
                rightExpression: NSExpression(forConstantValue: token),
                modifier: template.comparisonPredicateModifier,
                type: template.predicateOperatorType,
                options: template.options
            )
        }
        let escaped = escapeQueryPattern(token)
        let raw: String
        switch match {
        case .wordPrefix: raw = "\(field) == \"\(escaped)*\"wcd"
        case .substring: raw = "\(field) == \"*\(escaped)*\"cd"
        case .contents, .tags: raw = "\(field) == \"\(escaped)*\"cd"
        }
        if let parsed = NSPredicate(fromMetadataQueryString: raw) { return parsed }
        let like = escapeLikePattern(token)
        return NSPredicate(format: "%K LIKE[cd] %@", field, match == .substring ? "*" + like + "*" : like + "*")
    }

    nonisolated static func escapeQueryPattern(_ token: String) -> String {
        var escaped = ""
        for character in token {
            if character == "\\" || character == "\"" || character == "*" || character == "?" { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    nonisolated static func escapeLikePattern(_ token: String) -> String {
        var escaped = ""
        for character in token {
            if character == "\\" || character == "*" || character == "?" { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    // MARK: - 결과 변환

    /// 빌드 산출물·패키지 캐시처럼 검색 결과를 더럽히기만 하는 폴더들. 마지막 구성요소(항목 자신)는 보지 않으므로 이런 폴더를 직접 찾는 것은 된다.
    nonisolated static let noisyFolderNames: Set<String> = [
        "node_modules", ".build", "DerivedData", "Pods", ".git", "__pycache__", ".venv", "venv",
        ".npm", ".cache", ".Trash", "Caches", ".gradle", "target", "dist", ".next",
    ]

    nonisolated static func isInsideNoisyFolder(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard components.count > 1 else { return false }
        return components.dropLast().contains { noisyFolderNames.contains(String($0)) }
    }

    /// 깊이에 따른 우선순위 감점: 홈 바로 아래(깊이 3)는 감점 없음, 한 단계 깊어질 때마다 2점, 최대 20점.
    nonisolated static func depthPenalty(_ path: String) -> Int {
        let depth = path.split(separator: "/", omittingEmptySubsequences: true).count
        return min(20, max(0, depth - 3) * 2)
    }

    /// 내용으로 찾은 항목의 부제 앞에 붙이는 표시
    nonisolated static let contentsMatchLabel = "내용 일치"

    nonisolated static func makeItem(_ values: MetadataResultValues, matchedInContents: Bool) -> SearchItem {
        var item = makeItem(path: values.path, displayName: values.displayName, fileName: values.fileName, contentType: values.contentType)
        item.recency = recency(lastUsed: values.lastUsedDate, modified: values.contentModificationDate)
        if matchedInContents {
            item.subtitle = contentsMatchLabel + " · " + (item.subtitle ?? "")
            item.payload["match"] = "contents"
        }
        return item
    }

    /// 태그로 찾은 항목: 부제 앞에 그 파일의 Finder 태그 이름들을 붙인다 ("태그 업무, 빨강 · ~/Documents").
    /// 태그는 Spotlight 결과의 kMDItemUserTags (MetadataSearch 가 담는다, 디스크를 다시 읽지 않는다).
    nonisolated static func makeTaggedItem(_ values: MetadataResultValues) -> SearchItem {
        var item = makeItem(values, matchedInContents: false)
        let tags = values.userTags ?? []
        if !tags.isEmpty {
            item.subtitle = tagsLabel + " " + tags.joined(separator: ", ") + " · " + (item.subtitle ?? "")
        }
        item.payload["match"] = "tags"
        return item
    }

    /// 태그로 찾은 항목의 부제 앞 표시
    nonisolated static let tagsLabel = "태그"

    /// `SearchItem.recency`: 최근 사용 시각과 내용 수정 시각 중 늦은 것 (둘 다 없으면 nil)
    nonisolated static func recency(lastUsed: Date?, modified: Date?) -> Date? {
        switch (lastUsed, modified) {
        case let (lastUsed?, modified?): max(lastUsed, modified)
        case let (date?, nil), let (nil, date?): date
        case (nil, nil): nil
        }
    }

    nonisolated static func makeItem(path: String, displayName: String?, fileName: String?, contentType: String?) -> SearchItem {
        let fsName = (fileName.flatMap { $0.isEmpty ? nil : $0 } ?? (path as NSString).lastPathComponent).precomposedStringWithCanonicalMapping
        let title = (displayName.flatMap { $0.isEmpty ? nil : $0 } ?? fsName).precomposedStringWithCanonicalMapping
        let baseName = (fsName as NSString).deletingPathExtension
        let kind = kind(contentType: contentType, fileName: fsName)
        let parent = ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath

        return SearchItem(
            id: "file:" + path,
            title: title,
            subtitle: parent,
            kind: kind,
            path: path,
            matchKeys: matchKeys(for: [title, baseName, fsName]),
            icon: .fileAtPath(path),
            kindPriority: (kind == .folder ? 60 : 40) - depthPenalty(path)
        )
    }

    nonisolated static func kind(contentType: String?, fileName: String) -> ItemKind {
        let pathExtension = (fileName as NSString).pathExtension.lowercased()
        let type = contentType.flatMap { UTType($0) } ?? UTType(filenameExtension: pathExtension)
        if let type {
            if type.conforms(to: .applicationBundle) { return .application }
            if type.conforms(to: .folder) { return .folder }
            if type.conforms(to: .image) { return .image }
            if type.conforms(to: .text) || type.conforms(to: .sourceCode) { return .textFile }
            let documentTypes: [UTType] = [.pdf, .presentation, .spreadsheet, .compositeContent]
            if documentTypes.contains(where: { type.conforms(to: $0) }) { return .document }
        }
        // 형식 선언이 composite 를 따르지 않거나(doc) 처리할 앱이 없어 동적 형식인(hwp) 문서
        if extraDocumentExtensions.contains(pathExtension) { return .document }
        return .file
    }

    /// 이름들을 NFC 로 맞추고 대소문자 무시로 중복 제거한 뒤, 한글 음절이 든 이름의 초성 문자열을 덧붙인다.
    nonisolated private static func matchKeys(for names: [String]) -> [String] {
        var seen = Set<String>()
        var keys: [String] = []
        for name in names {
            let key = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard !key.isEmpty, seen.insert(key.lowercased()).inserted else { continue }
            keys.append(key)
        }
        // 한글 키에는 초성 문자열과 자모 분해형을 덧붙인다 (초성 검색, 입력기 조합 중간 상태 매칭)
        let auxiliary = keys.flatMap(QueryVariants.hangulAuxiliaryKeys(for:)).filter { seen.insert($0.lowercased()).inserted }
        return keys + auxiliary
    }
}
