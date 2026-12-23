import Foundation
import Testing
import ToktokCore
import UniformTypeIdentifiers
@testable import Toktok

/// SpotlightProvider 의 순수한 부분: 술어 구성, 이스케이프, 종류 판정, 노이즈 폴더, 깊이 감점, 항목 변환, 사전 순위.
/// NSMetadataQuery 실행 자체는 시스템 색인에 따라 달라지므로 여기서 다루지 않는다.
@Suite("SpotlightProvider")
@MainActor
struct SpotlightProviderTests {
    /// 비교 술어 하나를 (키, 연산자, 값, 옵션) 으로 풀어 본다. 키 경로·상수 식이 아니면 nil 로 둔다 (잘못 읽으면 ObjC 예외가 난다).
    private struct Term {
        var key: String?
        var op: NSComparisonPredicate.Operator
        var value: String?
        var options: NSComparisonPredicate.Options
    }

    private func term(_ predicate: NSPredicate?) throws -> Term {
        let comparison = try #require(predicate as? NSComparisonPredicate)
        let left = comparison.leftExpression
        let right = comparison.rightExpression
        return Term(
            key: left.expressionType == .keyPath ? left.keyPath : nil,
            op: comparison.predicateOperatorType,
            value: right.expressionType == .constantValue ? right.constantValue as? String : nil,
            options: comparison.options
        )
    }

    private func parts(of predicate: NSPredicate, type: NSCompoundPredicate.LogicalType) throws -> [NSPredicate] {
        let compound = try #require(predicate as? NSCompoundPredicate)
        #expect(compound.compoundPredicateType == type)
        return try #require(compound.subpredicates as? [NSPredicate])
    }

    // MARK: - 술어

    @Test func predicateIsWordPrefixMatchPerTokenExcludingApps() throws {
        let predicate = SpotlightProvider.predicate(tokens: ["tok"], contentTypeTrees: nil)
        let all = try parts(of: predicate, type: .and)
        #expect(all.count == 2)

        // `== "tok*"wcd` 는 BEGINSWITH[cd] (+ 단어 단위) 로 해석된다. LIKE 로 떨어졌다면 원시 문법 해석에 실패한 것이다.
        // 기본 모드는 파일 이름(kMDItemFSName)을 본다: 표시 이름과 같은 결과에 10배 빠르다. 뒤에 태그·주석 조건이 OR 로 붙는다.
        let alternatives = try parts(of: all[0], type: .or).map(term)
        #expect(alternatives.map(\.key) == [NSMetadataItemFSNameKey, SpotlightProvider.userTagsKey, SpotlightProvider.finderCommentKey])
        #expect(alternatives.allSatisfy { $0.op == .beginsWith && $0.value == "tok" })
        let name = alternatives[0]
        #expect(name.key == NSMetadataItemFSNameKey)
        #expect(name.op == .beginsWith)
        #expect(name.value == "tok")
        #expect(name.options.contains(.caseInsensitive))
        #expect(name.options.contains(.diacriticInsensitive))

        let excludeApps = try term(all[1])
        #expect(excludeApps.key == NSMetadataItemContentTypeKey)
        #expect(excludeApps.op == .notEqualTo)
        #expect(excludeApps.value == UTType.applicationBundle.identifier)
    }

