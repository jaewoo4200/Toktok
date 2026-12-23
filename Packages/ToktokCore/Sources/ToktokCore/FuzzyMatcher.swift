import Foundation

/// 매칭 종류. 숫자가 클수록 강한 매칭.
public enum MatchKind: Int, Sendable, Comparable, Codable, Hashable {
    /// 띄엄띄엄 부분 수열 매칭 (예: "vsc" 의 글자들이 순서대로 등장)
    case fuzzy = 1
    /// 각 단어 시작 글자 매칭 / 단어 경계에서 시작하는 매칭 (예: "vsc" → "Visual Studio Code", "stu" → "Visual Studio")
    case wordStart = 2
    /// 접두 매칭 (예: "saf" → "Safari")
    case prefix = 3
    /// 전체 일치 (대소문자·발음 구별 부호 무시)
    case exact = 4

    public static func < (lhs: MatchKind, rhs: MatchKind) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct MatchResult: Sendable, Equatable, Hashable {
    public var kind: MatchKind
    /// 0.0 ... 1.0. 종류 간 비교 가능해야 한다: exact 1.0, prefix 0.8~0.95, wordStart 0.6~0.8, fuzzy 0.2~0.6 권장.
    public var score: Double
    /// 하이라이트용: 매칭된 글자 위치 (대상 문자열의 Character 오프셋, 오름차순, 병합된 범위)
    public var ranges: [Range<Int>]
    /// `bestMatch` 에서 어떤 키가 매칭됐는지 (keys 배열 인덱스). 단일 `match` 는 0.
    public var keyIndex: Int

    public init(kind: MatchKind, score: Double, ranges: [Range<Int>], keyIndex: Int = 0) {
        self.kind = kind
        self.score = score
        self.ranges = ranges
        self.keyIndex = keyIndex
    }
}

/// 순수 매처 (SPEC F-05 1차). 대소문자, 발음 구별 부호를 무시하고 유니코드 NFC 기준으로 비교한다.
///
/// 규칙:
/// - 빈 query 또는 빈 target → nil. query 가 target 보다 길면(정규화 후) nil.
/// - 공백은 query 에서 토큰 구분으로만 쓰고 매칭 대상에서는 단어 경계로 취급한다. 여러 토큰이면 각 토큰이 모두 매칭돼야 하고 점수는 평균, kind 는 가장 약한 것.
/// - 우선순위: exact > prefix > wordStart > fuzzy. 같은 kind 안에서는 더 짧은 target, 더 앞쪽 매칭, 연속 매칭이 높은 점수.
/// - 한글은 음절 단위로 비교한다 (초성 매칭은 호출자가 matchKeys 에 초성 문자열을 넣어 처리하므로 여기서 다루지 않는다).
///
/// 구현 메모:
/// - 점수 띠: exact 1.0, prefix 0.85...0.95, wordStart 0.60...0.80, fuzzy 0.20...0.58. 띠가 겹치지 않으므로 종류 순서가 점수 순서와 같다.
///   여러 토큰의 평균은 가장 약한 종류의 띠 상한으로 자른다.
/// - 여러 토큰 질의는 토큰을 공백 하나로 이은 구절 전체도 하나의 토큰처럼 매칭해 보고 더 좋은 쪽을 쓴다
///   ("visual studio code" → "Visual Studio Code" 는 exact). 구절이 매칭되면 모든 토큰도 매칭되므로 토큰 규칙과 어긋나지 않는다.
/// - 단어 경계: 첫 단어 글자, 공백·구두점·기호 뒤, camelCase(원본 기준), 글자↔숫자 전환, 한글 등 대소문자 없는 문자↔라틴 문자 전환.
/// - 정규화로 글자 수가 바뀌면(ß → ss 등) ranges 는 빈 배열이다 (틀린 하이라이트 대신).
/// - 시간 복잡도 O(질의 길이 × 대상 길이). 매칭되지 않는 대상은 부분 수열 검사(O(대상 길이))에서 바로 걸러진다.
public enum FuzzyMatcher {
    /// 단일 대상 문자열에 대한 매칭
    public static func match(_ query: String, in target: String) -> MatchResult? {
        PreparedQuery(query)?.match(in: target)
    }

