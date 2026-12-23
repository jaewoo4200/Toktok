import Foundation
import Testing
@testable import ToktokCore

@Suite("Hangul")
struct HangulTests {
    // MARK: - 분류

    @Test func syllableRangeBoundaries() {
        #expect(Hangul.isSyllable("가"))
        #expect(Hangul.isSyllable("힣"))
        #expect(!Hangul.isSyllable("ㄱ"))
        #expect(!Hangul.isSyllable("a"))
        #expect(!Hangul.isSyllable("1"))
    }

    @Test func decomposedSyllableIsRecognized() {
        // 조합형(NFD)으로 들어온 "한" (파일 이름 등)
        let nfd = Character("\u{1112}\u{1161}\u{11AB}")
        #expect(Hangul.isSyllable(nfd))
        #expect(Hangul.chosung(of: nfd) == "ㅎ")
    }

    @Test func consonantJamoClassification() {
        #expect(Hangul.isConsonantJamo("ㄱ"))
        #expect(Hangul.isConsonantJamo("ㅎ"))
        #expect(Hangul.isConsonantJamo("ㄲ"))
        #expect(!Hangul.isConsonantJamo("ㅏ"))
        #expect(!Hangul.isConsonantJamo("가"))
        #expect(!Hangul.isConsonantJamo("g"))
    }

    // MARK: - 초성 (F-20)

    @Test func chosungOfSyllable() {
        #expect(Hangul.chosung(of: "가") == "ㄱ")
        #expect(Hangul.chosung(of: "까") == "ㄲ")
        #expect(Hangul.chosung(of: "힣") == "ㅎ")
        #expect(Hangul.chosung(of: "톡") == "ㅌ")
        #expect(Hangul.chosung(of: "ㄱ") == nil)
        #expect(Hangul.chosung(of: "K") == nil)
    }

    @Test func chosungStringKeepsNonSyllables() {
        #expect(Hangul.chosungString(of: "카카오톡") == "ㅋㅋㅇㅌ")
        #expect(Hangul.chosungString(of: "Kakao톡") == "Kakaoㅌ")
        #expect(Hangul.chosungString(of: "사진 2024") == "ㅅㅈ 2024")
        #expect(Hangul.chosungString(of: "") == "")
    }

    @Test(arguments: [
        ("ㅋㅋㅇ", true),
        ("ㅋ ㅋ", true),
        ("ㄲ", true),
        ("ㅋ카", false),
        ("ㅋa", false),
        ("ㅏ", false),
        ("", false),
        ("   ", false),
    ])
    func chosungOnlyQuery(input: String, expected: Bool) {
        #expect(Hangul.isChosungOnly(input) == expected)
    }

    // MARK: - 분해

    @Test(arguments: [
        ("왕", "ㅇㅗㅏㅇ"),
        ("닭", "ㄷㅏㄹㄱ"),
        ("뷁", "ㅂㅜㅔㄹㄱ"),
        ("안녕", "ㅇㅏㄴㄴㅕㅇ"),
        ("값", "ㄱㅏㅂㅅ"),
        ("의사", "ㅇㅡㅣㅅㅏ"),
        ("Hi 노트!", "Hi ㄴㅗㅌㅡ!"),
        ("ㅋㅋ", "ㅋㅋ"),
        ("ㅘ", "ㅘ"),
        ("", ""),
    ])
    func decompose(input: String, expected: String) {
        #expect(Hangul.decompose(input) == expected)
    }

    // MARK: - 조합 (두벌식 입력기 규칙)

    @Test(arguments: [
        ("ㅇㅏㄴㄴㅕㅇ", "안녕"),
        ("ㅋㅏㅋㅏㅇㅗ", "카카오"),
        ("ㄱㅏㄱ", "각"),
        ("ㅇㅗㅏ", "와"),
        ("ㄷㅏㄹㄱ", "닭"),
        // 겹받침 뒤에 모음이 오면 뒤쪽 자음만 다음 음절로 넘어간다
        ("ㄷㅏㄹㄱㅣ", "달기"),
        ("ㄷㅏㄹㄱㅇㅣ", "닭이"),
        // ㅄ 이 될 수 있어도 뒤 모음이 ㅅ 을 가져간다
        ("ㅂㅏㅂㅅㅏ", "밥사"),
        ("ㄱㅏㅂㅅ", "값"),
        ("ㅂㅜㅔㄹㄱ", "뷁"),
        ("ㅇㅡㅣㅅㅏ", "의사"),
        ("ㄱㅗㅇㅏ", "고아"),
    ])
    func composeSyllables(input: String, expected: String) {
        #expect(Hangul.compose(input) == expected)
    }

