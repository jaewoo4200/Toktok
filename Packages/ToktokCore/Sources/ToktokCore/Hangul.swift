import Foundation

/// 한글 처리 순수 유틸 (SPEC F-20 초성 검색, F-21 한영 오타 보정).
///
/// 이론: 완성형 음절 U+AC00...U+D7A3, 초성 인덱스 = (code - 0xAC00) / 588, 중성 = (code - 0xAC00) % 588 / 28, 종성 = (code - 0xAC00) % 28.
/// 자모는 호환 자모(U+3131...U+3163)로 표현한다.
public enum Hangul {
    /// 초성 19개 (호환 자모): ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ
    public static let chosungs: [Character] = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
    /// 중성 21개
    public static let jungsungs: [Character] = Array("ㅏㅐㅑㅒㅓㅔㅕㅖㅗㅘㅙㅚㅛㅜㅝㅞㅟㅠㅡㅢㅣ")
    /// 종성 28개 (첫 번째는 없음)
    public static let jongsungs: [Character?] = [nil] + Array("ㄱㄲㄳㄴㄵㄶㄷㄹㄺㄻㄼㄽㄾㄿㅀㅁㅂㅄㅅㅆㅇㅈㅊㅋㅌㅍㅎ").map { Optional($0) }

    public static func isSyllable(_ c: Character) -> Bool {
        syllableIndex(of: c) != nil
    }

    /// 호환 자모 자음(ㄱ...ㅎ) 인지
    public static func isConsonantJamo(_ c: Character) -> Bool {
        guard let value = singleScalarValue(of: c) else { return false }
        return consonantJamoRange.contains(value)
    }

    /// 음절의 초성 (음절이 아니면 nil)
    public static func chosung(of c: Character) -> Character? {
        guard let index = syllableIndex(of: c) else { return nil }
        return chosungs[index / syllablesPerChosung]
    }

    /// 문자열의 음절을 초성으로 바꾼 문자열. 음절이 아닌 글자는 그대로. 예: "카카오톡" → "ㅋㅋㅇㅌ", "Kakao톡" → "Kakaoㅌ"
    public static func chosungString(of s: String) -> String {
        var result = ""
        result.reserveCapacity(s.utf8.count)
        for c in s {
            result.append(chosung(of: c) ?? c)
        }
        return result
    }

    /// 공백을 제외한 모든 글자가 호환 자모 자음이면 true (초성 질의). 빈 문자열은 false.
    public static func isChosungOnly(_ s: String) -> Bool {
        var hasConsonant = false
        for c in s where !c.isWhitespace {
            guard isConsonantJamo(c) else { return false }
            hasConsonant = true
        }
        return hasConsonant
    }

    /// 음절 → 자모 나열 (호환 자모). 겹받침·복합 모음은 두벌식 키 단위로 분해한다 (ㅘ → ㅗㅏ, ㄳ → ㄱㅅ). 음절이 아닌 글자는 그대로.
    public static func decompose(_ s: String) -> String {
        var result = ""
        result.reserveCapacity(s.utf8.count * 2)
        for c in s {
            guard let index = syllableIndex(of: c) else {
                result.append(c)
                continue
            }
            result.append(chosungs[index / syllablesPerChosung])
            appendKeyUnits(of: jungsungs[(index % syllablesPerChosung) / jongsungCount], to: &result)
            if let jong = jongsungs[index % jongsungCount] {
                appendKeyUnits(of: jong, to: &result)
            }
        }
        return result
    }

    /// 자모 나열 → 음절 조합 (두벌식 입력기 규칙: 복합 모음, 겹받침, 받침의 다음 음절 이동 처리). 조합 불가 자모는 그대로 둔다.
    public static func compose(_ jamo: String) -> String {
        var composer = SyllableComposer()
        for c in jamo {
            composer.feed(c)
        }
        return composer.finish()
    }

