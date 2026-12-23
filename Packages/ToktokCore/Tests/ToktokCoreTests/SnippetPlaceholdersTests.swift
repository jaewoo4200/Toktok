import Foundation
import Synchronization
import Testing
@testable import ToktokCore

@Suite("SnippetPlaceholders")
struct SnippetPlaceholdersTests {
    private static let seoul = TimeZone(identifier: "Asia/Seoul")!
    private static let newYork = TimeZone(identifier: "America/New_York")!
    private static let utc = TimeZone(identifier: "UTC")!
    private static let korean = Locale(identifier: "ko_KR")
    private static let fixedUUID = UUID(uuidString: "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")!
    /// 2026-11-14 15:30:45 KST (토요일)
    private static let now = moment(2026, 11, 14, 15, 30, 45)

    // MARK: - 도우미

    private static func moment(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0, in timeZone: TimeZone = seoul
    ) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    private static func context(
        date: Date = now,
        timeZone: TimeZone = seoul,
        clipboard history: [String] = ["지금 클립", "이전 클립", "그 전 클립"],
        snippets: [String: String] = [:],
        randomIndex: @escaping @Sendable (Int) -> Int = { _ in 0 }
    ) -> SnippetPlaceholderContext {
        SnippetPlaceholderContext(
            date: date,
            timeZone: timeZone,
            locale: korean,
            clipboard: { index in history.indices.contains(index) ? history[index] : nil },
            snippet: { keyword in snippets[keyword.lowercased()] },
            randomIndex: randomIndex,
            uuid: { fixedUUID }
        )
    }

    private func expand(_ template: String, _ context: SnippetPlaceholderContext = Self.context()) -> String {
        SnippetPlaceholders.expand(template, context: context).text
    }

    /// 기대값: 구현과 같은 설정(ko_KR, 그레고리력, 서울)의 DateFormatter
    private static func styled(_ date: Date, date dateStyle: DateFormatter.Style, time timeStyle: DateFormatter.Style) -> String {
        let formatter = DateFormatter()
        formatter.locale = korean
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoul
        formatter.calendar = calendar
        formatter.timeZone = seoul
        formatter.dateStyle = dateStyle
        formatter.timeStyle = timeStyle
        return formatter.string(from: date)
    }

    private static func formatterStyle(_ name: String) -> DateFormatter.Style {
        switch name {
        case "short": .short
        case "medium": .medium
        case "long": .long
        default: .full
        }
    }

    /// 계약대로 원문에 replacements 를 앞에서부터 적용
    private static func apply(_ replacements: [SnippetPlaceholderReplacement], to template: String) -> String {
        var text = ""
        var index = template.startIndex
        for replacement in replacements {
            text += template[index..<replacement.range.lowerBound]
            text += replacement.replacement
            index = replacement.range.upperBound
        }
        return text + template[index...]
    }

    // MARK: - 날짜·시각

    @Test func defaultsKeepToktokFormats() {
        #expect(expand("{date}") == "2026-11-14")
        #expect(expand("{time}") == "15:30")
        #expect(expand("{datetime}") == "2026-11-14 15:30")
        #expect(expand("작성 {date} {time}") == "작성 2026-11-14 15:30")
    }

    @Test func unicodePatternsUseContextLocale() {
        #expect(expand("{date:yyyy.MM.dd (E)}") == "2026.11.14 (토)")
        #expect(expand("{time:HH:mm:ss}") == "15:30:45")
        #expect(expand("{datetime:a h시 m분}") == "오후 3시 30분")
    }

    @Test(arguments: ["short", "medium", "long", "full"])
    func namedStylesMatchDateFormatter(name: String) {
        let style = Self.formatterStyle(name)
        #expect(expand("{date:\(name)}") == Self.styled(Self.now, date: style, time: .none))
        #expect(expand("{time:\(name)}") == Self.styled(Self.now, date: .none, time: style))
        #expect(expand("{datetime:\(name)}") == Self.styled(Self.now, date: style, time: style))
        #expect(expand("{date:\(name.uppercased())}") == Self.styled(Self.now, date: style, time: .none))
    }