    @Test(arguments: [
        // 초성 없는 모음, 홀로 선 자음은 자모로 남는다
        ("ㅏ", "ㅏ"),
        ("ㄱ", "ㄱ"),
        ("ㅋㅋㅇ", "ㅋㅋㅇ"),
        ("ㄱㅅ", "ㄱㅅ"),
        ("ㅜㅐㅅㄷ", "ㅜㅐㅅㄷ"),
        // 초성 없이 친 복합 모음
        ("ㅗㅏ", "ㅘ"),
        // 합칠 수 없는 모음은 새 자모로
        ("ㄱㅏㅏ", "가ㅏ"),
        // ㄸ ㅃ ㅉ 은 받침이 될 수 없어 다음 음절 초성이 된다
        ("ㄱㅏㄸㅏ", "가따"),
        ("ㄱㅏㄸ", "가ㄸ"),
        // 쌍자음 받침
        ("ㅇㅣㅆㄷㅏ", "있다"),
        // 자모가 아닌 글자는 조합을 끊는다
        ("ㅇㅏㄴ1ㄴㅕㅇ", "안1녕"),
        ("ㄱ ㅏ", "ㄱ ㅏ"),
        ("", ""),
    ])
    func composeKeepsUncomposableJamo(input: String, expected: String) {
        #expect(Hangul.compose(input) == expected)
    }

    @Test func composeRoundTripsDecompose() {
        for word in ["카카오톡", "닭볶음탕", "뷁", "의외", "괜찮아", "읽었다", "없어", "밟고"] {
            #expect(Hangul.compose(Hangul.decompose(word)) == word)
        }
    }

    // MARK: - 한영 오타 보정 (F-21)

    @Test(arguments: [
        ("ㅜㅐㅅㄷ", "note"),
        ("노트", "shxm"),
        ("ㅅㄷㄱㅡㅑㅜㅁㅣ", "terminal"),
        ("ㅅㄷ그ㅑㅜ미", "terminal"),
        ("ㅍㅑㅜㅇㄷㄱ", "vinder"),
        ("ㄴㅁㄹㅁㄱㅑ", "safari"),
        ("ㅘ", "hk"),
        ("값", "rkqt"),
        ("ㄲㅆ", "rt"),
        ("ㅜㅐㅅㄷ 2024", "note 2024"),
    ])
    func koreanToEnglish(input: String, expected: String) {
        #expect(Hangul.koreanToEnglishLayout(input) == expected)
    }

    @Test(arguments: [
        ("dkssud", "안녕"),
        ("zkzkdh", "카카오"),
        ("rkr", "각"),
        ("dhk", "와"),
        ("ekfr", "닭"),
        ("ekfrl", "달기"),
        ("ekfrdl", "닭이"),
        ("qkqtk", "밥사"),
        ("dkssud1", "안녕1"),
        ("dkssud tptkd", "안녕 세상"),
        ("dlTek", "있다"),
        ("Rk", "까"),
        ("RK", "까"),
        ("Gk", "하"),
        ("note", "ㅜㅐㅅㄷ"),
        ("terminal", "ㅅㄷ그ㅑㅜ미"),
    ])
    func englishToKorean(input: String, expected: String) {
        #expect(Hangul.englishToKoreanLayout(input) == expected)
    }

    // MARK: - 질의 확장

    @Test(arguments: [
        ("note", ["note", "ㅜㅐㅅㄷ"]),
        ("ㅜㅐㅅㄷ", ["ㅜㅐㅅㄷ", "note"]),
        ("dkssud", ["dkssud", "안녕"]),
        ("카카오", ["카카오", "zkzkdh"]),
        ("사진 2024", ["사진 2024", "tkwls 2024"]),
        ("vs code", ["vs code", "ㅍㄴ 챙ㄷ"]),
        ("", [""]),
        ("2024", ["2024"]),
        ("   ", ["   "]),
    ])
    func queryVariants(input: String, expected: [String]) {
        #expect(Hangul.queryVariants(input) == expected)
    }

    @Test func queryVariantsKeepOriginalFirstAndUnique() {
        for query in ["note", "카카오톡", "ㅋㅋㅇ", "Safari", "a1", "!@#"] {
            let variants = Hangul.queryVariants(query)
            #expect(variants.first == query)
            #expect(Set(variants).count == variants.count)
            #expect(!variants.dropFirst().contains(""))
        }
    }
}
