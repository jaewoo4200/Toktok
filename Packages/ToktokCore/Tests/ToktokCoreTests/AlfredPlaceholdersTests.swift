import Foundation
import Testing
@testable import ToktokCore

/// 고정 시각: 2026-11-15 (일) 09:30:45 KST = 00:30:45 UTC
private enum Fixture {
    static let seoul = TimeZone(identifier: "Asia/Seoul")!
    static let utc = TimeZone(identifier: "UTC")!
    static let posix = Locale(identifier: "en_US_POSIX")
    static let korean = Locale(identifier: "ko_KR")
    static let uuid = UUID(uuidString: "12345678-9ABC-DEF0-1234-56789ABCDEF0")!

    static let now: Date = {
        var components = DateComponents()
        (components.year, components.month, components.day) = (2026, 11, 15)
        (components.hour, components.minute, components.second) = (9, 30, 45)
        components.timeZone = seoul
        return Calendar(identifier: .gregorian).date(from: components)!
    }()

    static func placeholders(
        locale: Locale = posix,
        timeZone: TimeZone = seoul,
        clipboard: [String] = [],
        snippets: [String: String] = [:],
        constants: [String: String] = [:],
        marksCursor: Bool = false,
        randomInt: @escaping (ClosedRange<Int>) -> Int = { $0.lowerBound }
    ) -> AlfredPlaceholders {
        AlfredPlaceholders(context: AlfredPlaceholderContext(
            now: now,
            timeZone: timeZone,
            locale: locale,
            clipboard: { clipboard.indices.contains($0) ? clipboard[$0] : nil },
            snippet: { snippets[$0] },
            constants: constants,
            marksCursor: marksCursor,
            randomInt: randomInt,
            makeUUID: { uuid }
        ))
    }

    /// 스타일 선택이 맞는지 볼 때 기준값 (같은 로캘·시간대의 DateFormatter)
    static func styled(_ date: Date = now, date dateStyle: DateFormatter.Style, time timeStyle: DateFormatter.Style, locale: Locale = posix) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = seoul
        formatter.dateStyle = dateStyle
        formatter.timeStyle = timeStyle
        return formatter.string(from: date)
    }
}

@Suite("AlfredPlaceholders: clipboard")
struct AlfredPlaceholdersClipboardTests {
    private let placeholders = Fixture.placeholders(clipboard: ["  Current ", "previous", "older"])

    @Test func latestAndHistoryIndex() {
        #expect(placeholders.resolve("clipboard") == "  Current ")
        #expect(placeholders.resolve("clipboard:0") == "  Current ")
        #expect(placeholders.resolve("clipboard:1") == "previous")
        #expect(placeholders.resolve("clipboard:2") == "older")
        #expect(placeholders.resolve("Clipboard") == "  Current ")
    }

    @Test func missingHistoryEntryIsEmpty() {
        #expect(placeholders.resolve("clipboard:9") == "")
        #expect(Fixture.placeholders().resolve("clipboard") == "")
    }

    @Test func badIndexKeepsOriginal() {
        #expect(placeholders.resolve("clipboard:-1") == nil)
        #expect(placeholders.resolve("clipboard:x") == nil)
        #expect(placeholders.resolve("clipboard:") == nil)
        #expect(placeholders.resolve("clipboards") == nil)
    }

    @Test func modifiersApplyInOrder() {
        #expect(placeholders.resolve("clipboard:1.uppercase") == "PREVIOUS")
        #expect(placeholders.resolve("clipboard.trim.reverse") == "tnerruC")
        #expect(placeholders.resolve("clipboard:2.reverse.capitals") == "Redlo")
        // 모르는 변환자는 이름의 일부 → 클립보드 자리 표시자가 아니다
        #expect(placeholders.resolve("clipboard.shout") == nil)
    }
}

