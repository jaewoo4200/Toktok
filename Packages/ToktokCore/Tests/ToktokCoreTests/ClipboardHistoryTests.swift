import Foundation
import Testing
@testable import ToktokCore

private func entry(
    _ id: String,
    kind: ClipboardContentKind = .text,
    text: String = "",
    copiedAt: Date = Date(timeIntervalSince1970: 1_000_000),
    fingerprint: String? = nil,
    source: String? = nil,
    files: [String] = [],
    width: Int = 0,
    height: Int = 0,
    bytes: Int = 0
) -> ClipboardEntry {
    ClipboardEntry(
        id: id,
        kind: kind,
        copiedAt: copiedAt,
        fingerprint: fingerprint ?? ClipboardFingerprint.text(text + id),
        sourceName: source,
        textPreview: text,
        characterCount: text.count,
        imageWidth: width,
        imageHeight: height,
        imageByteCount: bytes,
        filePaths: files
    )
}

@Suite("ClipboardPolicy")
struct ClipboardPolicyTests {
    let options = ClipboardRecordingOptions()

    @Test func recordsPlainText() {
        let decision = ClipboardPolicy.decide(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.TextEdit", options: options)
        #expect(decision == .record(.text))
    }

    @Test(arguments: ClipboardPolicy.concealedTypes.sorted())
    func skipsConcealedMarkers(marker: String) {
        let decision = ClipboardPolicy.decide(types: ["public.utf8-plain-text", marker], sourceBundleID: nil, options: options)
        #expect(decision == .skip(.concealed))
    }

    @Test(arguments: ClipboardPolicy.transientTypes.sorted())
    func transientMarkersAreSkippedEvenWhenConcealedOptionIsOff(marker: String) {
        var off = options
        off.skipsConcealed = false
        for options in [options, off] {
            let decision = ClipboardPolicy.decide(types: ["public.utf8-plain-text", marker], sourceBundleID: "com.apple.TextEdit", options: options)
            #expect(decision == .skip(.transient))
        }
        #expect(ClipboardPolicy.concealedTypes.isDisjoint(with: ClipboardPolicy.transientTypes))
    }

    /// D-snippets-2: 톡톡 자기 쓰기 표식이 있으면 설정(숨김 제외·제외 앱·종류)과 출처에 상관없이 늘 건너뛴다
    @Test func selfWriteMarkerIsAlwaysSkipped() {
        let permissive = ClipboardRecordingOptions(enabledKinds: Set(ClipboardContentKind.allCases), skipsConcealed: false, excludedBundleIDs: [])
        let marker = ClipboardPolicy.selfWriteType
        let boards: [[String]] = [
            ["public.utf8-plain-text", marker],
            [marker, "public.png"],
            ["public.file-url", marker],
            ["public.utf8-plain-text", "org.nspasteboard.ConcealedType", marker],
            ["public.utf8-plain-text", "org.nspasteboard.TransientType", marker],
        ]
        for options in [options, permissive] {
            for types in boards {
                for source in [nil, "com.apple.Safari", "com.bitwarden.desktop"] {
                    #expect(ClipboardPolicy.decide(types: types, sourceBundleID: source, options: options) == .skip(.selfWrite))
                }
            }
        }
        #expect(ClipboardPolicy.decide(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Safari", options: permissive) == .record(.text),
                "표식이 없으면 평소대로 기록한다")
        #expect(!ClipboardPolicy.transientTypes.contains(marker) && !ClipboardPolicy.concealedTypes.contains(marker),
                "다른 클립보드 앱이 아는 임시·숨김 표식과는 따로다")
    }

    @Test func concealedMarkersAreRecordedWhenOptionIsOff() {
        var options = options
        options.skipsConcealed = false
        let decision = ClipboardPolicy.decide(
            types: ["org.nspasteboard.ConcealedType", "public.utf8-plain-text"],
            sourceBundleID: nil,
            options: options
        )
        #expect(decision == .record(.text))
    }

    @Test(arguments: ["com.apple.Passwords", "com.1password.1password", "COM.APPLE.KEYCHAINACCESS"])
    func skipsExcludedApps(bundleID: String) {
        let decision = ClipboardPolicy.decide(types: ["public.utf8-plain-text"], sourceBundleID: bundleID, options: options)
        #expect(decision == .skip(.excludedApp))
    }

    @Test func excludedListIsConfigurable() {
        var options = options
        options.excludedBundleIDs = ["com.example.secret"]
        #expect(ClipboardPolicy.decide(types: ["public.utf8-plain-text"], sourceBundleID: "com.example.secret", options: options) == .skip(.excludedApp))
        #expect(ClipboardPolicy.decide(types: ["public.utf8-plain-text"], sourceBundleID: "com.apple.Passwords", options: options) == .record(.text))
    }

    @Test func disabledKindIsSkippedWithoutFallingBack() {
        var options = options
        options.enabledKinds = [.text]
        // 브라우저의 "이미지 복사": 이미지가 먼저, URL 문자열이 뒤 → 이미지가 꺼져 있으면 텍스트로 대신 기록하지 않는다
        let decision = ClipboardPolicy.decide(types: ["public.tiff", "public.utf8-plain-text"], sourceBundleID: nil, options: options)
        #expect(decision == .skip(.kindDisabled))
    }

    @Test func unknownTypesAreUnsupported() {
        #expect(ClipboardPolicy.decide(types: ["com.example.private"], sourceBundleID: nil, options: options) == .skip(.unsupported))
        #expect(ClipboardPolicy.decide(types: [], sourceBundleID: nil, options: options) == .skip(.unsupported))
    }

    @Test(arguments: [
        // Finder 파일 복사: 파일 URL + 파일 이름 문자열 + 아이콘 TIFF → 파일
        (["public.file-url", "public.utf8-plain-text", "public.tiff"], ClipboardContentKind.files),
        (["NSFilenamesPboardType"], .files),
        // 화면 캡처 → 이미지
        (["public.png", "Apple PNG pasteboard type"], .image),
        // 이미지가 먼저 오면 이미지
        (["public.tiff", "public.url", "public.utf8-plain-text"], .image),
        // 텍스트가 먼저 오면 텍스트 (표 셀 복사처럼 그림 표현이 뒤에 붙는 경우)
        (["public.utf8-plain-text", "public.rtf", "public.tiff"], .text),
        (["public.rtf"], .text),
        (["public.html", "public.utf8-plain-text"], .text),
    ] as [([String], ClipboardContentKind)])
    func primaryKind(types: [String], expected: ClipboardContentKind) {
        #expect(ClipboardPolicy.primaryKind(of: types) == expected)
    }
}

