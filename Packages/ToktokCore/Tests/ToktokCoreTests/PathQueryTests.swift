import Foundation
import Testing
@testable import ToktokCore

@Suite("PathQuery 경로 탐색 질의")
struct PathQueryTests {
    private let home = "/Users/me"

    // MARK: - 나누기

    @Test(arguments: [
        ("/", "/", ""),
        ("/Us", "/", "Us"),
        ("/Users/", "/Users/", ""),
        ("/Users/me/Doc", "/Users/me/", "Doc"),
        ("~", "~/", ""),
        ("~/", "~/", ""),
        ("~/Doc", "~/", "Doc"),
        ("~/Documents/보고", "~/Documents/", "보고"),
        ("~/a b/c d", "~/a b/", "c d"),
    ])
    func splitsFolderAndFragment(raw: String, folder: String, fragment: String) throws {
        let query = try #require(PathQuery.parse(raw))
        #expect(query.folderInput == folder)
        #expect(query.fragment == fragment)
    }

    @Test(arguments: ["", "abc", " /Users", "~me", "~abc/", "'~/", "open /"])
    func otherInputsAreNotPathQueries(raw: String) {
        #expect(PathQuery.parse(raw) == nil)
    }

    @Test func homeShorthandExpandsToHomeFolder() throws {
        #expect(try #require(PathQuery.parse("~")).folderPath(home: home) == "/Users/me")
        #expect(try #require(PathQuery.parse("~/")).folderPath(home: home) == "/Users/me")
        #expect(try #require(PathQuery.parse("~/Documents/x")).folderPath(home: home) == "/Users/me/Documents")
        #expect(try #require(PathQuery.parse("~/Documents/x")).usesHomeShorthand)
        #expect(try #require(PathQuery.parse("/Users/x")).usesHomeShorthand == false)
    }

    @Test func folderPathResolvesDotSegmentsAndRepeatedSlashes() throws {
        #expect(try #require(PathQuery.parse("/Users//me/./a/../")).folderPath(home: home) == "/Users/me")
        #expect(try #require(PathQuery.parse("/../..//")).folderPath(home: home) == "/")
        #expect(try #require(PathQuery.parse("~/../")).folderPath(home: home) == "/Users")
    }

    @Test func dotFragmentIncludesHiddenFiles() throws {
        #expect(try #require(PathQuery.parse("~/.")).includesHidden)
        #expect(try #require(PathQuery.parse("~/.zsh")).includesHidden)
        #expect(try #require(PathQuery.parse("~/zsh")).includesHidden == false)
        #expect(try #require(PathQuery.parse("~/")).includesHidden == false)
    }

    // MARK: - 조각 거르기

    @Test func fragmentMatchesNamePrefixIgnoringCaseAndWidth() throws {
        let query = try #require(PathQuery.parse("~/doc"))
        #expect(query.matches("Documents"))
        #expect(query.matches("DOC.txt"))
        #expect(!query.matches("my doc"))
        #expect(try #require(PathQuery.parse("~/")).matches("anything"))
    }

    @Test func hangulFragmentMatchesDecomposedNamesAndCompositionInProgress() throws {
        // 파일 이름이 NFD(자모 분리)로 저장돼 있어도 맞는다
        let nfdName = "회의록.txt".decomposedStringWithCanonicalMapping
        #expect(try #require(PathQuery.parse("~/회의")).matches(nfdName))
        // 입력기가 "회의" 를 조합하는 중간 상태("회ㅇ")도 접두로 맞는다
        #expect(try #require(PathQuery.parse("~/회ㅇ")).matches("회의록.txt"))
        #expect(!(try #require(PathQuery.parse("~/의")).matches("회의록.txt")))
    }