    /// 여러 키 중 가장 좋은 매칭 (score 최대, 같으면 작은 keyIndex). keyIndex 를 채워서 반환.
    public static func bestMatch(_ query: String, keys: [String]) -> MatchResult? {
        guard let prepared = PreparedQuery(query) else { return nil }
        var best: MatchResult?
        for (index, key) in keys.enumerated() {
            guard var result = prepared.match(in: key) else { continue }
            if let current = best, result.score <= current.score { continue }
            result.keyIndex = index
            best = result
        }
        return best
    }

    /// 비교용 정규화: NFC, 소문자, 발음 구별 부호 제거. 테스트와 다른 모듈에서도 같은 규칙을 쓰도록 공개한다.
    public static func normalize(_ s: String) -> String {
        // ASCII 와 한글 음절·호환 자모만으로 된 문자열은 folding 결과가 소문자화와 같다 (테스트로 확인). 비싼 folding 을 건너뛴다.
        if s.unicodeScalars.allSatisfy({ CharClass.simple($0.value) != nil }) {
            return s.lowercased()
        }
        return s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }
}

// MARK: - 점수 띠

/// 종류별 점수 띠. 띠가 겹치지 않으므로 종류 순서가 점수 순서와 같다. Ranker 가 파일 날짜로 띠 안의 위치를 다시 매길 때도 쓴다.
public extension MatchKind {
    /// 이 종류가 가질 수 있는 최저 점수
    var scoreFloor: Double {
        switch self {
        case .exact: 1.0
        case .prefix: 0.85
        case .wordStart: 0.60
        case .fuzzy: 0.20
        }
    }

    /// 이 종류가 가질 수 있는 최고 점수. 다음 종류의 최저 점수보다 작다.
    var scoreCeiling: Double {
        switch self {
        case .exact: 1.0
        case .prefix: 0.95
        case .wordStart: 0.80
        case .fuzzy: 0.58
        }
    }
}

private extension MatchKind {
    /// 0...1 품질 값을 이 종류의 점수 띠로 옮긴다.
    func score(quality: Double) -> Double {
        scoreFloor + (scoreCeiling - scoreFloor) * min(max(quality, 0), 1)
    }
}

/// 정렬(alignment) 선택용 가중치. 최종 점수가 아니라 여러 가능한 글자 배치 중 무엇을 고를지 정한다.
private enum AlignmentWeight {
    static let boundary = 0.8
    static let consecutive = 1.0
    static let gapOpen = 0.6
    static let gapExtend = 0.02
    static let leadingPerCharacter = 0.02
    static let leadingCap = 0.3
}

// MARK: - 글자 분류와 단어 경계

/// 단어 경계 판정용 글자 분류
private enum CharClass: UInt8 {
    case separator, upper, lower, caseless, digit

    var isWord: Bool { self != .separator }

    /// 정규화해도 바뀌지 않고 스칼라 하나가 곧 글자 하나인 문자(CR 을 뺀 ASCII, 한글 음절, 호환 자모)의 분류. 그 외는 nil.
    static func simple(_ value: UInt32) -> CharClass? {
        switch value {
        case 0x41...0x5A: .upper
        case 0x61...0x7A: .lower
        case 0x30...0x39: .digit
        case 0x0D: nil // CR 은 뒤의 LF 와 묶여 한 글자가 될 수 있다
        case 0x00..<0x80: .separator
        case 0xAC00...0xD7A3, 0x3131...0x318E: .caseless
        default: nil
        }
    }

    init(_ character: Character) {
        if character.isNumber {
            self = .digit
        } else if character.isLetter {
            self = character.isUppercase ? .upper : (character.isLowercase ? .lower : .caseless)
        } else {
            self = .separator
        }
    }
}

/// 글자 분류를 차례로 받아 각 위치가 단어 시작인지 표시한다.
private struct BoundaryBuilder {
    private(set) var flags: [Bool] = []
    private var previous: CharClass?
    private var beforePrevious: CharClass?

    init(capacity: Int) {
        flags.reserveCapacity(capacity)
    }