@Suite("ClipboardFingerprint")
struct ClipboardFingerprintTests {
    @Test func sameTextSameFingerprint() {
        #expect(ClipboardFingerprint.text("안녕 hello") == ClipboardFingerprint.text("안녕 hello"))
        #expect(ClipboardFingerprint.text("hello") != ClipboardFingerprint.text("hello "))
        #expect(ClipboardFingerprint.text("") != ClipboardFingerprint.text(" "))
    }

    @Test func kindsDoNotCollide() {
        #expect(ClipboardFingerprint.text("/tmp/a") != ClipboardFingerprint.files(["/tmp/a"]))
        #expect(ClipboardFingerprint.files(["/a", "/b"]) != ClipboardFingerprint.files(["/b", "/a"]))
        #expect(ClipboardFingerprint.image(width: 10, height: 20, digest: "x") != ClipboardFingerprint.image(width: 20, height: 10, digest: "x"))
    }

    @Test func fnvMatchesReferenceVectors() {
        // FNV-1a 64 공개 시험 값
        #expect(ClipboardFingerprint.fnv1a64(Array("".utf8)) == 0xcbf2_9ce4_8422_2325)
        #expect(ClipboardFingerprint.fnv1a64(Array("a".utf8)) == 0xaf63_dc4c_8601_ec8c)
        #expect(ClipboardFingerprint.fnv1a64(Array("foobar".utf8)) == 0x8594_4171_f739_67e8)
    }
}

@Suite("ClipboardRules")
struct ClipboardRulesTests {
    let now = Date(timeIntervalSince1970: 2_000_000)

    @Test func findsDuplicateAnywhereInHistory() {
        let entries = [
            entry("new", fingerprint: "A"),
            entry("mid", fingerprint: "B"),
            entry("old", fingerprint: "C"),
        ]
        #expect(ClipboardRules.duplicate(of: "C", in: entries)?.id == "old")
        #expect(ClipboardRules.duplicate(of: "A", in: entries)?.id == "new")
        #expect(ClipboardRules.duplicate(of: "Z", in: entries) == nil)
    }