    /// 두벌식 자판에서 한글 상태로 영문을 친 경우 복원. "ㅜㅐㅅㄷ" → "note", "ㅅㄷ그ㅑㅜ미" → "terminal". 음절("노트")도 분해 후 변환.
    /// 자판에 없는 글자는 그대로. 대문자 정보는 없으므로 소문자로 돌려준다.
    public static func koreanToEnglishLayout(_ s: String) -> String {
        var result = ""
        for c in decompose(s) {
            if let keys = jamoToKeys[c] {
                result += keys
            } else {
                result.append(c)
            }
        }
        return result
    }

    /// 영문 자판 상태로 한글을 친 경우 복원. "dkssud" → "안녕", "zkzkdh" → "카카오". 대문자는 쌍자음/이중모음 키 (Q→ㅃ, W→ㅉ, E→ㄸ, R→ㄲ, T→ㅆ, O→ㅒ, P→ㅖ).
    /// 자판에 없는 글자(숫자, 기호)는 그대로.
    public static func englishToKoreanLayout(_ s: String) -> String {
        var jamo = ""
        for c in s {
            jamo.append(keyToJamo[c] ?? c)
        }
        return compose(jamo)
    }

    /// 검색 질의 확장: [원문] + (원문에 한글 자모/음절이 있으면 koreanToEnglishLayout 결과) + (원문이 영문자만이면 englishToKoreanLayout 결과).
    /// 결과는 원문과 같은 값, 빈 값, 변환 전후 동일한 값을 제외하고 순서를 유지해 중복 제거한다. 원문이 항상 첫 번째.
    public static func queryVariants(_ query: String) -> [String] {
        var variants = [query]
        var candidates: [String] = []
        if query.contains(where: isHangul) {
            candidates.append(koreanToEnglishLayout(query))
        }
        if query.contains(where: \.isASCIILetter),
           query.allSatisfy({ $0.isASCIILetter || $0 == " " }) {
            candidates.append(englishToKoreanLayout(query))
        }
        for candidate in candidates where !candidate.isEmpty && !variants.contains(candidate) {
            variants.append(candidate)
        }
        return variants
    }

    // MARK: - 내부 표

    /// 초성 하나가 차지하는 음절 수 (중성 21 × 종성 28)
    private static let syllablesPerChosung = 588
    private static let jongsungCount = 28
    private static let syllableRange: ClosedRange<UInt32> = 0xAC00...0xD7A3
    private static let consonantJamoRange: ClosedRange<UInt32> = 0x3131...0x314E
    private static let vowelJamoRange: ClosedRange<UInt32> = 0x314F...0x3163
    /// 조합형(NFD) 초성 자모 U+1100...U+1112. 파일 이름 등에서 음절이 분해된 채로 들어온 경우를 알아보는 데 쓴다.
    private static let conjoiningChoseongRange: ClosedRange<UInt32> = 0x1100...0x1112

    private static let chosungIndex: [Character: Int] = index(of: chosungs)
    private static let jungsungIndex: [Character: Int] = index(of: jungsungs)
    private static let jongsungIndex: [Character: Int] = index(of: jongsungs.compactMap { $0 }, startingAt: 1)

    /// 두벌식에서 두 키로 만드는 복합 모음 (첫 키, 둘째 키, 결과)
    private static let compoundVowels: [(Character, Character, Character)] = [
        ("ㅗ", "ㅏ", "ㅘ"), ("ㅗ", "ㅐ", "ㅙ"), ("ㅗ", "ㅣ", "ㅚ"),
        ("ㅜ", "ㅓ", "ㅝ"), ("ㅜ", "ㅔ", "ㅞ"), ("ㅜ", "ㅣ", "ㅟ"),
        ("ㅡ", "ㅣ", "ㅢ"),
    ]
    /// 두벌식에서 두 키로 만드는 겹받침 (첫 키, 둘째 키, 결과)
    private static let compoundFinals: [(Character, Character, Character)] = [
        ("ㄱ", "ㅅ", "ㄳ"), ("ㄴ", "ㅈ", "ㄵ"), ("ㄴ", "ㅎ", "ㄶ"),
        ("ㄹ", "ㄱ", "ㄺ"), ("ㄹ", "ㅁ", "ㄻ"), ("ㄹ", "ㅂ", "ㄼ"), ("ㄹ", "ㅅ", "ㄽ"),
        ("ㄹ", "ㅌ", "ㄾ"), ("ㄹ", "ㅍ", "ㄿ"), ("ㄹ", "ㅎ", "ㅀ"),
        ("ㅂ", "ㅅ", "ㅄ"),
    ]
    private static let vowelCombinations: [Character: [Character: Character]] = combinations(of: compoundVowels)
    private static let finalCombinations: [Character: [Character: Character]] = combinations(of: compoundFinals)
    /// 복합 자모 → 두벌식 키 단위 두 자모
    private static let compoundSplits: [Character: (Character, Character)] = Dictionary(
        uniqueKeysWithValues: (compoundVowels + compoundFinals).map { ($0.2, ($0.0, $0.1)) }
    )

