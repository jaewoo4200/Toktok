import Foundation
import Testing
@testable import ToktokCore

@Suite("Subtitles.timestamps")
struct SubtitleTimestampTests {
    @Test(arguments: [
        ("00:01:02,500", 62.5),
        ("00:01:02.500", 62.5),
        ("01:02.5", 62.5),
        ("1:02:03.25", 3723.25),
        ("00:00:01,5", 1.5),
        ("00:00:01,05", 1.05),
        ("00:00:00,001", 0.001),
        ("00:00:05", 5.0),
        ("90:00", 5400.0),
        ("100:00:00,000", 360_000.0),
        (" 00:00:01,000 ", 1.0),
        ("1:5", 65.0),
    ])
    func parses(text: String, expected: Double) throws {
        let value = try #require(Subtitles.parseTimestamp(text))
        #expect(abs(value - expected) < 1e-9)
    }

    @Test(arguments: ["", "5", "1.5", "00:60", "00:00:60,000", "00:60:00", "a:bc", "1:02:03:04", "00:01,", "00:01.abc",
                      "-00:01", "00:-1", "00:001", ":30", "1:", "00:01,0000000000"])
    func rejectsMalformed(text: String) {
        #expect(Subtitles.parseTimestamp(text) == nil)
    }

    @Test(arguments: [
        (62.5, ",", "00:01:02,500"),
        (62.5, ".", "00:01:02.500"),
        (0, ",", "00:00:00,000"),
        (3723.25, ".", "01:02:03.250"),
        (1.0006, ",", "00:00:01,001"),
        (1.0004, ",", "00:00:01,000"),
        (59.9996, ",", "00:01:00,000"),
        (-3, ",", "00:00:00,000"),
        (360_000, ".", "100:00:00.000"),
    ] as [(Double, Character, String)])
    func formats(seconds: Double, separator: Character, expected: String) {
        #expect(Subtitles.timestamp(seconds, millisecondSeparator: separator) == expected)
    }

    @Test func nonFiniteFormatsAsZero() {
        #expect(Subtitles.timestamp(.nan, millisecondSeparator: ",") == "00:00:00,000")
        #expect(Subtitles.timestamp(-.infinity, millisecondSeparator: ".") == "00:00:00.000")
    }
}

@Suite("Subtitles.parseSRT")
struct SRTParseTests {
    @Test func parsesStandardFile() {
        let srt = """
        1
        00:00:01,000 --> 00:00:03,500
        안녕하세요
        반갑습니다

        2
        00:00:04,000 --> 00:00:06,000
        <i>Second</i>

        """
        #expect(Subtitles.parseSRT(srt) == [
            SubtitleCue(start: 1, end: 3.5, text: "안녕하세요\n반갑습니다"),
            SubtitleCue(start: 4, end: 6, text: "<i>Second</i>"),
        ])
    }

    @Test func toleratesBOMAndCRLF() {
        let srt = "\u{FEFF}1\r\n00:00:01,000 --> 00:00:02,000\r\nHello\r\nWorld\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000\r\nBye\r\n"
        #expect(Subtitles.parseSRT(srt) == [
            SubtitleCue(start: 1, end: 2, text: "Hello\nWorld"),
            SubtitleCue(start: 3, end: 4, text: "Bye"),
        ])
        let classicMac = "1\r00:00:01,000 --> 00:00:02,000\rHello\r\r"
        #expect(Subtitles.parseSRT(classicMac) == [SubtitleCue(start: 1, end: 2, text: "Hello")])
    }

    @Test func toleratesMissingAndGarbledIndexLines() {
        let srt = """
        00:00:01,000 --> 00:00:02,000
        No index

        #2x
        00:00:03,000 --> 00:00:04,000
        Garbled index

        """
        #expect(Subtitles.parseSRT(srt).map(\.text) == ["No index", "Garbled index"])
    }

    @Test func toleratesMissingBlankLineBetweenCues() {
        let srt = """
        1
        00:00:01,000 --> 00:00:02,000
        First
        2
        00:00:03,000 --> 00:00:04,000
        Second
        00:00:05,000 --> 00:00:06,000
        Third
        """
        #expect(Subtitles.parseSRT(srt) == [
            SubtitleCue(start: 1, end: 2, text: "First"),
            SubtitleCue(start: 3, end: 4, text: "Second"),
            SubtitleCue(start: 5, end: 6, text: "Third"),
        ])
    }

    @Test func toleratesDotMillisShortMillisAndPositionTags() {
        let srt = """
        1
        00:00:01.5 --> 00:00:02.25 X1:100 X2:600 Y1:50 Y2:80
        Dots and short millis

        2
        0:00:03,7-->0:00:04,000
        No spaces around arrow
        """
        let cues = Subtitles.parseSRT(srt)
        #expect(cues.count == 2)
        #expect(cues.first?.start == 1.5)
        #expect(cues.first?.end == 2.25)
        #expect(abs((cues.last?.start ?? 0) - 3.7) < 1e-9)
        #expect(cues.last?.text == "No spaces around arrow")
    }

    @Test func toleratesExtraBlankLinesAndSkipsEmptyCues() {
        let srt = "\n\n\n1\n00:00:01,000 --> 00:00:02,000\n\nAfter blank\n\n\n\n2\n00:00:03,000 --> 00:00:04,000\n\n\n3\n00:00:05,000 --> 00:00:06,000\n   \nLast\n\n\n"
        #expect(Subtitles.parseSRT(srt) == [
            SubtitleCue(start: 1, end: 2, text: "After blank"),
            SubtitleCue(start: 5, end: 6, text: "Last"),
        ])
    }

    @Test func trimsLineWhitespaceAndDropsIndexOnly() {
        let srt = "1\n00:00:01,000 --> 00:00:02,000\n  padded line  \n\t- dash\n"
        #expect(Subtitles.parseSRT(srt).first?.text == "padded line\n- dash")
    }

    @Test func ignoresGarbageAndEmptyInput() {
        #expect(Subtitles.parseSRT("") == [])
        #expect(Subtitles.parseSRT("just some text\nwithout timing\n") == [])
        #expect(Subtitles.parseSRT("1\n00:00:aa,000 --> 00:00:02,000\nBroken\n") == [])
    }

    @Test func srtCuesHaveNoIdentifier() {
        let srt = "7\n00:00:01,000 --> 00:00:02,000\nText\n"
        #expect(Subtitles.parseSRT(srt).first?.identifier == nil)
    }
}