@Suite("AlfredPlaceholders: date and time")
struct AlfredPlaceholdersDateTests {
    @Test func defaultStyleIsMedium() {
        let placeholders = Fixture.placeholders()
        #expect(placeholders.resolve("date") == Fixture.styled(date: .medium, time: .none))
        #expect(placeholders.resolve("time") == Fixture.styled(date: .none, time: .medium))
        #expect(placeholders.resolve("datetime") == Fixture.styled(date: .medium, time: .medium))
        #expect(placeholders.resolve("date") == "Nov 15, 2026")
    }

    @Test func namedStyles() {
        let placeholders = Fixture.placeholders(locale: Fixture.korean)
        #expect(placeholders.resolve("date:short") == Fixture.styled(date: .short, time: .none, locale: Fixture.korean))
        #expect(placeholders.resolve("time:full") == Fixture.styled(date: .none, time: .full, locale: Fixture.korean))
        #expect(placeholders.resolve("datetime:long") == Fixture.styled(date: .long, time: .long, locale: Fixture.korean))
        #expect(placeholders.resolve("date:long") == "2026년 11월 15일")
        #expect(placeholders.resolve("date:full") == "2026년 11월 15일 일요일")
        #expect(placeholders.resolve("DATE:medium") == Fixture.styled(date: .medium, time: .none, locale: Fixture.korean))
    }

    @Test func unicodePatterns() {
        let posix = Fixture.placeholders()
        #expect(posix.resolve("date:yyyy-MM-dd") == "2026-11-15")
        #expect(posix.resolve("time:HH:mm") == "09:30")
        #expect(posix.resolve("date:EEEE") == "Sunday")
        #expect(posix.resolve("date:MMMM yyyy") == "November 2026")
        #expect(Fixture.placeholders(locale: Fixture.korean).resolve("date:EEEE") == "일요일")
        #expect(Fixture.placeholders(locale: Fixture.korean).resolve("date:yyyy.MM.dd (E)") == "2026.11.15 (일)")
    }

    @Test func arithmetic() {
        let placeholders = Fixture.placeholders()
        #expect(placeholders.resolve("date +1D:yyyy-MM-dd") == "2026-11-16")
        #expect(placeholders.resolve("time -3h -20m:HH:mm") == "06:10")
        #expect(placeholders.resolve("time -10m -30s:HH:mm:ss") == "09:20:15")
        #expect(placeholders.resolve("datetime -2Y +2M:yyyy-MM-dd HH:mm") == "2025-01-15 09:30")
        #expect(placeholders.resolve("datetime -1Y:yy") == "25")
        #expect(placeholders.resolve("date +1M:MMMM") == "December")
        #expect(placeholders.resolve("datetime +15h:yyyy-MM-dd HH") == "2026-11-16 00")
        // 날짜 계산 + 이름 있는 스타일
        let tomorrow = Fixture.now.addingTimeInterval(86_400)
        #expect(placeholders.resolve("date +1D") == Fixture.styled(tomorrow, date: .medium, time: .none))
        #expect(placeholders.resolve("date +1D:long") == Fixture.styled(tomorrow, date: .long, time: .none))
    }

    @Test func monthIsUppercaseMinuteIsLowercase() {
        let placeholders = Fixture.placeholders()
        #expect(placeholders.resolve("datetime +1M:yyyy-MM-dd HH:mm") == "2026-12-15 09:30")
        #expect(placeholders.resolve("datetime +1m:yyyy-MM-dd HH:mm") == "2026-11-15 09:31")
        // 일·년·시·초는 대소문자 둘 다 [가정]
        #expect(placeholders.resolve("date -7d:yyyy-MM-dd") == "2026-11-08")
        #expect(placeholders.resolve("date +1y:yyyy") == "2027")
        #expect(placeholders.resolve("time +1H:HH") == "10")
        #expect(placeholders.resolve("time +15S:ss") == "00")
    }

    @Test func monthEndIsClamped() {
        var components = DateComponents()
        (components.year, components.month, components.day, components.hour) = (2026, 1, 31, 12)
        components.timeZone = Fixture.seoul
        var context = Fixture.placeholders().context
        context.now = Calendar(identifier: .gregorian).date(from: components)!
        #expect(AlfredPlaceholders(context: context).resolve("date +1M:yyyy-MM-dd") == "2026-02-28")
    }