    /// 두벌식 키 배치 (소문자 키 → 자모)
    private static let lowercaseLayout: [(Character, Character)] = [
        ("q", "ㅂ"), ("w", "ㅈ"), ("e", "ㄷ"), ("r", "ㄱ"), ("t", "ㅅ"), ("y", "ㅛ"), ("u", "ㅕ"),
        ("i", "ㅑ"), ("o", "ㅐ"), ("p", "ㅔ"), ("a", "ㅁ"), ("s", "ㄴ"), ("d", "ㅇ"), ("f", "ㄹ"),
        ("g", "ㅎ"), ("h", "ㅗ"), ("j", "ㅓ"), ("k", "ㅏ"), ("l", "ㅣ"), ("z", "ㅋ"), ("x", "ㅌ"),
        ("c", "ㅊ"), ("v", "ㅍ"), ("b", "ㅠ"), ("n", "ㅜ"), ("m", "ㅡ"),
    ]
    /// ⇧ 를 누르면 다른 자모가 나오는 키 (대문자 키 → 자모)
    private static let shiftedLayout: [(Character, Character)] = [
        ("Q", "ㅃ"), ("W", "ㅉ"), ("E", "ㄸ"), ("R", "ㄲ"), ("T", "ㅆ"), ("O", "ㅒ"), ("P", "ㅖ"),
    ]

    /// 영문 키(대소문자) → 자모. ⇧ 로 바뀌지 않는 대문자는 소문자와 같은 자모.
    private static let keyToJamo: [Character: Character] = {
        var map: [Character: Character] = [:]
        for (key, jamo) in lowercaseLayout {
            map[key] = jamo
            map[Character(key.uppercased())] = jamo
        }
        for (key, jamo) in shiftedLayout {
            map[key] = jamo
        }
        return map
    }()

    /// 자모 → 두벌식 키 (소문자). 복합 모음·겹받침은 두 키로 돌려준다 (ㅘ → "hk", ㄳ → "rt").
    private static let jamoToKeys: [Character: String] = {
        var map: [Character: String] = [:]
        for (key, jamo) in lowercaseLayout {
            map[jamo] = String(key)
        }
        for (key, jamo) in shiftedLayout {
            map[jamo] = key.lowercased()
        }
        for (compound, (first, second)) in compoundSplits {
            if let a = map[first], let b = map[second] {
                map[compound] = a + b
            }
        }
        return map
    }()

    // MARK: - 내부 도우미

    private static func index(of characters: [Character], startingAt start: Int = 0) -> [Character: Int] {
        Dictionary(uniqueKeysWithValues: characters.enumerated().map { ($0.element, $0.offset + start) })
    }

    private static func combinations(of table: [(Character, Character, Character)]) -> [Character: [Character: Character]] {
        var map: [Character: [Character: Character]] = [:]
        for (first, second, result) in table {
            map[first, default: [:]][second] = result
        }
        return map
    }

    private static func singleScalarValue(of c: Character) -> UInt32? {
        let scalars = c.unicodeScalars
        guard scalars.count == 1, let scalar = scalars.first else { return nil }
        return scalar.value
    }

    /// 완성형 음절의 0 기반 인덱스 (code - 0xAC00). 조합형(NFD)으로 분해된 음절도 정규화해 알아본다.
    private static func syllableIndex(of c: Character) -> Int? {
        let scalars = c.unicodeScalars
        guard let first = scalars.first else { return nil }
        var value = first.value
        if scalars.count > 1 {
            guard conjoiningChoseongRange.contains(value) else { return nil }
            let composed = String(c).precomposedStringWithCanonicalMapping.unicodeScalars
            guard composed.count == 1, let scalar = composed.first else { return nil }
            value = scalar.value
        }
        guard syllableRange.contains(value) else { return nil }
        return Int(value - syllableRange.lowerBound)
    }