@Suite("Subtitles.parseVTT")
struct VTTParseTests {
    @Test func parsesHeaderNotesStylesRegionsIdentifiersAndSettings() {
        let vtt = """
        WEBVTT - 한국어 자막
        Kind: captions
        Language: ko

        STYLE
        ::cue { color: yellow }

        REGION
        id:fred width:40%

        NOTE 이 블록은
        건너뛴다

        intro
        00:01.000 --> 00:04.000 align:start position:10% line:0
        <v 철수>안녕</v>
        둘째 줄

        NOTE
        한 줄 더

        00:00:05.500 --> 00:00:07.250
        두 번째

        3
        01:02:03.000 --> 01:02:04.000 size:50%
        세 번째
        """
        #expect(Subtitles.parseVTT(vtt) == [
            SubtitleCue(start: 1, end: 4, text: "<v 철수>안녕</v>\n둘째 줄", identifier: "intro"),
            SubtitleCue(start: 5.5, end: 7.25, text: "두 번째"),
            SubtitleCue(start: 3723, end: 3724, text: "세 번째", identifier: "3"),
        ])
    }

    @Test func toleratesBOMCRLFAndPlainHeader() {
        let vtt = "\u{FEFF}WEBVTT\r\n\r\n00:01.000 --> 00:02.000\r\nHi\r\n"
        #expect(Subtitles.parseVTT(vtt) == [SubtitleCue(start: 1, end: 2, text: "Hi")])
    }

    @Test func cueGluedToHeaderIsStillRead() {
        let vtt = "WEBVTT\n00:01.000 --> 00:02.000\nGlued\n"
        #expect(Subtitles.parseVTT(vtt) == [SubtitleCue(start: 1, end: 2, text: "Glued")])
    }

    @Test func readsCuesWithoutHeaderAndSkipsEmptyCues() {
        let vtt = "00:01.000 --> 00:02.000\nNo header\n\nempty-cue\n00:03.000 --> 00:04.000\n\n00:05.000 --> 00:06.000\nLast\n"
        #expect(Subtitles.parseVTT(vtt) == [
            SubtitleCue(start: 1, end: 2, text: "No header"),
            SubtitleCue(start: 5, end: 6, text: "Last"),
        ])
    }

    @Test func noteKeywordMustStandAlone() {
        // "NOTES" 로 시작하는 식별자는 NOTE 블록이 아니다
        let vtt = "WEBVTT\n\nNOTES-1\n00:01.000 --> 00:02.000\nReal cue\n"
        #expect(Subtitles.parseVTT(vtt) == [SubtitleCue(start: 1, end: 2, text: "Real cue", identifier: "NOTES-1")])
    }

    @Test func emptyAndHeaderOnly() {
        #expect(Subtitles.parseVTT("") == [])
        #expect(Subtitles.parseVTT("WEBVTT\n") == [])
    }
}

@Suite("Subtitles.serialize")
struct SubtitleSerializeTests {
    let cues = [
        SubtitleCue(start: 1, end: 3.5, text: "First\nline two", identifier: "a"),
        SubtitleCue(start: 62.5, end: 3723.25, text: "Second"),
    ]