    @Test func prunesBeyondMaxCountKeepingNewest() {
        let entries = (0..<5).map { entry("e\($0)", copiedAt: now.addingTimeInterval(-Double($0) * 10)) }
        let expired = ClipboardRules.expiredIDs(in: entries.shuffled(), maxCount: 3, maxAge: 0, now: now)
        #expect(Set(expired) == ["e3", "e4"])
    }

    @Test func prunesOlderThanMaxAge() {
        let day: TimeInterval = 86_400
        let entries = [
            entry("today", copiedAt: now.addingTimeInterval(-3600)),
            entry("edge", copiedAt: now.addingTimeInterval(-30 * day)),
            entry("old", copiedAt: now.addingTimeInterval(-30 * day - 1)),
            entry("ancient", copiedAt: now.addingTimeInterval(-400 * day)),
        ]
        let expired = ClipboardRules.expiredIDs(in: entries, maxCount: 500, maxAge: 30 * day, now: now)
        #expect(Set(expired) == ["old", "ancient"])
    }

    @Test func expiredByAgeDoesNotCountTowardMaxCount() {
        let entries = [
            entry("a", copiedAt: now.addingTimeInterval(-10)),
            entry("stale", copiedAt: now.addingTimeInterval(-1000)),
            entry("b", copiedAt: now.addingTimeInterval(-20)),
        ]
        let expired = ClipboardRules.expiredIDs(in: entries, maxCount: 2, maxAge: 500, now: now)
        #expect(expired == ["stale"])
    }

    @Test func zeroLimitsDisableTheRule() {
        let entries = (0..<3).map { entry("e\($0)", copiedAt: now.addingTimeInterval(-Double($0) * 1_000_000)) }
        #expect(ClipboardRules.expiredIDs(in: entries, maxCount: 0, maxAge: 0, now: now).isEmpty)
    }

    /// 종류별 보관 기간: 이미지만 하루, 텍스트·파일은 30일. 기간이 지난 항목은 개수에 세지 않는다.
    @Test func prunesByKindSpecificAge() {
        let day: TimeInterval = 86_400
        let entries = [
            entry("img-old", kind: .image, copiedAt: now.addingTimeInterval(-2 * day)),
            entry("img-new", kind: .image, copiedAt: now.addingTimeInterval(-3600)),
            entry("text-old", copiedAt: now.addingTimeInterval(-2 * day)),
            entry("file-ancient", kind: .files, copiedAt: now.addingTimeInterval(-31 * day)),
        ]
        let ages: (ClipboardContentKind) -> TimeInterval = { $0 == .image ? day : 30 * day }
        #expect(Set(ClipboardRules.expiredIDs(in: entries, maxCount: 500, maxAge: ages, now: now)) == ["img-old", "file-ancient"])
        #expect(ClipboardRules.expiredIDs(in: entries, maxCount: 1, maxAge: ages, now: now).sorted() == ["file-ancient", "img-old", "text-old"],
                "남은 두 개 중 최신 하나만 개수 안에 든다")
    }

    /// `clear` 의 최근 N분 지우기: 경계 시각에 복사한 것도 들어간다
    @Test func idsCopiedSinceIncludesTheBoundary() {
        let entries = [
            entry("now", copiedAt: now),
            entry("edge", copiedAt: now.addingTimeInterval(-300)),
            entry("before", copiedAt: now.addingTimeInterval(-301)),
        ]
        #expect(ClipboardRules.idsCopied(since: now.addingTimeInterval(-300), in: entries) == ["now", "edge"])
        #expect(ClipboardRules.idsCopied(since: now.addingTimeInterval(1), in: entries).isEmpty)
    }
}

@Suite("ClipboardFormatter")
struct ClipboardFormatterTests {
    let now = Date(timeIntervalSince1970: 2_000_000)

    @Test(arguments: [
        ("hello world", "hello world"),
        ("\n\n  첫 줄\t\t탭  \n둘째 줄", "첫 줄 탭"),
        ("   \n\t\n", "(공백)"),
        ("", "(빈 텍스트)"),
        ("a\r\nb", "a"),
    ])
    func textTitles(text: String, expected: String) {
        #expect(ClipboardFormatter.title(for: entry("x", text: text)) == expected)
    }