    /// `*` 는 와일드카드라 여기서 빠진다 (`wildcardInTokenStaysAWildcard`)
    @Test(arguments: [#"to"k?\x"#, "?", #"a\b"#, #"\a"#, "\"", "100%"])
    func specialCharactersInTokenAreMatchedLiterally(token: String) throws {
        let all = try parts(of: SpotlightProvider.predicate(tokens: [token], contentTypeTrees: nil), type: .and)
        let name = try term(parts(of: all[0], type: .or)[0])
        #expect(name.op == .beginsWith)
        #expect(name.value == token)
    }

    /// Spotlight 원시 문법 해석기는 `"foo\\*"` 의 끝 `\\*` 를 "백슬래시 + 와일드카드" 가 아니라 리터럴 `\*` 로 읽는다.
    /// `\` 로 끝나는 토큰은 자리 표시 토큰으로 얻은 비교에 값만 바꿔 넣어 접두 비교를 지킨다 (tests-8).
    @Test func tokenEndingInBackslashIsPrefixMatched() throws {
        let all = try parts(of: SpotlightProvider.predicate(tokens: [#"foo\"#], contentTypeTrees: nil), type: .and)
        let name = try term(parts(of: all[0], type: .or)[0])
        #expect(name.op == .beginsWith)
        #expect(name.value == #"foo\"#)
        // 백슬래시가 둘이어도 (`\\*` 도 리터럴로 읽힌다)
        let double = SpotlightProvider.term(token: #"foo\\"#, match: .wordPrefix, field: NSMetadataItemFSNameKey)
        #expect(try term(double).op == .beginsWith)
        #expect(try term(double).value == #"foo\\"#)
    }

    /// 부분 일치·태그 비교도 같은 길로: 연산자·수식어는 보통 토큰과 같고 값만 원래 토큰
    @Test func tokenEndingInBackslashKeepsSubstringAndTagComparisons() throws {
        let substring = SpotlightProvider.term(token: #"a\"#, match: .substring, field: NSMetadataItemFSNameKey)
        #expect(try term(substring).op == .contains)
        #expect(try term(substring).value == #"a\"#)
        let plainSubstring = try #require(SpotlightProvider.term(token: "a", match: .substring, field: NSMetadataItemFSNameKey) as? NSComparisonPredicate)
        let fixedSubstring = try #require(substring as? NSComparisonPredicate)
        #expect(fixedSubstring.options == plainSubstring.options)

        let tag = try #require(SpotlightProvider.term(token: #"t\"#, match: .tags, field: SpotlightProvider.userTagsKey) as? NSComparisonPredicate)
        #expect(tag.predicateOperatorType == .beginsWith)
        #expect(tag.comparisonPredicateModifier == .any)
        #expect(tag.rightExpression.constantValue as? String == #"t\"#)
    }

    /// 한글 토큰: 파일 이름 단어 접두 OR 음절 상위 집합 (음절마다 CONTAINS 를 AND). 앱에서 nameFilter 로 좁힌다.
    @Test func hangulTokenAddsSyllableSupersetAlternative() throws {
        let all = try parts(of: SpotlightProvider.predicate(tokens: ["머신러닝"], contentTypeTrees: nil), type: .and)
        #expect(all.count == 2)
        let alternatives = try parts(of: all[0], type: .or)
        #expect(alternatives.count == 4, "이름 접두, 음절 상위 집합, 태그, 주석")
        let prefix = try term(alternatives[0])
        #expect(prefix.key == NSMetadataItemFSNameKey)
        #expect(prefix.op == .beginsWith)
        #expect(prefix.value == "머신러닝")
        let syllables = try parts(of: alternatives[1], type: .and).map(term)
        #expect(syllables.map(\.value) == ["머", "신", "러", "닝"])
        #expect(syllables.allSatisfy { $0.key == NSMetadataItemFSNameKey && $0.op == .contains })
        // 같은 질의를 NFD 로 쳐도 NFC 음절로 나뉜다
        let decomposed = try parts(of: SpotlightProvider.supersetPredicate(token: "머신".decomposedStringWithCanonicalMapping), type: .and).map(term)
        #expect(decomposed.map(\.value) == ["머", "신"])
    }

    @Test func multipleTokensAndContentTypesAreCombined() throws {
        let predicate = SpotlightProvider.predicate(
            tokens: ["보고서", "2026"],
            contentTypeTrees: ["public.folder", "public.image"]
        )
        let all = try parts(of: predicate, type: .and)
        #expect(all.count == 4)
        #expect(try term(parts(of: all[0], type: .or)[0]).value == "보고서")
        #expect(try term(parts(of: all[1], type: .or)[0]).value == "2026")
        #expect(try term(all[2]).op == .notEqualTo)

        let types = try parts(of: all[3], type: .or).map(term)
        #expect(types.map(\.key) == [NSMetadataItemContentTypeTreeKey, NSMetadataItemContentTypeTreeKey])
        #expect(types.map(\.op) == [.equalTo, .equalTo])
        #expect(types.map(\.value) == ["public.folder", "public.image"])
    }

    @Test func escapeQueryPatternEscapesBackslashQuoteAndWildcards() {
        #expect(SpotlightProvider.escapeQueryPattern("plain 이름") == "plain 이름")
        #expect(SpotlightProvider.escapeQueryPattern(#"a"b*c?d\e"#) == #"a\"b\*c\?d\\e"#)
    }

    @Test func escapeLikePatternLeavesQuotesAlone() {
        #expect(SpotlightProvider.escapeLikePattern(#"a"b*c?d\e"#) == #"a"b\*c\?d\\e"#)
    }

    @Test func contentTypeTreesFollowDefaultFileKinds() throws {
        #expect(SpotlightProvider.contentTypeTrees(for: [.folder, .image, .textFile]) == ["public.folder", "public.image", "public.text"])
        let documents = try #require(SpotlightProvider.contentTypeTrees(for: [.document]))
        #expect(Array(documents.prefix(4)) == [
            "com.adobe.pdf", "public.composite-content", "public.presentation", "public.spreadsheet",
        ])
        // Spotlight 트리에 composite 가 빠지는 hwp/hwpx/doc 는 형식 식별자를 직접 넣는다 (실행 중인 시스템이 붙인 식별자)
        for ext in ["hwp", "hwpx", "doc", "odt"] {
            let identifier = try #require(UTType(filenameExtension: ext)?.identifier)
            #expect(documents.contains(identifier), "\(ext) → \(identifier)")
        }
        #expect(Set(documents).count == documents.count)
        // .file 이 있으면 종류 제한 없음
        #expect(SpotlightProvider.contentTypeTrees(for: [.folder, .file]) == nil)
        // 파일이 아닌 종류만 있으면 빈 목록 (search 는 이때 아무것도 찾지 않는다)
        #expect(SpotlightProvider.contentTypeTrees(for: [.application, .contact]) == [])
        #expect(SpotlightProvider.contentTypeTrees(for: []) == [])
    }

    // MARK: - 종류 판정

    @Test(arguments: [
        ("public.folder", "Projects", ItemKind.folder),
        ("public.png", "a.png", .image),
        ("public.jpeg", "a.jpg", .image),
        ("public.plain-text", "a.txt", .textFile),
        ("public.swift-source", "a.swift", .textFile),
        ("net.daringfireball.markdown", "a.md", .textFile),
        ("public.json", "a.json", .textFile),
        ("com.adobe.pdf", "a.pdf", .document),
        ("org.openxmlformats.presentationml.presentation", "a.pptx", .document),
        ("org.openxmlformats.spreadsheetml.sheet", "a.xlsx", .document),
        ("public.zip-archive", "a.zip", .file),
        // 한글 문서: 한컴오피스가 선언한 형식, 앱이 없을 때의 동적 형식, 형식 정보 없음 모두 문서
        ("com.haansoft.hancomofficeviewer.mac.hwp", "a.hwp", .document),
        ("com.haansoft.hancomofficeviewer.mac.hwpx", "a.hwpx", .document),
        ("dyn.ah62d4rv4ge80w5xm", "a.hwp", .document),
        (nil, "보고서.hwp", .document),
        (nil, "보고서.HWPX", .document),
        ("com.microsoft.word.doc", "a.doc", .document),
        ("org.openxmlformats.wordprocessingml.document", "a.docx", .document),
        ("org.oasis-open.opendocument.text", "a.odt", .document),
        ("com.apple.iwork.keynote.sffkey", "a.key", .document),
        (nil, "photo.heic", .image),
        (nil, "notes.txt", .textFile),
        (nil, "report.pdf", .document),
        (nil, "data.qqqzzz", .file),
        (nil, "README", .file),
    ] as [(String?, String, ItemKind)])
    func kindFromContentTypeOrExtension(contentType: String?, fileName: String, expected: ItemKind) {
        #expect(SpotlightProvider.kind(contentType: contentType, fileName: fileName) == expected)
    }

    @Test func filesModeWordPrefixMatchesFileOrDisplayName() throws {
        let predicate = SpotlightProvider.predicate(
            tokens: ["report", "v2"],
            match: .wordPrefix,
            fields: [NSMetadataItemFSNameKey, NSMetadataItemDisplayNameKey],
            contentTypeTrees: nil
        )
        let all = try parts(of: predicate, type: .and)
        #expect(all.count == 3)
        for (index, token) in ["report", "v2"].enumerated() {
            let either = try parts(of: all[index], type: .or).map(term)
            #expect(either.map(\.key) == [
                NSMetadataItemFSNameKey, NSMetadataItemDisplayNameKey, SpotlightProvider.userTagsKey, SpotlightProvider.finderCommentKey,
            ])
            #expect(either.allSatisfy { $0.op == .beginsWith && $0.value == token })
        }
        #expect(try term(all[2]).op == .notEqualTo)
    }

    /// 부분 일치는 파일 이름 CONTAINS. 한글이 없는 토큰은 영문·숫자 덩어리마다, 한글은 음절마다 나뉜다.
    @Test(arguments: [
        ("final", ["final"]),
        ("최종", ["최", "종"]),
        (#"a"b*"#, ["a", "b"]),
        ("report_v2", ["report", "v", "2"]),
    ])
    func substringMatchIsFileNameContainsPerPiece(token: String, pieces: [String]) throws {
        let predicate = SpotlightProvider.predicate(
            tokens: [token],
            match: .substring,
            fields: [NSMetadataItemDisplayNameKey],
            contentTypeTrees: ["public.folder"]
        )
        let all = try parts(of: predicate, type: .and)
        #expect(all.count == 3)
        let terms = pieces.count == 1 ? [try term(all[0])] : try parts(of: all[0], type: .and).map(term)
        #expect(terms.map(\.value) == pieces)
        #expect(terms.allSatisfy { $0.key == NSMetadataItemFSNameKey && $0.op == .contains })
        #expect(terms.allSatisfy { $0.options.contains(.caseInsensitive) && $0.options.contains(.diacriticInsensitive) })
        // 종류가 하나면 OR 로 감싸지 않는다 (NSMetadataQuery 가 하위 술어 하나짜리 OR 를 거부한다)
        #expect(try term(all[2]).value == "public.folder")
    }

    /// 조각이 하나도 없는 토큰(문장 부호만)은 토큰 그대로 CONTAINS
    @Test func punctuationOnlyTokenFallsBackToLiteralContains() throws {
        let name = try term(SpotlightProvider.supersetPredicate(token: "?"))
        #expect(name.op == .contains)
        #expect(name.value == "?")
    }

    @Test(arguments: [
        ("머신러닝", ["머", "신", "러", "닝"]),
        ("가가나", ["가", "나"]),
        ("AI+X머신", ["AI", "X", "머", "신"]),
        ("6주차", ["6", "주", "차"]),
        ("v2.1", ["v", "2", "1"]),
        ("보고ㅅ", ["보", "고"]),
        ("ㅂㄱㅅ", []),
        ("?!", []),
    ])
    func piecesSplitSyllablesLettersAndDigits(token: String, expected: [String]) {
        #expect(SpotlightProvider.pieces(of: token) == expected)
    }

    /// NSMetadataQuery 는 하위 술어가 하나뿐인 AND/OR 를 받으면 앱을 끝낸다. 어떤 조합에서도 그런 복합 술어가 생기지 않아야 한다.
    @Test(arguments: [
        ([.folder], "open"),
        ([.folder], "re*rt 보*서"),
        ([.folder], "보"),
        ([.image], "보고서 a"),
        ([.document], "'x"),
        ([.textFile], "in 드론"),
        ([.folder, .image], "머신러닝 v2"),
    ] as [(Set<ItemKind>, String)])
    func predicatesNeverContainSingleChildCompounds(kinds: Set<ItemKind>, text: String) throws {
        // 값을 쓰므로 끝에 도메인의 값과 plist 파일을 지운다
        let suite = TestSupport.makeDefaults("spotlight")
        defer { suite.cleanup() }
        let settings = SettingsStore(defaults: suite.defaults)
        settings.defaultFileKinds = kinds
        let provider = SpotlightProvider(settings: settings)
        for raw in [text, "open " + text, "'" + text, "in " + text, "tags " + text] {
            let plan = try #require(provider.makePlan(for: QueryParser.parse(raw)), "\(raw)")
            for query in [plan.primary] + (plan.augment.map { [$0] } ?? []) {
                #expect(Self.compoundsWithFewerThanTwoChildren(query.predicate) == 0, "\(raw): \(query.predicate.predicateFormat)")
            }
        }
    }

    private static func compoundsWithFewerThanTwoChildren(_ predicate: NSPredicate) -> Int {
        guard let compound = predicate as? NSCompoundPredicate else { return 0 }
        let children = compound.subpredicates as? [NSPredicate] ?? []
        return (children.count < 2 ? 1 : 0) + children.map(compoundsWithFewerThanTwoChildren).reduce(0, +)
    }

    // MARK: - 이름 거르기

    @Test func nameFilterChecksSubstringInEitherNameIgnoringCaseAndNormalization() throws {
        let filter = try #require(NameContainsFilter(tokens: ["머신", "WINE"]))
        #expect(filter.accepts(displayName: nil, fileName: "머신러닝노트_3장-1_Wine Sample.pdf".decomposedStringWithCanonicalMapping))
        #expect(filter.accepts(displayName: "머신러닝 wine", fileName: "other"))
        #expect(!filter.accepts(displayName: "머신러닝", fileName: "머신러닝.pdf"))
        // 토큰이 한 이름 안에 모두 있지 않아도, 각 토큰이 어느 이름에든 있으면 된다
        #expect(filter.accepts(displayName: "머신", fileName: "wine.txt"))
    }

    @Test func nameFilterDropsComposingJamoAndIsNilWhenNothingLeft() throws {
        let filter = try #require(NameContainsFilter(tokens: ["보고ㅅ"]))
        #expect(filter.tokens == ["보고"])
        #expect(filter.accepts(displayName: "보고서.hwp", fileName: nil))
        #expect(NameContainsFilter(tokens: ["ㅂㄱㅅ"]) == nil)
        #expect(NameContainsFilter(tokens: []) == nil)
    }

    @Test func nameFilterRulesFollowMatchMode() {
        #expect(SpotlightProvider.nameFilter(tokens: ["보고서", "final"], match: .wordPrefix)?.tokens == ["보고서"])
        #expect(SpotlightProvider.nameFilter(tokens: ["report", "final"], match: .wordPrefix) == nil)
        #expect(SpotlightProvider.nameFilter(tokens: ["보고서", "final"], match: .substring)?.tokens == ["보고서", "final"])
        #expect(SpotlightProvider.nameFilter(tokens: ["드론"], match: .contents) == nil)
        #expect(SpotlightProvider.nameFilter(tokens: ["업무"], match: .tags) == nil)
        // 단어 접두는 태그·주석으로도 찾으므로 그쪽에 토큰이 있어도 받는다
        #expect(SpotlightProvider.nameFilter(tokens: ["보고서"], match: .wordPrefix)?.acceptsAnnotations == true)
        #expect(SpotlightProvider.nameFilter(tokens: ["최종"], match: .substring)?.acceptsAnnotations == false)
    }

    @Test func nameFilterAcceptsAnnotationValuesAsNames() throws {
        let filter = try #require(NameContainsFilter(tokens: ["회의"], acceptsAnnotations: true))
        #expect(!filter.accepts(displayName: "abc.pdf", fileName: "abc.pdf"))
        #expect(filter.accepts(names: ["abc.pdf", "업무", "주간 회의 자료"]), "주석에 토큰이 있다")
    }

    // MARK: - 와일드카드 · 태그

    /// 검색어의 `*`: Spotlight 문법의 가운데 `*` 는 NSPredicate 로 옮기면 글자 그대로가 되므로 조각마다 조건을 AND 하고 순서는 이름 거르기가 본다.
    /// 단어 접두는 첫 조각을 단어 접두, 나머지를 파일 이름 부분 일치로.
    @Test func wildcardTokenBecomesPiecesWithOrderedNameFilter() throws {
        let all = try parts(of: SpotlightProvider.predicate(tokens: ["re*rt"], contentTypeTrees: nil), type: .and)
        #expect(all.count == 2)
        let pieces = try parts(of: all[0], type: .and).map(term)
        #expect(pieces.map(\.key) == [NSMetadataItemFSNameKey, NSMetadataItemFSNameKey])
        #expect(pieces.map(\.op) == [.beginsWith, .contains])
        #expect(pieces.map(\.value) == ["re", "rt"])
        #expect(SpotlightProvider.nameFilter(tokens: ["re*rt", "final"], match: .wordPrefix)?.tokens == ["re*rt"])

        // `*` 로 시작하면 첫 조각도 부분 일치
        let leading = try parts(of: SpotlightProvider.predicate(tokens: ["*port"], contentTypeTrees: nil), type: .and)
        #expect(try term(leading[0]).op == .contains)
        #expect(try term(leading[0]).value == "port")

        // 내용·태그는 조각마다 접두
        let contents = try parts(of: SpotlightProvider.predicate(tokens: ["드*론"], match: .contents, fields: [], contentTypeTrees: nil), type: .and)
        #expect(try parts(of: contents[0], type: .and).map(term).map(\.value) == ["드", "론"])
    }

    @Test func starOnlyTokensAreDropped() {
        #expect(SpotlightProvider.tokens(of: "* re*rt **") == ["re*rt"])
    }

    @Test func nameFilterTreatsStarAsOrderedPieces() throws {
        let filter = try #require(NameContainsFilter(tokens: ["보*서"]))
        #expect(filter.accepts(displayName: nil, fileName: "주간보고서.hwp"))
        #expect(filter.accepts(displayName: nil, fileName: "보고 문서".decomposedStringWithCanonicalMapping))
        #expect(!filter.accepts(displayName: nil, fileName: "서식 보기"))
    }

    @Test func tagsPlanMatchesUserTagPrefixIncludingAppsWithoutNameFilter() throws {
        let plan = try #require(plan("tags 업무 빨"))
        #expect(plan.contentTypeTrees == nil)
        #expect(plan.augment == nil)
        #expect(plan.primary.nameFilter == nil)
        let primary = try parts(of: plan.primary.predicate, type: .and).map(term)
        #expect(primary.map(\.key) == [SpotlightProvider.userTagsKey, SpotlightProvider.userTagsKey], "앱 번들도 뺀다는 조건이 없다")
        #expect(primary.map(\.op) == [.beginsWith, .beginsWith])
        #expect(primary.map(\.value) == ["업무", "빨"])
    }

    /// 태그 이름은 Spotlight 결과의 kMDItemUserTags 로 (디스크를 다시 읽지 않는다)
    @Test func tagsPlanPrefixesSubtitleWithTheResultsTags() throws {
        let plan = try #require(plan("tags 업무"))
        #expect(plan.readsUserTags)
        #expect(self.plan("open 업무")?.readsUserTags == false)
        let item = plan.transform(MetadataResultValues(
            path: "/x/y/계획.txt", displayName: "계획.txt", fileName: "계획.txt", contentType: "public.plain-text", userTags: ["업무", "빨강"]
        ))
        #expect(item.subtitle == "\(SpotlightProvider.tagsLabel) 업무, 빨강 · /x/y")
        #expect(item.payload["match"] == "tags")
        let untagged = plan.transform(MetadataResultValues(path: "/x/y/a.txt", displayName: "a.txt", fileName: "a.txt", contentType: nil))
        #expect(untagged.subtitle == "/x/y")
    }

    /// 앱 색인은 태그를 모르므로 태그 검색 범위에 앱 검색 폴더(/Applications 등)를 넣는다. 다른 모드는 그대로.
    @Test func tagsPlanAlsoSearchesAppFolders() throws {
        let tagged = try #require(plan("tags 업무"))
        let scopes = tagged.scopes.compactMap { $0 as? String }
        #expect(scopes.contains("/Applications"))
        #expect(tagged.filter.rejection(for: "/Applications/Xcode.app") == nil)
        let named = try #require(plan("open 업무"))
        #expect(!named.scopes.compactMap { $0 as? String }.contains("/Applications"))
    }

    /// 결과 한 줄의 판정: 이름이 맞으면 태그·주석을 읽지 않고, 맞지 않으면 acceptsAnnotations 일 때만 읽어 본다
    @Test func resultFilterReadsAnnotationsOnlyWhenNameMissesAndAllowed() throws {
        var reads = 0
        let annotations = { () -> [String] in
            reads += 1
            return ["업무", "주간 회의 자료"]
        }
        let lenient = try #require(NameContainsFilter(tokens: ["회의"], acceptsAnnotations: true))
        #expect(lenient.accepts(displayName: "회의록.pdf", fileName: nil, annotations: annotations))
        #expect(reads == 0, "이름이 맞으면 읽지 않는다")
        #expect(lenient.accepts(displayName: "abc.pdf", fileName: "abc.pdf", annotations: annotations))
        #expect(reads == 1)
        let strict = try #require(NameContainsFilter(tokens: ["회의"]))
        #expect(!strict.accepts(displayName: "abc.pdf", fileName: "abc.pdf", annotations: annotations))
        #expect(reads == 1, "acceptsAnnotations 가 아니면 읽지 않는다")
    }

    /// 앱 검색의 와일드카드: `*` 를 뺀 글자로 매칭하고 조각 순서로 거른다. 계산기 수식은 와일드카드가 아니다.
    @Test func appSearchWildcardPatterns() {
        #expect(AppIndexProvider.wildcardPatterns(in: QueryParser.parse("vis*code")).map(\.pieces) == [["vis", "code"]])
        #expect(AppIndexProvider.wildcardPatterns(in: QueryParser.parse("saf* x")).map(\.pieces) == [["saf"]])
        #expect(AppIndexProvider.wildcardPatterns(in: QueryParser.parse("2*3")).isEmpty)
        #expect(AppIndexProvider.wildcardPatterns(in: QueryParser.parse("safari")).isEmpty)
        #expect(AppIndexProvider.wildcardPatterns(in: QueryParser.parse("*")).isEmpty)
    }

    @Test func appBundleContentTypeIsApplicationKind() {
        #expect(SpotlightProvider.kind(contentType: UTType.applicationBundle.identifier, fileName: "Tool.app") == .application)
    }

    @Test func contentsMatchUsesTextContentIgnoringNameFields() throws {
        let predicate = SpotlightProvider.predicate(
            tokens: ["드론", "비행"],
            match: .contents,
            fields: [NSMetadataItemDisplayNameKey],
            contentTypeTrees: nil
        )
        let all = try parts(of: predicate, type: .and)
        #expect(all.count == 3)
        let terms = try all.prefix(2).map(term)
        #expect(terms.map(\.key) == [SpotlightProvider.contentsKey, SpotlightProvider.contentsKey])
        #expect(terms.map(\.op) == [.beginsWith, .beginsWith])
        #expect(terms.map(\.value) == ["드론", "비행"])
    }

    // MARK: - 계획

    private func plan(_ raw: String, configure: (SettingsStore) -> Void = { _ in }) -> SpotlightProvider.SearchPlan? {
        let settings = TestSupport.makeSettings()
        configure(settings)
        return SpotlightProvider(settings: settings).makePlan(for: QueryParser.parse(raw, keywords: ["caf"]))
    }

    @Test func defaultModePlanUsesFileNameWordPrefixWithKindsAndSubstringAugment() throws {
        let plan = try #require(plan("report final"))
        #expect(plan.tokens == ["report", "final"])
        // 새 설치의 기본 종류: 폴더, 이미지, 텍스트, 문서
        #expect(plan.contentTypeTrees == SpotlightProvider.contentTypeTrees(for: [.folder, .image, .textFile, .document]))
        #expect(plan.contentTypeTrees?.contains("public.composite-content") == true)
        let primary = try parts(of: plan.primary.predicate, type: .and)
        #expect(primary.count == 4)
        let first = try term(parts(of: primary[0], type: .or)[0])
        #expect(first.key == NSMetadataItemFSNameKey)
        #expect(first.op == .beginsWith)
        #expect(plan.primary.nameFilter == nil)
        let augment = try #require(plan.augment)
        let augmentParts = try parts(of: augment.predicate, type: .and)
        #expect(try term(augmentParts[0]).op == .contains)
        #expect(augmentParts.count == 4)
        #expect(augment.nameFilter?.tokens == ["report", "final"])
    }

    /// 한글 토큰만 있으면 본 질의가 이미 부분 일치(음절 상위 집합)라 보강하지 않는다
    @Test func hangulOnlyDefaultPlanFiltersNamesAndSkipsAugment() throws {
        let plan = try #require(plan("보고서 최종"))
        #expect(plan.augment == nil)
        #expect(plan.primary.nameFilter?.tokens == ["보고서", "최종"])
        let mixed = try #require(self.plan("보고서 v2"))
        #expect(mixed.augment != nil)
        #expect(mixed.primary.nameFilter?.tokens == ["보고서"])
    }

    @Test func documentKindAddsDocumentTypesToDefaultPlan() throws {
        let plan = try #require(plan("보고서") { $0.defaultFileKinds = [.document] })
        let trees = try #require(plan.contentTypeTrees)
        #expect(trees.contains("public.composite-content"))
        #expect(trees.contains(try #require(UTType(filenameExtension: "hwp")?.identifier)))
    }

    @Test func openModePlanAlsoMatchesDisplayNameWithoutKindLimit() throws {
        let plan = try #require(plan("open report"))
        #expect(plan.contentTypeTrees == nil)
        let primary = try parts(of: plan.primary.predicate, type: .and)
        #expect(primary.count == 2)
        #expect(try parts(of: primary[0], type: .or).map(term).map(\.key) == [
            NSMetadataItemFSNameKey, NSMetadataItemDisplayNameKey, SpotlightProvider.userTagsKey, SpotlightProvider.finderCommentKey,
        ])
        #expect(plan.augment != nil)

        // 한글: 파일 이름·표시 이름 단어 접두 + 음절 상위 집합
        let korean = try #require(self.plan("open 보고서"))
        let alternatives = try parts(of: try parts(of: korean.primary.predicate, type: .and)[0], type: .or)
        #expect(alternatives.count == 5, "파일 이름, 표시 이름, 음절 상위 집합, 태그, 주석")
        #expect(korean.primary.nameFilter?.tokens == ["보고서"])
    }

    @Test func quotePlanIsSubstringWithoutAugment() throws {
        let plan = try #require(plan("'최종"))
        #expect(plan.contentTypeTrees == nil)
        #expect(plan.augment == nil)
        #expect(plan.primary.nameFilter?.tokens == ["최종"])
        let primary = try parts(of: plan.primary.predicate, type: .and)
        #expect(try parts(of: primary[0], type: .and).map(term).map(\.value) == ["최", "종"])
    }

    @Test func inPlanSearchesContentsAndMarksSubtitle() throws {
        let plan = try #require(plan("in 드론"))
        #expect(plan.augment == nil)
        #expect(plan.primary.nameFilter == nil)
        let primary = try parts(of: plan.primary.predicate, type: .and)
        #expect(try term(primary[0]).key == SpotlightProvider.contentsKey)
        let item = plan.transform(MetadataResultValues(path: "/x/y/계획.txt", displayName: "계획.txt", fileName: "계획.txt", contentType: "public.plain-text"))
        #expect(item.subtitle == "\(SpotlightProvider.contentsMatchLabel) · /x/y")
        #expect(item.payload["match"] == "contents")
    }

    @Test(arguments: ["caf 1h", "", "   ", "open ", "'", "in ", "tags "])
    func noPlanForKeywordOrEmptyQueries(raw: String) {
        #expect(plan(raw) == nil)
    }

    @Test func noPlanWhenOnlyNonFileKindsAreSelected() {
        #expect(plan("보고서") { $0.defaultFileKinds = [.application] } == nil)
    }

    // MARK: - 경로 규칙

    @Test func pathFilterAllowsOnlyListedLibrarySubpathsAndSkipsNoisyFolders() {
        let filter = ResultPathFilter(
            libraryPrefix: "/Users/me/Library/",
            allowedLibraryPrefixes: ["/Users/me/Library/CloudStorage/", "/Users/me/Library/Mobile Documents/"],
            includeHome: true,
            extraScopes: ["/Users/me/Library/CloudStorage", "/Users/me/Library/Mobile Documents"]
        )
        #expect(filter.rejection(for: "/Users/me/Documents/a.hwp") == nil)
        #expect(filter.rejection(for: "/Users/me/Library/CloudStorage/OneDrive/a.hwp") == nil)
        #expect(filter.rejection(for: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/a.pdf") == nil)
        #expect(filter.rejection(for: "/Users/me/Library/Application Support/x/a.pdf") == .library)
        #expect(filter.rejection(for: "/Users/me/Library/CloudStorageX/a.pdf") == .library)
        #expect(filter.rejection(for: "/Users/me/proj/node_modules/a/README.md") == .noisyFolder)
        #expect(ResultPathFilter.acceptAll.rejection(for: "/Users/me/proj/node_modules/a/README.md") == nil)
    }

    @Test func pathFilterWithoutHomeKeepsOnlyExtraScopes() {
        let filter = ResultPathFilter(
            libraryPrefix: "/Users/me/Library/",
            allowedLibraryPrefixes: [],
            includeHome: false,
            extraScopes: ["/Volumes/Work"]
        )
        #expect(filter.rejection(for: "/Volumes/Work/a.pdf") == nil)
        #expect(filter.rejection(for: "/Volumes/Workshop/a.pdf") == .outsideScopes)
        #expect(filter.rejection(for: "/Users/me/Documents/a.pdf") == .outsideScopes)
    }

    // MARK: - 결과 거르기

    @Test(arguments: [
        ("/Users/me/proj/node_modules/lodash/index.js", true),
        ("/Users/me/proj/.build/debug/App", true),
        ("/Users/me/Library/Developer/Xcode/DerivedData/X/Build", true),
        ("/Users/me/proj/target/classes/A.class", true),
        ("/Users/me/.Trash/old.txt", true),
        ("/Users/me/node_modules", false),
        ("/Users/me/proj/.git", false),
        ("/Users/me/targets/a.txt", false),
        ("/Users/me/Documents/report.pdf", false),
        ("/", false),
        ("file.txt", false),
    ])
    func noisyFoldersAreDetectedOnlyAboveTheItem(path: String, expected: Bool) {
        #expect(SpotlightProvider.isInsideNoisyFolder(path) == expected)
    }

    @Test(arguments: [
        ("/", 0),
        ("/Users/me", 0),
        ("/Users/me/Downloads", 0),
        ("/Users/me/Documents/a", 2),
        ("/Users/me/Documents/a/b/c.txt", 6),
        ("/a/b/c/d/e/f/g/h/i/j/k/l", 18),
        ("/a/b/c/d/e/f/g/h/i/j/k/l/m/n/o/p", 20),
    ])
    func depthPenaltyIsTwoPerLevelBelowHomeChildrenCappedAt20(path: String, expected: Int) {
        #expect(SpotlightProvider.depthPenalty(path) == expected)
    }

    // MARK: - 항목 변환

    @Test func makeItemForFolderUsesDepthPenaltyAndTildeSubtitle() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let path = "/\(home)/Documents/Projects"
        let item = SpotlightProvider.makeItem(path: path, displayName: "Projects", fileName: "Projects", contentType: "public.folder")

        #expect(item.id == "file:" + path)
        #expect(item.path == path)
        #expect(item.kind == .folder)
        #expect(item.kindPriority == 60 - SpotlightProvider.depthPenalty(path))
        #expect(item.subtitle == "~/Documents")
        #expect(item.icon == .fileAtPath(path))
        #expect(item.matchKeys == ["Projects"])
    }

    @Test func makeItemForKoreanFileAddsBaseNameAndHangulKeys() {
        let path = "/Volumes/Data/보고서.txt"
        let item = SpotlightProvider.makeItem(
            path: path,
            displayName: "보고서.txt".decomposedStringWithCanonicalMapping,
            fileName: "보고서.txt",
            contentType: "public.plain-text"
        )
        #expect(item.title == "보고서.txt")
        #expect(item.title.unicodeScalars.count == 7)
        #expect(item.kind == .textFile)
        #expect(item.kindPriority == 40)
        #expect(item.subtitle == "/Volumes/Data")
        #expect(Array(item.matchKeys.prefix(2)) == ["보고서.txt", "보고서"])
        #expect(item.matchKeys.contains("ㅂㄱㅅ"))
        #expect(item.matchKeys.contains(Hangul.decompose("보고서")))
    }

    /// 확장자를 숨긴 파일처럼 표시 이름과 파일 이름이 다르면 파일 이름도 매칭 키가 된다
    @Test func makeItemAddsFileNameKeyWhenDisplayNameDiffers() {
        let item = SpotlightProvider.makeItem(path: "/x/보고서.hwp", displayName: "보고서", fileName: "보고서.hwp", contentType: nil)
        #expect(item.title == "보고서")
        #expect(Array(item.matchKeys.prefix(2)) == ["보고서", "보고서.hwp"])
        #expect(item.kind == .document)
    }

    @Test func makeItemFallsBackToFileNameThenPath() {
        let emptyDisplay = SpotlightProvider.makeItem(path: "/x/y/a.png", displayName: "", fileName: "a.png", contentType: nil)
        #expect(emptyDisplay.title == "a.png")
        #expect(emptyDisplay.kind == .image)

        let noNames = SpotlightProvider.makeItem(path: "/x/y/notes.md", displayName: nil, fileName: nil, contentType: nil)
        #expect(noNames.title == "notes.md")
        #expect(noNames.matchKeys == ["notes.md", "notes"])
        #expect(noNames.kind == .textFile)
    }

    // MARK: - 파일 날짜 (recency)

    @Test func recencyIsLaterOfLastUsedAndContentModification() {
        let older = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let newer = older.addingTimeInterval(3600)
        #expect(SpotlightProvider.recency(lastUsed: older, modified: newer) == newer)
        #expect(SpotlightProvider.recency(lastUsed: newer, modified: older) == newer)
        #expect(SpotlightProvider.recency(lastUsed: older, modified: nil) == older)
        #expect(SpotlightProvider.recency(lastUsed: nil, modified: newer) == newer)
        #expect(SpotlightProvider.recency(lastUsed: nil, modified: nil) == nil)
    }

    @Test func metadataDatesBecomeItemRecencyInEveryMode() throws {
        let opened = Date(timeIntervalSinceReferenceDate: 790_000_000)
        let modified = opened.addingTimeInterval(-86_400)
        let values = MetadataResultValues(
            path: "/x/y/보고서.hwp", displayName: "보고서", fileName: "보고서.hwp", contentType: nil,
            lastUsedDate: opened, contentModificationDate: modified
        )
        #expect(SpotlightProvider.makeItem(values, matchedInContents: false).recency == opened)
        #expect(SpotlightProvider.makeItem(values, matchedInContents: true).recency == opened)
        // 기본·파일(open, ')·내용(in) 모드 모두 같은 변환을 지난다
        for raw in ["보고서", "open 보고서", "'보고서", "in 보고서"] {
            let plan = try #require(plan(raw), "\(raw)")
            #expect(plan.transform(values).recency == opened, "\(raw)")
        }
        // 연 적이 없는 파일은 수정 시각, 날짜가 하나도 없으면 nil (예전 값만 주는 호출도 그대로 된다)
        var neverOpened = values
        neverOpened.lastUsedDate = nil
        #expect(SpotlightProvider.makeItem(neverOpened, matchedInContents: false).recency == modified)
        let undated = MetadataResultValues(path: "/x/y/a.txt", displayName: "a.txt", fileName: "a.txt", contentType: nil)
        #expect(SpotlightProvider.makeItem(undated, matchedInContents: false).recency == nil)
        #expect(SpotlightProvider.makeItem(path: "/x/y/a.txt", displayName: "a.txt", fileName: "a.txt", contentType: nil).recency == nil)
    }

    @Test func preRankKeepsRecentLongNamesOverOldShortNamesWhenOverLimit() {
        // 같은 prefix 띠: 최종 순위(Ranker)처럼 날짜로 다시 매기므로, 이름이 길어도 최근 파일이 자르기에서 살아남는다
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func dated(_ title: String, daysAgo: Double?) -> SearchItem {
            var item = file(title)
            item.recency = daysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
            return item
        }
        let items = [
            dated("Re.txt", daysAgo: 900),
            dated("Report.pdf", daysAgo: 400),
            dated("Research notes final draft.docx", daysAgo: 1),
            dated("Resume 2026 version 3 final.pages", daysAgo: 3),
            dated("Ref.md", daysAgo: nil),
        ]
        let ranked = SpotlightProvider.preRank(items, queryText: "re", limit: 2, now: now)
        #expect(ranked.map(\.title) == ["Research notes final draft.docx", "Resume 2026 version 3 final.pages"])
        // 날짜가 없으면 예전처럼 짧은 이름
        let undated = items.map { item -> SearchItem in
            var copy = item
            copy.recency = nil
            return copy
        }
        #expect(SpotlightProvider.preRank(undated, queryText: "re", limit: 2, now: now).map(\.title) == ["Re.txt", "Ref.md"])
    }

    // MARK: - 사전 순위

    private func file(_ title: String, priority: Int = 40, tag: String = "") -> SearchItem {
        SearchItem(id: "file:/p/\(title)\(tag)", title: title, kind: .file, path: "/p/\(title)\(tag)", kindPriority: priority)
    }

    @Test func preRankKeepsEverythingWithinLimitInSpotlightOrder() {
        let items = [file("Zebra"), file("Downloads"), file("Apple")]
        #expect(SpotlightProvider.preRank(items, queryText: "down", limit: 3).map(\.id) == items.map(\.id))
    }

    @Test func preRankKeepsBestNameMatchesWhenOverLimit() {
        let items = [file("Zebra notes"), file("My Download Folder"), file("Downloads"), file("Unrelated")]
        let ranked = SpotlightProvider.preRank(items, queryText: "down", limit: 2)
        #expect(ranked.map(\.title) == ["Downloads", "My Download Folder"])
    }

    @Test func preRankBreaksTiesByPriorityThenSpotlightOrder() {
        let items = [
            file("Report", priority: 30, tag: "-deep"),
            file("Report", priority: 40, tag: "-first"),
            file("Report", priority: 40, tag: "-second"),
            file("Report", priority: 58, tag: "-folder"),
        ]
        let ranked = SpotlightProvider.preRank(items, queryText: "report", limit: 3)
        #expect(ranked.map(\.id) == ["file:/p/Report-folder", "file:/p/Report-first", "file:/p/Report-second"])
    }

    @Test func preRankUsesKeyboardLayoutFallbackBelowDirectMatches() {
        // "ekdns" 는 한글 자판으로 "다운"
        let items = [file("Zebra"), file("다운로드"), file("ekdns.txt")]
        let ranked = SpotlightProvider.preRank(items, queryText: "ekdns", limit: 2)
        #expect(ranked.map(\.title) == ["ekdns.txt", "다운로드"])
    }

    // MARK: - 계산기 질의

    @Test(arguments: ["1+2*3", "200+10%", "sqrt(2)*3", "2^10"])
    func arithmeticQueriesSkipSpotlightInDefaultMode(raw: String) {
        let settings = TestSupport.makeSettings()
        let provider = SpotlightProvider(settings: settings)
        #expect(Calculator.isLikelyExpression(raw))
        #expect(provider.makePlan(for: QueryParser.parse(raw)) == nil, "\(raw): 계산기 줄이 바로 고정되므로 Spotlight 는 돌지 않는다")
        // 파일 모드에서는 사용자가 파일을 찾겠다고 한 것이므로 돈다
        #expect(provider.makePlan(for: QueryParser.parse(" " + raw)) != nil, "\(raw): 파일 모드")
    }

    @Test(arguments: ["2024", "safari", "보고서 3"])
    func nonArithmeticQueriesStillRunSpotlight(raw: String) {
        let settings = TestSupport.makeSettings()
        let provider = SpotlightProvider(settings: settings)
        #expect(provider.makePlan(for: QueryParser.parse(raw)) != nil, "\(raw)")
    }
}