    @Test func wildcardFragmentSkipsUnknownParts() throws {
        let query = try #require(PathQuery.parse("~/re*rt"))
        #expect(query.matches("report.pdf"))
        #expect(query.matches("Retro art"))
        #expect(!query.matches("art report"), "첫 조각은 이름 맨 앞")
        #expect(try #require(PathQuery.parse("~/*port")).matches("report.pdf"), "* 로 시작하면 어디든")
    }

    // MARK: - 상위·표기

    @Test func parentInputGoesUpOneFolderKeepingNotation() throws {
        #expect(try #require(PathQuery.parse("~/Documents/a/")).parentInput(home: home) == "~/Documents/")
        #expect(try #require(PathQuery.parse("~/Documents/")).parentInput(home: home) == "~/")
        // 홈의 상위는 홈 밖이라 절대 경로로
        #expect(try #require(PathQuery.parse("~/")).parentInput(home: home) == "/Users/")
        #expect(try #require(PathQuery.parse("/Users/")).parentInput(home: home) == "/")
        #expect(try #require(PathQuery.parse("/")).parentInput(home: home) == nil)
        // 조각은 버린다: 지금 폴더의 상위
        #expect(try #require(PathQuery.parse("/Users/me/x")).parentInput(home: home) == "/Users/")
    }

    @Test func inputForFolderAndFileUsesHomeShorthandOnlyInsideHome() {
        #expect(PathQuery.input(forFolder: "/Users/me/Documents", home: home, useHomeShorthand: true) == "~/Documents/")
        #expect(PathQuery.input(forFolder: "/Users/me", home: home, useHomeShorthand: true) == "~/")
        #expect(PathQuery.input(forFolder: "/Users/me/Documents", home: home, useHomeShorthand: false) == "/Users/me/Documents/")
        #expect(PathQuery.input(forFolder: "/Applications", home: home, useHomeShorthand: true) == "/Applications/")
        #expect(PathQuery.input(forFolder: "/", home: home, useHomeShorthand: true) == "/")
        #expect(PathQuery.input(forFolder: "/Users/meow", home: home, useHomeShorthand: true) == "/Users/meow/", "이름이 홈으로 시작할 뿐인 폴더")
        #expect(PathQuery.input(forFile: "/Users/me/a.txt", home: home, useHomeShorthand: true) == "~/a.txt")
        #expect(PathQuery.input(forFile: "/tmp/a.txt", home: home, useHomeShorthand: true) == "/tmp/a.txt")
    }
}