    mutating func append(_ current: CharClass) {
        var isBoundary = false
        if current.isWord {
            if let previous, previous.isWord {
                isBoundary = (previous == .lower && current == .upper)
                    || (previous == .digit) != (current == .digit)
                    || (previous == .caseless) != (current == .caseless)
            } else {
                isBoundary = true
            }
        }
        // 연속 대문자 다음 소문자: "HTTPServer" 의 S 가 단어 시작
        if current == .lower, previous == .upper, beforePrevious == .upper {
            flags[flags.count - 1] = true
        }
        flags.append(isBoundary)
        beforePrevious = previous
        previous = current
    }
}

// MARK: - 부호화

/// 여러 스칼라로 된 글자(이모지 조합 등)에 붙이는 임시 코드. 유니코드 범위 밖이라 스칼라 값과 겹치지 않는다.
private enum UnitCode {
    static let clusterBase: UInt32 = 0x11_0000
    /// 질의에 없는 여러 스칼라 글자. 어떤 질의 글자와도 같지 않다.
    static let unmatched: UInt32 = .max
}

private func singleScalarValue(of character: Character) -> UInt32? {
    let scalars = character.unicodeScalars
    guard let first = scalars.first, scalars.index(after: scalars.startIndex) == scalars.endIndex else { return nil }
    return first.value
}

/// 한 번 정규화·부호화해 여러 대상에 재사용하는 질의
private struct PreparedQuery {
    /// 공백으로 나눈 토큰들
    let tokens: [[UInt32]]
    /// 토큰을 공백 하나로 이은 구절. 토큰이 하나면 그 토큰과 같다.
    let phrase: [UInt32]
    /// 질의에 나온 여러 스칼라 글자 → 임시 코드. 대상도 같은 표로 부호화한다.
    let clusterCodes: [Character: UInt32]

    init?(_ query: String) {
        var codes: [Character: UInt32] = [:]
        var tokens: [[UInt32]] = []
        for token in FuzzyMatcher.normalize(query).split(whereSeparator: \.isWhitespace) {
            var units: [UInt32] = []
            units.reserveCapacity(token.utf8.count)
            for character in token {
                if let value = singleScalarValue(of: character) {
                    units.append(value)
                } else if let code = codes[character] {
                    units.append(code)
                } else {
                    let code = UnitCode.clusterBase + UInt32(codes.count)
                    codes[character] = code
                    units.append(code)
                }
            }
            tokens.append(units)
        }
        guard let first = tokens.first else { return nil }
        self.tokens = tokens
        phrase = tokens.dropFirst().reduce(into: first) { joined, token in
            joined.append(0x20)
            joined.append(contentsOf: token)
        }
        clusterCodes = codes
    }

    func match(in target: String) -> MatchResult? {
        guard let encoded = EncodedTarget(target, clusterCodes: clusterCodes),
              phrase.count <= encoded.units.count,
              tokens.allSatisfy({ isSubsequence($0, of: encoded.units) })
        else { return nil }
        let view = TargetView(
            units: encoded.units,
            boundary: encoded.boundary ?? EncodedTarget.simpleBoundaries(of: target, count: encoded.units.count)
        )
        var best = view.match(phrase)
        if tokens.count > 1, let combined = combinedMatch(in: view), combined.score > (best?.score ?? -1) {
            best = combined
        }
        guard let best else { return nil }
        return MatchResult(kind: best.kind, score: best.score, ranges: encoded.rangesValid ? mergedRanges(best.positions) : [])
    }

    /// 토큰별로 따로 매칭: 모두 매칭돼야 하고, kind 는 가장 약한 것, 점수는 평균(그 kind 의 띠 상한으로 자름), 위치는 합집합.
    private func combinedMatch(in view: TargetView) -> TokenMatch? {
        var kind = MatchKind.exact
        var total = 0.0
        var positions: [Int] = []
        for token in tokens {
            guard let match = view.match(token) else { return nil }
            kind = min(kind, match.kind)
            total += match.score
            positions.append(contentsOf: match.positions)
        }
        return TokenMatch(kind: kind, score: min(total / Double(tokens.count), kind.scoreCeiling), positions: positions)
    }
}

/// 정규화·부호화된 대상 문자열
private struct EncodedTarget {
    let units: [UInt32]
    /// 느린 경로에서 미리 계산한 단어 경계. 빠른 경로는 부분 수열 검사를 통과한 뒤에 계산하므로 nil.
    let boundary: [Bool]?
    /// 정규화 전후 글자 수가 같아 위치를 원본 Character 오프셋으로 그대로 쓸 수 있는지
    let rangesValid: Bool