    @Test func koreanLongAndFullDates() {
        #expect(expand("{date:long}") == "2026년 11월 14일")
        #expect(expand("{date:full}") == "2026년 11월 14일 토요일")
    }

    @Test func dateArithmetic() {
        #expect(expand("{date +1D}") == "2026-11-15")
        #expect(expand("{date +7d}") == "2026-11-21")
        #expect(expand("{date -1Y}") == "2025-11-14")
        #expect(expand("{date +2M}") == "2027-01-14")
        #expect(expand("{time -3h}") == "12:30")
        #expect(expand("{time +2m}") == "15:32")
        #expect(expand("{time -10m -30s:HH:mm:ss}") == "15:20:15")
        #expect(expand("{time -10m -30s:long}") == Self.styled(Self.now.addingTimeInterval(-630), date: .none, time: .long))
        #expect(expand("{datetime +1D -3h}") == "2026-11-15 12:30")
        #expect(expand("{date+1D}") == "2026-11-15")
    }

    @Test func monthArithmeticClampsAndRunsInWrittenOrder() {
        #expect(expand("{date +1M}", Self.context(date: Self.moment(2026, 1, 31, 12, 0))) == "2026-02-28")
        let january30 = Self.context(date: Self.moment(2026, 1, 30, 12, 0))
        #expect(expand("{date +1M +1D}", january30) == "2026-03-01")
        #expect(expand("{date +1D +1M}", january30) == "2026-02-28")
        #expect(expand("{date +1Y}", Self.context(date: Self.moment(2028, 2, 29, 9, 0))) == "2029-02-28")
    }

    @Test func arithmeticFollowsTimeZoneAcrossDST() {
        let beforeJump = Self.context(date: Self.moment(2026, 3, 8, 1, 30, in: Self.newYork), timeZone: Self.newYork)
        #expect(expand("{time:HH:mm xxx}", beforeJump) == "01:30 -05:00")
        #expect(expand("{time +1h:HH:mm xxx}", beforeJump) == "03:30 -04:00")
        let dayBefore = Self.context(date: Self.moment(2026, 3, 7, 12, 0, in: Self.newYork), timeZone: Self.newYork)
        #expect(expand("{datetime +1D:yyyy-MM-dd HH:mm xxx}", dayBefore) == "2026-03-08 12:00 -04:00")
    }

    @Test func isoPlaceholders() {
        #expect(expand("{isodate}") == "2026-11-14")
        #expect(expand("{isotime}") == "15:30:45")
        #expect(expand("{isodatetime}") == "2026-11-14T15:30:45+09:00")
        #expect(expand("{isodatetime}", Self.context(timeZone: Self.utc)) == "2026-11-14T06:30:45Z")
        #expect(expand("{isodatetime +1D}") == "2026-11-15T15:30:45+09:00")
        #expect(expand("{isodate -7d:dd/MM/yy}") == "07/11/26")
        #expect(expand("{isodate:EEEE}") == "Saturday")
    }

    // MARK: - 클립보드

    @Test func clipboardHistory() {
        #expect(expand("{clipboard}") == "지금 클립")
        #expect(expand("{clipboard:0}") == "지금 클립")
        #expect(expand("{clipboard:2}") == "그 전 클립")
        #expect(expand("[{clipboard:9}]") == "[]")
        #expect(expand("[{clipboard}]", Self.context(clipboard: [])) == "[]")
    }

    // MARK: - 커서

    @Test func cursorOffsetCountsCharactersFromEnd() {
        let result = SnippetPlaceholders.expand("안녕 {cursor}하세요 👋🏽", context: Self.context())
        #expect(result.text == "안녕 하세요 👋🏽")
        #expect(result.cursorOffsetFromEnd == 5)
        #expect(SnippetPlaceholders.expand("끝{cursor}", context: Self.context()).cursorOffsetFromEnd == 0)
        #expect(SnippetPlaceholders.expand("{cursor}🇰🇷", context: Self.context()).cursorOffsetFromEnd == 1)
        #expect(SnippetPlaceholders.expand("커서 없음", context: Self.context()).cursorOffsetFromEnd == nil)
    }