    @Test func isoVariantsArePOSIX() {
        let korean = Fixture.placeholders(locale: Fixture.korean)
        #expect(korean.resolve("isodatetime") == "2026-11-15T09:30:45+09:00")
        #expect(korean.resolve("isodate") == "2026-11-15")
        #expect(korean.resolve("isotime") == "09:30:45")
        #expect(korean.resolve("isodate:EEEE") == "Sunday")
        #expect(korean.resolve("isodate:E, dd MMM yyyy HH:mm:ss Z") == "Sun, 15 Nov 2026 09:30:45 +0900")
        #expect(korean.resolve("isodate -7d:dd/MM/yy") == "08/11/26")
        #expect(korean.resolve("isodate:medium") == "Nov 15, 2026")
        #expect(Fixture.placeholders(timeZone: Fixture.utc).resolve("isodatetime") == "2026-11-15T00:30:45Z")
    }

    @Test func malformedDatePlaceholdersKeepOriginal() {
        let placeholders = Fixture.placeholders()
        for name in ["date:", "date +1x", "date 1D", "date +D", "date +-1D", "date +1.5D", "date +1D +", "dates", "date+1D", "datetime -1M:"] {
            #expect(placeholders.resolve(name) == nil, "\(name)")
        }
    }
}

@Suite("AlfredPlaceholders: random, cursor, snippet, const")
struct AlfredPlaceholdersMiscTests {
    @Test func randomUUID() {
        let placeholders = Fixture.placeholders()
        #expect(placeholders.resolve("random:UUID") == "12345678-9ABC-DEF0-1234-56789ABCDEF0")
        #expect(placeholders.resolve("random:uuid") == "12345678-9ABC-DEF0-1234-56789ABCDEF0")
    }

    @Test func randomRangePassesBoundsToGenerator() {
        var ranges: [ClosedRange<Int>] = []
        let placeholders = Fixture.placeholders(randomInt: { ranges.append($0); return $0.upperBound })
        #expect(placeholders.resolve("random:1..5") == "5")
        #expect(placeholders.resolve("random:-2..2") == "2")
        #expect(placeholders.resolve("random:..5") == "5")
        #expect(placeholders.resolve("random:3..") == String(Int.max))
        #expect(placeholders.resolve("random:7..7") == "7")
        #expect(ranges == [1...5, -2...2, Int.min...5, 3...Int.max, 7...7])
    }

    @Test func invertedRangeKeepsOriginal() {
        #expect(Fixture.placeholders().resolve("random:5..1") == nil)
    }

    @Test func randomWordFromList() {
        let first = Fixture.placeholders(randomInt: { $0.lowerBound })
        let last = Fixture.placeholders(randomInt: { $0.upperBound })
        #expect(first.resolve("random:cheese,apple,biscuits") == "cheese")
        #expect(last.resolve("random:cheese,apple,biscuits") == "biscuits")
        #expect(last.resolve("random: 사과 , 배 ,, ") == "배")
        #expect(first.resolve("random:only") == "only")
    }

    @Test func randomWithoutChoicesKeepsOriginal() {
        let placeholders = Fixture.placeholders()
        #expect(placeholders.resolve("random") == nil)
        #expect(placeholders.resolve("random:") == nil)
        #expect(placeholders.resolve("random:, ,") == nil)
    }

    @Test func cursorMarkerAndOffset() {
        let placeholders = Fixture.placeholders(marksCursor: true)
        #expect(AlfredPlaceholders.cursorMarker.unicodeScalars.map(\.value) == [0xFDD0])
        #expect(placeholders.resolve("cursor") == AlfredPlaceholders.cursorMarker)
        let expanded = placeholders.expand("Hello {cursor}world")
        #expect(expanded == AlfredExpandedText(text: "Hello world", cursorOffset: 6))
        #expect(expanded.charactersAfterCursor == 5)
        // 한글·이모지는 자소 묶음 하나가 한 글자
        let korean = placeholders.expand("안녕 {cursor}세상👍🏽")
        #expect(korean.text == "안녕 세상👍🏽")
        #expect(korean.cursorOffset == 3)
        #expect(korean.charactersAfterCursor == 3)
    }