    @Test func writesSRT() {
        #expect(Subtitles.serializeSRT(cues) == """
        1
        00:00:01,000 --> 00:00:03,500
        First
        line two

        2
        00:01:02,500 --> 01:02:03,250
        Second

        """)
        #expect(Subtitles.serializeSRT([]) == "")
    }

    @Test func writesVTT() {
        #expect(Subtitles.serializeVTT(cues) == """
        WEBVTT

        a
        00:00:01.000 --> 00:00:03.500
        First
        line two

        00:01:02.500 --> 01:02:03.250
        Second

        """)
        #expect(Subtitles.serializeVTT([]) == "WEBVTT\n\n")
    }

    @Test func removesBlankLinesInsideCueText() {
        let cue = SubtitleCue(start: 0, end: 1, text: "top\n\n  \nbottom\r\n")
        #expect(Subtitles.serializeSRT([cue]) == "1\n00:00:00,000 --> 00:00:01,000\ntop\nbottom\n")
    }

    @Test func vttReplacesForbiddenArrow() {
        let cue = SubtitleCue(start: 0, end: 1, text: "a --> b", identifier: "x-->y")
        #expect(Subtitles.serializeVTT([cue]) == "WEBVTT\n\nx->y\n00:00:00.000 --> 00:00:01.000\na -> b\n")
    }

    @Test func roundTripsSRTAndVTT() {
        let srtCues = cues.map { SubtitleCue(start: $0.start, end: $0.end, text: $0.text) }
        #expect(Subtitles.parseSRT(Subtitles.serializeSRT(srtCues)) == srtCues)
        #expect(Subtitles.parseVTT(Subtitles.serializeVTT(cues)) == cues)
    }

    @Test func convertsSRTToVTT() {
        let srt = "1\r\n00:00:01,000 --> 00:00:02,000\r\nHello\r\n"
        #expect(Subtitles.serializeVTT(Subtitles.parseSRT(srt)) == "WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHello\n")
    }
}

@Suite("Subtitles.plainText")
struct SubtitlePlainTextTests {
    @Test func stripsMarkupAndJoinsLines() {
        let cues = [
            SubtitleCue(start: 0, end: 1, text: "<i>Hello</i>\n<b>there</b>"),
            SubtitleCue(start: 1, end: 2, text: "<font color=\"#ffffff\">White</font> <u>under</u>"),
            SubtitleCue(start: 2, end: 3, text: "<v Bob>Hi <c.yellow>you</c></v>"),
            SubtitleCue(start: 3, end: 4, text: "Karaoke <00:00:03.500>words <00:00:03.800>here"),
            SubtitleCue(start: 4, end: 5, text: "{\\an8}Top line"),
        ]
        #expect(Subtitles.plainText(cues) == "Hello there\nWhite under\nHi you\nKaraoke words here\nTop line\n")
    }

    @Test func decodesEntities() {
        let cues = [SubtitleCue(start: 0, end: 1, text: "Tom &amp; Jerry &lt;3&gt;&nbsp;fin &amp;lt;")]
        #expect(Subtitles.plainText(cues) == "Tom & Jerry <3> fin &lt;\n")
    }

    @Test func keepsTextThatOnlyLooksLikeMarkup() {
        let cues = [SubtitleCue(start: 0, end: 1, text: "1 < 2 and I <3 you > me")]
        #expect(Subtitles.plainText(cues) == "1 < 2 and I <3 you > me\n")
    }

    @Test func dropsConsecutiveDuplicatesAndEmptyCues() {
        let cues = [
            SubtitleCue(start: 0, end: 1, text: "Same"),
            SubtitleCue(start: 1, end: 2, text: "<i>Same</i>"),
            SubtitleCue(start: 2, end: 3, text: "<i></i>"),
            SubtitleCue(start: 3, end: 4, text: "Other"),
            SubtitleCue(start: 4, end: 5, text: "Same"),
        ]
        #expect(Subtitles.plainText(cues) == "Same\nOther\nSame\n")
    }

    @Test func collapsesWhitespace() {
        let cues = [SubtitleCue(start: 0, end: 1, text: "  spaced   out  \r\n second\tline ")]
        #expect(Subtitles.plainText(cues) == "spaced out second line\n")
    }

    @Test func emptyInputIsEmpty() {
        #expect(Subtitles.plainText([]) == "")
        #expect(Subtitles.plainText([SubtitleCue(start: 0, end: 1, text: "{\\i1}<i></i>")]) == "")
    }
}

@Suite("Subtitles.shifted")
struct SubtitleShiftTests {
    let cues = [
        SubtitleCue(start: 1, end: 2, text: "a", identifier: "x"),
        SubtitleCue(start: 3, end: 5, text: "b"),
    ]

    @Test func shiftsForward() {
        #expect(Subtitles.shifted(cues, by: 1.5) == [
            SubtitleCue(start: 2.5, end: 3.5, text: "a", identifier: "x"),
            SubtitleCue(start: 4.5, end: 6.5, text: "b"),
        ])
    }

    @Test func shiftsBackClampingAndDroppingCues() {
        // 첫 큐는 끝이 0 이하가 되어 빠지고, 둘째 큐는 시작이 0 에 걸린다
        #expect(Subtitles.shifted(cues, by: -3.5) == [SubtitleCue(start: 0, end: 1.5, text: "b")])
        #expect(Subtitles.shifted(cues, by: -2) == [SubtitleCue(start: 1, end: 3, text: "b")])
        #expect(Subtitles.shifted(cues, by: -10) == [])
    }

    @Test func zeroAndNonFiniteShiftKeepCues() {
        #expect(Subtitles.shifted(cues, by: 0) == cues)
        #expect(Subtitles.shifted(cues, by: .nan) == cues)
    }
}