    @Test func cursorCountsExpandedTextAfterIt() {
        let result = SnippetPlaceholders.expand("{date} {cursor}{clipboard}", context: Self.context())
        #expect(result.text == "2026-11-14 지금 클립")
        #expect(result.cursorOffsetFromEnd == 5)
    }

    @Test func onlyFirstCursorCounts() {
        let template = "a{cursor}b{CURSOR}c"
        let result = SnippetPlaceholders.expand(template, context: Self.context())
        #expect(result.text == "abc")
        #expect(result.cursorOffsetFromEnd == 2)
        let replacements = SnippetPlaceholders.replacements(in: template, context: Self.context())
        #expect(replacements.map(\.isCursor) == [true, false])
        #expect(replacements.allSatisfy { $0.replacement.isEmpty })
    }

    // MARK: - 난수

    @Test func randomUUIDUsesInjectedValue() {
        #expect(expand("{random:UUID}") == "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")
        #expect(expand("{random:uuid.lowercase}") == "e621e1f8-c36c-495a-93fc-0c247a3e6e5f")
    }

    @Test func randomIntegerRangeIsInclusive() {
        #expect(expand("{random:1..5}", Self.context(randomIndex: { _ in 0 })) == "1")
        #expect(expand("{random:1..5}", Self.context(randomIndex: { $0 - 1 })) == "5")
        #expect(expand("{random:-2..2}", Self.context(randomIndex: { _ in 1 })) == "-1")
        #expect(expand("{random:7..7}", Self.context(randomIndex: { $0 - 1 })) == "7")
        #expect(expand("{random:1..5}", Self.context(randomIndex: { _ in 99 })) == "5", "범위 밖 난수는 끝값으로 자른다")
    }

    @Test func randomListPicksTrimmedItem() {
        #expect(expand("{random:a, b, c}", Self.context(randomIndex: { _ in 1 })) == "b")
        #expect(expand("{random:예,아니오}", Self.context(randomIndex: { $0 - 1 })) == "아니오")
        #expect(expand("{random:1.5,2.5}", Self.context(randomIndex: { _ in 0 })) == "1.5")
    }

    // MARK: - 다른 스니펫

    @Test func snippetIncludesAnotherSnippetAndExpandsIt() {
        let context = Self.context(snippets: ["sig": "— {snippet:name} ({date})", "name": "홍길동"])
        #expect(expand("감사합니다\n{snippet:sig}", context) == "감사합니다\n— 홍길동 (2026-11-14)")
        #expect(expand("{Snippet:SIG}", context) == "— 홍길동 (2026-11-14)")
        #expect(expand("{snippet:name.uppercase}", Self.context(snippets: ["name": "kim"])) == "KIM")
        #expect(expand("{snippet:없음}", context) == "{snippet:없음}", "없는 키워드는 그대로 둔다")
    }

    @Test func snippetDepthIsLimited() {
        let chain = Dictionary(uniqueKeysWithValues: (1...6).map { ("s\($0)", "\($0){snippet:s\($0 + 1)}") })
        #expect(SnippetPlaceholders.maxSnippetDepth == 4)
        #expect(expand("{snippet:s1}", Self.context(snippets: chain)) == "1234{snippet:s5}")
    }

    @Test func snippetCycleStopsAtRepeatedKeyword() {
        let context = Self.context(snippets: ["a": "A{snippet:b}", "b": "B{snippet:A}", "self": "S{snippet:self}"])
        #expect(expand("{snippet:a}", context) == "AB{snippet:A}")
        #expect(expand("{snippet:self}", context) == "S{snippet:self}")
    }