@Suite("DirectoryListing 폴더 내용 거르기·정렬")
struct DirectoryListingTests {
    private let day: TimeInterval = 86_400
    private func date(_ days: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + days * day) }

    private var entries: [DirectoryEntry] {
        [
            DirectoryEntry(name: "file10.txt", isFolder: false, created: date(1), modified: date(5)),
            DirectoryEntry(name: "file2.txt", isFolder: false, created: date(2), modified: date(4)),
            DirectoryEntry(name: "Zeta", isFolder: true, created: date(3), modified: date(1)),
            DirectoryEntry(name: "alpha", isFolder: true, created: date(0), modified: date(6)),
            DirectoryEntry(name: ".hidden", isFolder: false, created: date(9), modified: date(9)),
        ]
    }

    private func names(_ raw: String, showsHidden: Bool = false, order: DirectorySortOrder = .name, foldersFirst: Bool = true) throws -> [String] {
        let query = try #require(PathQuery.parse(raw))
        return DirectoryListing.entries(entries, matching: query, showsHidden: showsHidden, order: order, foldersFirst: foldersFirst).map(\.name)
    }

    @Test func nameOrderPutsFoldersFirstAndComparesNumbersNaturally() throws {
        #expect(try names("/x/") == ["alpha", "Zeta", "file2.txt", "file10.txt"])
        #expect(try names("/x/", foldersFirst: false) == ["alpha", "file2.txt", "file10.txt", "Zeta"])
    }

    @Test func dateOrdersShowNewestFirst() throws {
        #expect(try names("/x/", order: .created) == ["Zeta", "alpha", "file2.txt", "file10.txt"])
        #expect(try names("/x/", order: .modified, foldersFirst: false) == ["alpha", "file10.txt", "file2.txt", "Zeta"])
    }

    @Test func hiddenFilesNeedDotFragmentOrSetting() throws {
        #expect(try !names("/x/").contains(".hidden"))
        #expect(try names("/x/.") == [".hidden"])
        #expect(try names("/x/", showsHidden: true).contains(".hidden"))
    }

    /// macOS 숨김 플래그 항목은 빈 조각 목록에서 감추고, 이름을 치면 보인다 (`.` 으로는 닿을 수 없다)
    @Test func flagHiddenEntriesAppearOnlyWhenNamedOrSettingIsOn() throws {
        let all = entries + [DirectoryEntry(name: "usr", isFolder: true, isHidden: true)]
        func visible(_ raw: String, showsHidden: Bool = false) throws -> [String] {
            DirectoryListing.entries(all, matching: try #require(PathQuery.parse(raw)), showsHidden: showsHidden, order: .name, foldersFirst: true).map(\.name)
        }
        #expect(try !visible("/").contains("usr"))
        #expect(try visible("/us") == ["usr"])
        #expect(try visible("/", showsHidden: true).contains("usr"))
        #expect(try visible("/.") == [".hidden"], "`.` 조각은 이름이 `.` 인 것만")
    }

    @Test func fragmentFiltersByPrefix() throws {
        #expect(try names("/x/fi") == ["file2.txt", "file10.txt"])
        #expect(try names("/x/z") == ["Zeta"])
        #expect(try names("/x/q").isEmpty)
    }

    @Test func missingDatesSortLast() {
        let undated = [
            DirectoryEntry(name: "b", isFolder: false, created: nil, modified: nil),
            DirectoryEntry(name: "a", isFolder: false, created: nil, modified: date(1)),
        ]
        #expect(DirectoryListing.sorted(undated, order: .modified, foldersFirst: true).map(\.name) == ["a", "b"])
        #expect(DirectoryListing.sorted(undated, order: .created, foldersFirst: true).map(\.name) == ["a", "b"], "날짜가 없으면 이름순")
    }
}

@Suite("WildcardPattern 와일드카드")
struct WildcardPatternTests {
    @Test func tokensWithoutStarAreNotPatterns() {
        #expect(WildcardPattern("report") == nil)
        #expect(WildcardPattern.containsWildcard("re*rt"))
        #expect(!WildcardPattern.containsWildcard("report"))
    }

    @Test func piecesMustAppearInOrder() throws {
        let pattern = try #require(WildcardPattern("re*rt"))
        #expect(pattern.pieces == ["re", "rt"])
        #expect(pattern.matches("final report v2", anchored: false))
        #expect(pattern.matches("REPORT", anchored: false))
        #expect(!pattern.matches("rt then re", anchored: false))
        #expect(!pattern.matches("rest", anchored: false))
    }

    @Test func anchoredPatternStartsAtNameUnlessLeadingStar() throws {
        #expect(try #require(WildcardPattern("re*rt")).matches("report", anchored: true))
        #expect(!(try #require(WildcardPattern("re*rt")).matches("a report", anchored: true)))
        #expect(try #require(WildcardPattern("*rt")).matches("a report", anchored: true))
    }

    @Test func starAloneMatchesEverything() throws {
        let pattern = try #require(WildcardPattern("*"))
        #expect(pattern.pieces.isEmpty)
        #expect(pattern.matches("anything", anchored: true))
    }

    @Test func matchesNFDNamesAndStripsStarsForScoring() throws {
        #expect(try #require(WildcardPattern("회*록")).matches("회의록".decomposedStringWithCanonicalMapping, anchored: true))
        #expect(WildcardPattern.strippingWildcards("re*rt*") == "rert")
        #expect(WildcardPattern.strippingWildcards("report") == "report")
    }
}