    @Test func longTitlesAreTruncated() {
        let long = String(repeating: "가", count: 300)
        let title = ClipboardFormatter.title(for: entry("x", text: long))
        #expect(title.count == ClipboardFormatter.titleLimit + 1)
        #expect(title.hasSuffix("…"))
    }

    @Test func imageAndFileTitles() {
        #expect(ClipboardFormatter.title(for: entry("i", kind: .image, width: 1280, height: 720)) == "이미지 1280×720")
        #expect(ClipboardFormatter.title(for: entry("i", kind: .image)) == "이미지")
        #expect(ClipboardFormatter.title(for: entry("f", kind: .files, files: ["/Users/me/보고서.pdf"])) == "보고서.pdf")
        #expect(ClipboardFormatter.title(for: entry("f", kind: .files, files: ["/a/x.txt", "/a/y.txt", "/a/z.txt"])) == "x.txt 외 2개")
        // Finder 경로는 자모 분해형(NFD)일 수 있다 → 제목은 조합형
        let nfd = "/tmp/" + "한글.txt".decomposedStringWithCanonicalMapping
        #expect(ClipboardFormatter.title(for: entry("f", kind: .files, files: [nfd])) == "한글.txt")
    }

    @Test func subtitles() {
        let text = entry("t", text: String(repeating: "a", count: 1234), copiedAt: now.addingTimeInterval(-180), source: "Safari")
        #expect(ClipboardFormatter.subtitle(for: text, now: now) == "Safari · 3분 전 · 1,234자")

        let image = entry("i", kind: .image, copiedAt: now, width: 10, height: 10, bytes: 245_300)
        #expect(ClipboardFormatter.subtitle(for: image, now: now) == "방금 · 245KB")

        let file = entry("f", kind: .files, copiedAt: now, source: "Finder", files: ["/Users/me/Documents/a.txt"])
        #expect(ClipboardFormatter.subtitle(for: file, now: now, homeDirectory: "/Users/me") == "Finder · 방금 · ~/Documents")
        let files = entry("f", kind: .files, copiedAt: now, files: ["/a", "/b"])
        #expect(ClipboardFormatter.subtitle(for: files, now: now) == "방금 · 파일 2개")
    }

    @Test func multilineTextSubtitleShowsLineCount() {
        let multi = entry("m", text: "첫 줄\n둘째 줄\n\n넷째 줄\n", copiedAt: now, source: "메모")
        #expect(ClipboardFormatter.subtitle(for: multi, now: now) == "메모 · 방금 · 4줄 · 15자")
        // 한 줄짜리는 예전 그대로
        let single = entry("s", text: "한 줄\n", copiedAt: now)
        #expect(ClipboardFormatter.subtitle(for: single, now: now) == "방금 · 4자")
        // 요약이 잘린 긴 텍스트: 요약의 줄 수에 "이상"
        var long = entry("l", text: "a\nb\nc", copiedAt: now)
        long.characterCount = 50_000
        #expect(!long.hasFullTextPreview)
        #expect(ClipboardFormatter.subtitle(for: long, now: now) == "방금 · 3줄 이상 · 50,000자")
    }

    @Test(arguments: [
        ("", 0), ("  \n ", 0), ("a", 1), ("a\n", 1), ("a\nb", 2), ("a\r\nb", 2), ("a\rb", 2), ("a\r\n\r\nb", 3),
        ("\na", 2), ("a\u{2028}b\u{2029}c", 3), ("a\n\n\n", 1),
    ])
    func lineCounts(text: String, expected: Int) {
        #expect(ClipboardFormatter.lineCount(text) == expected)
    }

    @Test func fullTextPreviewFlag() {
        #expect(entry("t", text: "짧은 글").hasFullTextPreview)
        var truncated = entry("t", text: String(repeating: "가", count: 10))
        truncated.characterCount = 11
        #expect(!truncated.hasFullTextPreview)
        // 한도와 같은 길이의 요약은 잘렸을 수 있다
        #expect(!entry("t", text: String(repeating: "a", count: ClipboardSearch.textLimit)).hasFullTextPreview)
        #expect(entry("t", text: String(repeating: "a", count: ClipboardSearch.textLimit - 1)).hasFullTextPreview)
        // SQLite 요약(코드 포인트 2만 개)이 글자 1만 개에서 잘린 경우: 글자 수(15,000)는 한도 아래지만 전체가 아니다
        let decomposed = String(repeating: "e\u{301}", count: 15_000)
        var sqliteTruncated = entry("t", text: String(String.UnicodeScalarView(decomposed.unicodeScalars.prefix(ClipboardSearch.textLimit))))
        sqliteTruncated.characterCount = decomposed.count
        #expect(decomposed.count == 15_000)
        #expect(sqliteTruncated.textPreview.count == 10_000)
        #expect(!sqliteTruncated.hasFullTextPreview)
    }