    init?(_ target: String, clusterCodes: [Character: UInt32]) {
        if let units = Self.simpleUnits(of: target) {
            guard !units.isEmpty else { return nil }
            self.units = units
            boundary = nil
            rangesValid = true
            return
        }
        let normalized = FuzzyMatcher.normalize(target)
        var units: [UInt32] = []
        units.reserveCapacity(normalized.utf8.count)
        for character in normalized {
            units.append(singleScalarValue(of: character) ?? clusterCodes[character] ?? UnitCode.unmatched)
        }
        guard !units.isEmpty else { return nil }
        // camelCase 는 소문자화 전 원본에서 판정한다. 글자 수가 다르면 원본 위치를 쓸 수 없으므로 정규화 결과로 판정한다.
        var original = BoundaryBuilder(capacity: units.count)
        for character in target {
            original.append(CharClass(character))
        }
        if original.flags.count == units.count {
            boundary = original.flags
            rangesValid = true
        } else {
            var folded = BoundaryBuilder(capacity: units.count)
            for character in normalized {
                folded.append(CharClass(character))
            }
            boundary = folded.flags
            rangesValid = false
        }
        self.units = units
    }

    /// ASCII·한글만으로 된 대상: 스칼라 하나가 글자 하나이고 정규화는 ASCII 소문자화뿐이다.
    static func simpleUnits(of target: String) -> [UInt32]? {
        var units: [UInt32] = []
        units.reserveCapacity(target.utf8.count)
        for scalar in target.unicodeScalars {
            guard let charClass = CharClass.simple(scalar.value) else { return nil }
            units.append(charClass == .upper ? scalar.value + 0x20 : scalar.value)
        }
        return units
    }

    static func simpleBoundaries(of target: String, count: Int) -> [Bool] {
        var builder = BoundaryBuilder(capacity: count)
        for scalar in target.unicodeScalars {
            builder.append(CharClass.simple(scalar.value) ?? .separator)
        }
        return builder.flags
    }
}

// MARK: - 토큰 매칭

private struct TokenMatch {
    var kind: MatchKind
    var score: Double
    /// 매칭된 대상 글자 위치 (오름차순)
    var positions: [Int]
}

private struct TargetView {
    let units: [UInt32]
    let boundary: [Bool]

    func match(_ query: [UInt32]) -> TokenMatch? {
        let queryCount = query.count
        let targetCount = units.count
        guard queryCount > 0, queryCount <= targetCount else { return nil }
        if units.starts(with: query) {
            if queryCount == targetCount {
                return TokenMatch(kind: .exact, score: 1, positions: Array(0..<targetCount))
            }
            let score = MatchKind.prefix.scoreFloor + 0.10 * Double(queryCount) / Double(targetCount)
            return TokenMatch(kind: .prefix, score: min(score, MatchKind.prefix.scoreCeiling), positions: Array(0..<queryCount))
        }
        guard isSubsequence(query, of: units) else { return nil }
        if let positions = alignment(of: query, boundaryOnly: true) {
            return TokenMatch(kind: .wordStart, score: wordStartScore(positions), positions: positions)
        }
        guard let positions = alignment(of: query, boundaryOnly: false) else { return nil }
        return TokenMatch(kind: .fuzzy, score: fuzzyScore(positions), positions: positions)
    }