    @Test func onlyFirstCursorCountsAndAllMarkersAreRemoved() {
        let expanded = Fixture.placeholders(marksCursor: true).expand("a{cursor}b{cursor}c")
        #expect(expanded == AlfredExpandedText(text: "abc", cursorOffset: 1))
    }

    @Test func cursorIsRemovedWhenNotMarked() {
        let placeholders = Fixture.placeholders(marksCursor: false)
        #expect(placeholders.resolve("cursor") == "")
        #expect(placeholders.expand("a{cursor}b") == AlfredExpandedText(text: "ab", cursorOffset: nil))
        #expect(placeholders.expand("plain").charactersAfterCursor == nil)
        #expect(placeholders.resolve("cursor:1") == nil)
    }

    @Test func snippetByResolvedKeywordIsNotRecursive() {
        let placeholders = Fixture.placeholders(snippets: ["!sig": "Regards {snippet:!other} {date}", "!other": "X"])
        #expect(placeholders.resolve("snippet:!sig") == "Regards {snippet:!other} {date}")
        // 넣은 본문은 다시 훑지 않는다
        #expect(placeholders.expand("--\n{snippet:!sig}").text == "--\nRegards {snippet:!other} {date}")
        #expect(placeholders.resolve("snippet:!missing") == nil)
        #expect(placeholders.resolve("snippet:") == nil)
        #expect(placeholders.resolve("snippet") == nil)
    }

    @Test func constants() {
        let placeholders = Fixture.placeholders(constants: ["alfred_workflow_bundleid": "com.example.wf", "custom": "c"])
        #expect(placeholders.resolve("const:alfred_workflow_bundleid") == "com.example.wf")
        #expect(placeholders.resolve("const:custom") == "c")
        // 없는 alfred_* 는 빈 문자열, 그 밖은 원문 유지 [가정]
        #expect(placeholders.resolve("const:alfred_debug") == "")
        #expect(placeholders.resolve("const:unknown") == nil)
        #expect(placeholders.resolve("const:") == nil)
    }

    @Test func unknownNamesKeepOriginal() {
        let placeholders = Fixture.placeholders()
        for name in ["foo", "", "print $1", "query", "var:x", "random uuid", ".uppercase"] {
            #expect(placeholders.resolve(name) == nil, "\(name)")
        }
    }
}

@Suite("AlfredPlaceholders: with AlfredTemplate")
struct AlfredPlaceholdersTemplateTests {
    @Test func dynamicHookWorksInsideSubstitute() {
        let placeholders = Fixture.placeholders(clipboard: ["CLIP"])
        let result = AlfredTemplate.substitute(
            "{query} {clipboard} {date:yyyy} {unknown} ${HOME} awk '{print $1}' {var:v}",
            query: "Q", variables: ["v": "V"], dynamic: placeholders.resolve
        )
        #expect(result == "Q CLIP 2026 {unknown} ${HOME} awk '{print $1}' V")
    }

    @Test func expandIsDeterministic() {
        let placeholders = Fixture.placeholders(clipboard: ["c"], marksCursor: true)
        let template = "{isodatetime} {random:1..9} {random:UUID} {clipboard} {cursor}"
        #expect(placeholders.expand(template) == placeholders.expand(template))
        #expect(placeholders.expand(template).text == "2026-11-15T09:30:45+09:00 1 12345678-9ABC-DEF0-1234-56789ABCDEF0 c ")
    }