    /// a 가 b 를 K번, b 가 c 를 K번 … 부르는 모음: 깊이 제한(4) 안이라도 펼침은 평가 하나에 64번까지만
    @Test func branchingSnippetsStopAfterTheExpansionLimit() {
        let branches = 30
        let names = ["a", "b", "c", "d", "e"]
        var snippets: [String: String] = [:]
        for (level, name) in names.enumerated() {
            // 대문자 표식은 펼친 스니펫마다 한 글자씩 결과에 남는다 (남은 `{snippet:…}` 원문은 소문자뿐)
            let marker = name.uppercased()
            let child = level + 1 < names.count ? String(repeating: "{snippet:\(names[level + 1])}", count: branches) : ""
            snippets[name] = marker + child
        }
        let table = snippets
        let lookups = CallCounter()
        let context = SnippetPlaceholderContext(
            date: Self.now,
            timeZone: Self.seoul,
            snippet: { keyword in
                lookups.increment()
                return table[keyword.lowercased()]
            }
        )

        let text = SnippetPlaceholders.expand("{snippet:a}", context: context).text
        #expect(SnippetPlaceholders.maxSnippetExpansions == 64)
        #expect(text.filter { "ABCDE".contains($0) }.count == SnippetPlaceholders.maxSnippetExpansions,
                "제한이 없으면 30+900+27000+810000 번 펼친다")
        #expect(text.contains("{snippet:"), "넘은 자리는 원문 그대로")
        #expect(lookups.count <= (SnippetPlaceholders.maxSnippetExpansions + 1) * branches,
                "바닥난 뒤에는 남은 자리를 한 번씩 보기만 한다")
    }

    @Test func expansionLimitIsCountedPerEvaluation() {
        let context = Self.context(snippets: ["x": "X"])
        let template = String(repeating: "{snippet:x}", count: 70)
        let expected = String(repeating: "X", count: 64) + String(repeating: "{snippet:x}", count: 6)
        #expect(expand(template, context) == expected, "앞에서부터 64번 펼친다")
        #expect(expand(template, context) == expected, "다음 평가는 새 횟수로 시작한다")
        let replaced = SnippetPlaceholders.replacements(in: template, context: context)
        #expect(replaced.count == 64)
        #expect(Self.apply(replaced, to: template) == expected, "replacements 도 같은 상한")
    }

    @Test func highestClipboardIndexReadsSyntaxOfNestedSnippetsOnce() {
        let lookups = CallCounter()
        let snippets = ["a": "{clipboard:1}{snippet:b}{snippet:B}{date}", "b": "{clipboard:3.trim}{snippet:a}", "c": "{random:1..5}"]
        let lookup: (String) -> String? = { keyword in
            lookups.increment()
            return snippets[keyword.lowercased()]
        }
        #expect(SnippetPlaceholders.highestClipboardIndex(in: "{clipboard}{snippet:a}", snippet: lookup) == 3, "끼워 넣은 스니펫의 번호까지")
        #expect(lookups.count == 2, "같은 키워드(대소문자 무시)는 한 번만 찾는다")
        #expect(SnippetPlaceholders.highestClipboardIndex(in: "{clipboard} {date}", snippet: lookup) == 0)
        #expect(SnippetPlaceholders.highestClipboardIndex(in: "{snippet:c} {snippet:없음} {clipboard", snippet: lookup) == nil)
        #expect(SnippetPlaceholders.highestClipboardIndex(in: "평문", snippet: lookup) == nil)
    }

    @Test func highestClipboardIndexStopsAtTheSnippetDepth() {
        // s1 → s2 → … 사슬: 실제 치환은 s4 까지 펼치고 s4 안의 {snippet:s5} 는 그대로 둔다
        let chain = Dictionary(uniqueKeysWithValues: (1...6).map { ("s\($0)", "{clipboard:\($0)}{snippet:s\($0 + 1)}") })
        let history = (0...9).map { "c\($0)" }
        #expect(expand("{snippet:s1}", Self.context(clipboard: history, snippets: chain)) == "c1c2c3c4{snippet:s5}")
        #expect(SnippetPlaceholders.highestClipboardIndex(in: "{snippet:s1}", snippet: { chain[$0.lowercased()] }) == 4)
    }

    @Test func cursorInsideIncludedSnippetIsDropped() {
        let context = Self.context(snippets: ["inner": "안{cursor}쪽"])
        let withOuter = SnippetPlaceholders.expand("[{snippet:inner}]{cursor}!", context: context)
        #expect(withOuter.text == "[안쪽]!")
        #expect(withOuter.cursorOffsetFromEnd == 1)
        let withoutOuter = SnippetPlaceholders.expand("[{snippet:inner}]", context: context)
        #expect(withoutOuter.text == "[안쪽]")
        #expect(withoutOuter.cursorOffsetFromEnd == nil)
    }

    // MARK: - 변환 수식어

    @Test func modifiersApplyInOrder() {
        let context = Self.context(clipboard: ["  Hello wORLD  ", "Ab"])
        #expect(expand("{clipboard.trim}", context) == "Hello wORLD")
        #expect(expand("{clipboard.trim.uppercase}", context) == "HELLO WORLD")
        #expect(expand("{clipboard.trim.lowercase}", context) == "hello world")
        #expect(expand("{clipboard.trim.capitals}", context) == "Hello World")
        #expect(expand("{clipboard.trim.capitalcase}", context) == "Hello World")
        #expect(expand("{clipboard:1.uppercase.lowercase}", context) == "ab")
        #expect(expand("{clipboard:1.lowercase.uppercase}", context) == "AB")
        #expect(expand("{clipboard:1.reverse}", context) == "bA")
    }

    @Test func modifiersKeepHangulAndEmojiIntact() {
        let context = Self.context(clipboard: ["가나다👋🏽🇰🇷", "Crème brûlée, 한글 café", "안녕, World! 123 🎉"])
        #expect(expand("{clipboard.reverse}", context) == "🇰🇷👋🏽다나가")
        let stripped = expand("{clipboard:1.stripdiacritics}", context)
        #expect(stripped == "Creme brulee, 한글 cafe")
        #expect(Array(stripped.unicodeScalars) == Array("Creme brulee, 한글 cafe".precomposedStringWithCanonicalMapping.unicodeScalars))
        #expect(expand("{clipboard:2.stripnonalphanumeric}", context) == "안녕World123", "한글은 글자로 남는다")
    }

    @Test func stripDiacriticsKeepsHangulSyllablesAndEmojiPresentation() {
        let context = Self.context(clipboard: ["한글".decomposedStringWithCanonicalMapping, "❤️ 1️⃣"])
        #expect(expand("{clipboard.stripdiacritics}", context).unicodeScalars.map(\.value) == [0xD55C, 0xAE00])
        #expect(expand("{clipboard:1.stripdiacritics}", context).unicodeScalars.map(\.value) == "❤️ 1️⃣".unicodeScalars.map(\.value))
    }

    @Test func modifiersWorkOnEveryValuePlaceholder() {
        #expect(expand("{isodate:EEEE.uppercase}") == "SATURDAY")
        #expect(expand("{isodate:MMMM.lowercase}") == "november")
        #expect(expand("{random:a,b,c.uppercase}", Self.context(randomIndex: { $0 - 1 })) == "C")
        #expect(expand("{date:yyyy.MM.dd}") == "2026.11.14", "형식 안의 점은 수식어가 아니다")
    }

    // MARK: - 이름·문법

    @Test func namesAreCaseInsensitive() {
        #expect(expand("{DATE}") == "2026-11-14")
        #expect(expand("{Time}") == "15:30")
        #expect(expand("{IsoDate}") == "2026-11-14")
        #expect(expand("{CLIPBOARD:1}") == "이전 클립")
        #expect(expand("{Random:Uuid}") == "E621E1F8-C36C-495A-93FC-0C247A3E6E5F")
        #expect(expand("{clipboard.UpperCase}", Self.context(clipboard: ["abc"])) == "ABC")
        #expect(expand("a{Cursor}b") == "ab")
    }

    @Test(arguments: [
        "{name} 님", "{date", "{date:}", "{date: }", "{date x}", "{date +1}", "{date +D}", "{date +1X}", "{date 1D}",
        "{dates}", "{cursor:1}", "{cursor.trim}", "{random}", "{random:}", "{random:abc}", "{random:5..1}",
        "{snippet:}", "{clipboard:-1}", "{clipboard:x}", "{clipboard:}", "{clipboard.}", "{clipboard.shout}",
        "{clipboard:99999999999999999999}", "{}", "{ }", "{date +9999999Y}",
        "{random:-9223372036854775808..9223372036854775807}", "{date\n}", "{\"key\": 1}", "{color: red}",
    ])
    func unknownOrMalformedPlaceholdersStay(template: String) {
        #expect(expand(template) == template)
        #expect(SnippetPlaceholders.replacements(in: template, context: Self.context()).isEmpty)
    }

    @Test func surroundingBracesAreKept() {
        #expect(expand("func f() { return {date} }") == "func f() { return 2026-11-14 }")
        #expect(expand("{{date}}") == "{2026-11-14}")
        #expect(expand("{ {date}") == "{ 2026-11-14")
        #expect(expand("{date}/{date}") == "2026-11-14/2026-11-14")
    }

    @Test(arguments: [
        "{date}", "{time}", "{datetime}", "인용: {clipboard}", "{date:yyyy.MM.dd (E)}", "{time:HH시 mm분}", "{Date}",
        "{CLIPBOARD}", "{name} 님", "{date", "func f() { return {date} }", "{date:}", "{{date}}", "{date}/{date}", "안녕하세요", "",
    ])
    func matchesLegacyExpanderOnItsGrammar(template: String) {
        let legacy = SnippetExpander.expand(template, date: Self.now, clipboard: "지금 클립", timeZone: Self.seoul)
        #expect(expand(template) == legacy)
    }

    // MARK: - replacements 계약

    @Test func replacementsRebuildExpandedText() {
        let template = "안녕 {DATE +1D:long} {clipboard:1.uppercase} {{random:1..3}} {cursor}끝 {unknown} {snippet:sig} {cursor} {isodatetime}"
        let context = Self.context(snippets: ["sig": "서명{cursor}"], randomIndex: { _ in 2 })
        let replacements = SnippetPlaceholders.replacements(in: template, context: context)

        #expect(replacements.count == 7)
        for (earlier, later) in zip(replacements, replacements.dropFirst()) {
            #expect(earlier.range.upperBound <= later.range.lowerBound)
        }
        for replacement in replacements {
            #expect(template[replacement.range].first == "{")
            #expect(template[replacement.range].last == "}")
        }
        #expect(replacements.filter(\.isCursor).count == 1)
        let expanded = SnippetPlaceholders.expand(template, context: context).text
        #expect(expanded == Self.apply(replacements, to: template))
        #expect(expanded.hasSuffix("2026-11-14T15:30:45+09:00"))
        #expect(expanded.contains("{unknown}"))
    }

    @Test func everyExampleIsRecognized() {
        let context = Self.context(snippets: ["키워드": "내용"])
        for example in SnippetPlaceholders.examples {
            let replacements = SnippetPlaceholders.replacements(in: example, context: context)
            #expect(replacements.count == 1, "\(example)")
            #expect(replacements.first?.range == example.startIndex..<example.endIndex, "\(example)")
        }
    }
}

/// @Sendable 조회 클로저가 몇 번 불렸는지 센다
private final class CallCounter: Sendable {
    private let calls = Mutex(0)

    func increment() {
        calls.withLock { $0 += 1 }
    }

    var count: Int {
        calls.withLock { $0 }
    }
}