    /// 가장 좋은 글자 배치 (동적 계획법, O(m·n)). 경계 일치와 연속 일치를 선호하고 틈과 늦은 시작을 피한다.
    /// boundaryOnly 면 각 연속 구간이 단어 경계에서 시작하는 배치만 허용한다 (약어 "vsc", 경계 부분 문자열 "stu", 섞인 "vscode").
    private func alignment(of query: [UInt32], boundaryOnly: Bool) -> [Int]? {
        let queryCount = query.count
        let targetCount = units.count
        let unreachable = -Double.infinity
        var previous = [Double](repeating: unreachable, count: targetCount)
        var current = [Double](repeating: unreachable, count: targetCount)
        // back[i * n + j]: 질의 i 번째 글자가 j 에 놓일 때 i-1 번째 글자의 위치
        var back = [Int32](repeating: -1, count: queryCount * targetCount)

        for j in 0...(targetCount - queryCount) where units[j] == query[0] && (!boundaryOnly || boundary[j]) {
            let leading = min(AlignmentWeight.leadingCap, AlignmentWeight.leadingPerCharacter * Double(j))
            previous[j] = (boundary[j] ? AlignmentWeight.boundary : 0) - leading
        }

        for i in 1..<queryCount {
            for j in 0..<targetCount {
                current[j] = unreachable
            }
            // runBest = max over k <= j-2 of previous[k] - gapExtend * (j - 2 - k)
            var runBest = unreachable
            var runIndex = -1
            for j in i...(targetCount - queryCount + i) {
                if j >= 2 {
                    runBest -= AlignmentWeight.gapExtend
                    if previous[j - 2] > runBest {
                        runBest = previous[j - 2]
                        runIndex = j - 2
                    }
                }
                guard units[j] == query[i] else { continue }
                var best = unreachable
                var from = -1
                if previous[j - 1] > unreachable {
                    best = previous[j - 1] + AlignmentWeight.consecutive
                    from = j - 1
                }
                if runIndex >= 0, !boundaryOnly || boundary[j], runBest - AlignmentWeight.gapOpen > best {
                    best = runBest - AlignmentWeight.gapOpen
                    from = runIndex
                }
                guard from >= 0 else { continue }
                current[j] = best + (boundary[j] ? AlignmentWeight.boundary : 0)
                back[i * targetCount + j] = Int32(from)
            }
            swap(&previous, &current)
        }

        var end = -1
        var endScore = unreachable
        for j in (queryCount - 1)..<targetCount where previous[j] > endScore {
            endScore = previous[j]
            end = j
        }
        guard end >= 0 else { return nil }
        var positions = [Int](repeating: 0, count: queryCount)
        positions[queryCount - 1] = end
        var i = queryCount - 1
        while i > 0 {
            positions[i - 1] = Int(back[i * targetCount + positions[i]])
            i -= 1
        }
        return positions
    }

    /// 단어 시작 매칭 점수: 대상 대비 질의 길이(짧은 대상 우선), 앞쪽 시작, 건너뛴 단어 수.
    private func wordStartScore(_ positions: [Int]) -> Double {
        let targetCount = Double(units.count)
        let coverage = Double(positions.count) / targetCount
        let lateness = Double(positions[0]) / targetCount
        let skipped = Double(skippedWordCount(positions))
        let quality = 0.45 * coverage + 0.35 * (1 - lateness) + 0.20 / (1 + skipped)
        return MatchKind.wordStart.score(quality: quality)
    }

    /// 퍼지 매칭 점수: 길이 비율, 연속 일치, 경계 일치가 더하고 늦은 시작과 틈이 뺀다.
    private func fuzzyScore(_ positions: [Int]) -> Double {
        let queryCount = positions.count
        var runs = 1
        var boundaryHits = boundary[positions[0]] ? 1 : 0
        for k in 1..<queryCount {
            if positions[k] != positions[k - 1] + 1 { runs += 1 }
            if boundary[positions[k]] { boundaryHits += 1 }
        }
        let targetCount = Double(units.count)
        let coverage = Double(queryCount) / targetCount
        let adjacency = queryCount > 1 ? Double(queryCount - runs) / Double(queryCount - 1) : 1
        let boundaryRatio = Double(boundaryHits) / Double(queryCount)
        let lateness = Double(positions[0]) / targetCount
        let spread = Double(positions[queryCount - 1] - positions[0] + 1 - queryCount) / targetCount
        let quality = 0.30 * coverage + 0.25 * adjacency + 0.20 * boundaryRatio + 0.15 * (1 - lateness) + 0.10 * (1 - spread)
        return MatchKind.fuzzy.score(quality: quality)
    }

    /// 첫 매칭과 마지막 매칭 사이에서 매칭되지 않은 단어 시작의 수
    private func skippedWordCount(_ positions: [Int]) -> Int {
        var skipped = 0
        var next = 0
        for index in positions[0]...positions[positions.count - 1] {
            if positions[next] == index {
                next += 1
            } else if boundary[index] {
                skipped += 1
            }
        }
        return skipped
    }
}

private func isSubsequence(_ query: [UInt32], of units: [UInt32]) -> Bool {
    guard !query.isEmpty else { return true }
    var next = 0
    for unit in units where unit == query[next] {
        next += 1
        if next == query.count { return true }
    }
    return false
}

/// 위치 목록 → 정렬·병합된 범위
private func mergedRanges(_ positions: [Int]) -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    for position in positions.sorted() {
        if let last = ranges.last, position <= last.upperBound {
            if position == last.upperBound {
                ranges[ranges.count - 1] = last.lowerBound..<(position + 1)
            }
        } else {
            ranges.append(position..<(position + 1))
        }
    }
    return ranges
}