    @Test func queryAndVariableModifiers() {
        let variables = ["result": "Mixed Case", "file.name": "dotted"]
        #expect(AlfredTemplate.substitute("{query.lowercase}", query: "ÀBC Déf") == "àbc déf")
        #expect(AlfredTemplate.substitute("{var:result.uppercase}", query: "", variables: variables) == "MIXED CASE")
        #expect(AlfredTemplate.substitute("{query.trim.reverse}", query: "  가나다  ") == "다나가")
        #expect(AlfredTemplate.substitute("{query.stripdiacritics.uppercase}", query: "crème") == "CREME")
        // 모르는 접미사면 변수 이름의 일부
        #expect(AlfredTemplate.substitute("{var:file.name}", query: "", variables: variables) == "dotted")
        #expect(AlfredTemplate.substitute("{query.shout}", query: "Q") == "{query.shout}")
    }

    @Test func modifierRunsBeforeTransform() {
        let result = AlfredTemplate.substitute(
            "{query.uppercase}|{var:a.trim}", query: "a b", variables: ["a": " x y "],
            queryTransform: { AlfredURLEncoding.encode($0) }, variableTransform: { "<\($0)>" }
        )
        #expect(result == "A%20B|<x y>")
    }

    @Test func helpersSeeModifiers() {
        #expect(AlfredTemplate.usesQuery("echo {query.lowercase}"))
        #expect(AlfredTemplate.usesQuery("echo {query}"))
        #expect(!AlfredTemplate.usesQuery("echo {query.nope} {queryx}"))
        #expect(!AlfredTemplate.usesQuery("echo {query"))
        #expect(AlfredTemplate.referencedVariables(in: "{var:result.uppercase} {var:result} {var:file.name}") == ["result", "file.name"])
    }
}

@Suite("AlfredTextModifier")
struct AlfredTextModifierTests {
    @Test func namesIncludingAlias() {
        #expect(AlfredTextModifier(name: "capitals") == .capitals)
        #expect(AlfredTextModifier(name: "capitalcase") == .capitals)
        #expect(AlfredTextModifier(name: "stripnonalphanumeric") == .stripNonAlphanumeric)
        #expect(AlfredTextModifier(name: "Uppercase") == nil)
        #expect(AlfredTextModifier(name: "") == nil)
    }

    @Test func split() {
        #expect(AlfredTextModifier.split("clipboard:3.trim.reverse") == ("clipboard:3", [.trim, .reverse]))
        #expect(AlfredTextModifier.split("var:file.name") == ("var:file.name", []))
        #expect(AlfredTextModifier.split("var:file.name.lowercase") == ("var:file.name", [.lowercase]))
        #expect(AlfredTextModifier.split("query") == ("query", []))
        #expect(AlfredTextModifier.split("query.") == ("query.", []))
    }

    @Test func caseTransforms() {
        #expect(AlfredTextModifier.uppercase.apply(to: "abc 가") == "ABC 가")
        #expect(AlfredTextModifier.lowercase.apply(to: "ABC Ü") == "abc ü")
        #expect(AlfredTextModifier.capitals.apply(to: "hello wORLD 한글") == "Hello World 한글")
    }

    @Test func trimAndReverse() {
        #expect(AlfredTextModifier.trim.apply(to: " \n\t text \n") == "text")
        #expect(AlfredTextModifier.reverse.apply(to: "가나👍🏽é") == "é👍🏽나가")
    }

    @Test func stripDiacriticsKeepsHangulComposed() {
        #expect(AlfredTextModifier.stripDiacritics.apply(to: "Crème brûlée") == "Creme brulee")
        let korean = AlfredTextModifier.stripDiacritics.apply(to: "한글 café")
        #expect(korean == "한글 cafe")
        #expect(Array(korean.unicodeScalars) == Array("한글 cafe".unicodeScalars))
    }

    @Test func stripNonAlphanumeric() {
        #expect(AlfredTextModifier.stripNonAlphanumeric.apply(to: "Hello, World! 👋 123 한글_ok") == "HelloWorld123한글ok")
    }

    @Test func orderMatters() {
        #expect(AlfredTextModifier.apply([.trim, .reverse], to: " ab") == "ba")
        #expect(AlfredTextModifier.apply([.reverse, .capitals], to: "ab") == "Ba")
        #expect(AlfredTextModifier.apply([], to: "same") == "same")
    }
}