    private static func isVowelJamo(_ c: Character) -> Bool {
        guard let value = singleScalarValue(of: c) else { return false }
        return vowelJamoRange.contains(value)
    }

    /// 완성형 음절 또는 호환 자모
    private static func isHangul(_ c: Character) -> Bool {
        isSyllable(c) || isConsonantJamo(c) || isVowelJamo(c)
    }

    private static func appendKeyUnits(of jamo: Character, to result: inout String) {
        if let (first, second) = compoundSplits[jamo] {
            result.append(first)
            result.append(second)
        } else {
            result.append(jamo)
        }
    }

    /// 두벌식 입력기처럼 자모를 하나씩 받아 음절을 조합한다.
    private struct SyllableComposer {
        private var output = ""
        /// 조합 중인 초성 (초성 표에 있는 자음만)
        private var cho: Character?
        /// 조합 중인 중성 (복합 모음 포함). 초성 없이 모음만 친 경우에도 쓴다.
        private var jung: Character?
        /// 조합 중인 종성 (겹받침 포함). 초성과 중성이 있을 때만 생긴다.
        private var jong: Character?

        mutating func feed(_ c: Character) {
            if Hangul.isConsonantJamo(c) {
                feedConsonant(c)
            } else if Hangul.isVowelJamo(c) {
                feedVowel(c)
            } else {
                flush()
                output.append(c)
            }
        }

        mutating func finish() -> String {
            flush()
            return output
        }

        private mutating func feedConsonant(_ c: Character) {
            if cho != nil, jung != nil {
                if let current = jong {
                    if let compound = Hangul.finalCombinations[current]?[c] {
                        jong = compound
                        return
                    }
                } else if Hangul.jongsungIndex[c] != nil {
                    jong = c
                    return
                }
            }
            flush()
            startSyllable(with: c)
        }

        private mutating func feedVowel(_ v: Character) {
            if let current = jong {
                // 받침이 다음 음절의 초성으로 넘어간다. 겹받침이면 뒤쪽 자음만 넘어간다.
                let moved: Character
                if let (first, second) = Hangul.compoundSplits[current] {
                    jong = first
                    moved = second
                } else {
                    jong = nil
                    moved = current
                }
                flush()
                startSyllable(with: moved)
                jung = v
                return
            }
            if let current = jung {
                if let compound = Hangul.vowelCombinations[current]?[v] {
                    jung = compound
                    return
                }
                // 합칠 수 없는 모음은 앞 음절을 끝내고 초성 없는 모음으로 남는다.
                flush()
            }
            jung = v
        }

        /// 새 음절을 자음으로 시작한다. 초성이 될 수 없는 자음(겹자음 자모)은 그대로 내보낸다.
        private mutating func startSyllable(with consonant: Character) {
            if Hangul.chosungIndex[consonant] != nil {
                cho = consonant
            } else {
                output.append(consonant)
            }
        }

        private mutating func flush() {
            defer {
                cho = nil
                jung = nil
                jong = nil
            }
            guard let choJamo = cho else {
                if let jung { output.append(jung) }
                return
            }
            guard let jungJamo = jung,
                  let choIndex = Hangul.chosungIndex[choJamo],
                  let jungIndex = Hangul.jungsungIndex[jungJamo] else {
                output.append(choJamo)
                return
            }
            let jongIndex = jong.flatMap { Hangul.jongsungIndex[$0] } ?? 0
            let value = Hangul.syllableRange.lowerBound
                + UInt32((choIndex * Hangul.jungsungs.count + jungIndex) * Hangul.jongsungCount + jongIndex)
            if let scalar = Unicode.Scalar(value) {
                output.append(Character(scalar))
            }
        }
    }
}

private extension Character {
    var isASCIILetter: Bool {
        isASCII && isLetter
    }
}