    @Test(arguments: [(0, "0자"), (999, "999자"), (1000, "1,000자"), (1_234_567, "1,234,567자")])
    func characterCounts(count: Int, expected: String) {
        #expect(ClipboardFormatter.characterCount(count) == expected)
    }

    @Test(arguments: [(512, "512B"), (245_300, "245KB"), (1_234_000, "1.2MB"), (250_000_000, "250MB")])
    func byteCounts(bytes: Int, expected: String) {
        #expect(ClipboardFormatter.byteCount(bytes) == expected)
    }
}

@Suite("RelativeTimeFormatter")
struct RelativeTimeFormatterTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }

    /// 2026-10-21 15:00 KST
    var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 15))!
    }

    func ago(_ seconds: TimeInterval) -> String {
        RelativeTimeFormatter.korean(now.addingTimeInterval(-seconds), now: now, calendar: calendar)
    }

    @Test func shortIntervals() {
        #expect(ago(0) == "방금")
        #expect(ago(59) == "방금")
        #expect(ago(-30) == "방금")
        #expect(ago(60) == "1분 전")
        #expect(ago(3599) == "59분 전")
        #expect(ago(3600) == "1시간 전")
        #expect(ago(86_399) == "23시간 전")
    }

    @Test func dayBasedIntervals() {
        #expect(ago(86_400) == "어제")
        // 10/19 23:00 → 이틀 전 (달력 기준)
        #expect(ago(40 * 3600) == "2일 전")
        #expect(ago(6 * 86_400) == "6일 전")
        #expect(ago(7 * 86_400) == "1주 전")
        #expect(ago(20 * 86_400) == "2주 전")
    }

    @Test func oldDatesShowCalendarDate() {
        #expect(ago(50 * 86_400) == "9월 1일")
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 3, day: 5, hour: 9))!
        #expect(RelativeTimeFormatter.korean(lastYear, now: now, calendar: calendar) == "2025년 3월 5일")
    }
}

@Suite("ClipboardSearch")
struct ClipboardSearchTests {
    let entries = [
        entry("1", text: "회의록 초안 Draft", source: "Notes"),
        entry("2", kind: .files, source: "Finder", files: ["/Users/me/" + "보고서.pdf".decomposedStringWithCanonicalMapping]),
        entry("3", kind: .image, source: "스크린샷", width: 1280, height: 720),
        entry("4", text: "https://example.com/Café", source: "Safari"),
    ]

    func ids(_ query: String) -> [String] {
        ClipboardSearch.filter(entries, query: query).map(\.id)
    }

    @Test func emptyQueryKeepsAll() {
        #expect(ids("") == ["1", "2", "3", "4"])
        #expect(ids("   ") == ["1", "2", "3", "4"])
    }

    @Test func matchesContentCaseInsensitively() {
        #expect(ids("draft") == ["1"])
        #expect(ids("초안") == ["1"])
        #expect(ids("cafe") == ["4"])
    }

    @Test func matchesFileNamesAppNamesAndImageTitles() {
        #expect(ids("보고서") == ["2"])
        #expect(ids("finder") == ["2"])
        #expect(ids("safari") == ["4"])
        #expect(ids("1280") == ["3"])
        #expect(ids("이미지") == ["3"])
    }

    @Test func allTokensMustMatch() {
        #expect(ids("회의록 notes") == ["1"])
        #expect(ids("회의록 safari").isEmpty)
    }

    @Test func searchKeyIsLimitedToTextLimit() {
        let long = String(repeating: "a", count: ClipboardSearch.textLimit) + "tail"
        let key = ClipboardSearch.searchKey(for: entry("x", text: long))
        #expect(!key.contains("tail"))
    }
}
