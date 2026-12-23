import Foundation

// 작은 도구 시트(자르기·나누기·쪽 고르기·비율 자르기)에 사람이 입력하는 값의 해석과 규칙. 값 입력 → 값 출력.

// MARK: - 시각

/// 사람이 입력한 시각(영상 안의 위치·길이) ↔ 초.
public enum Timecode {
    /// 입력한 시각 → 초. 앞뒤 공백은 무시하고 대소문자를 가리지 않는다.
    /// - 수만: "90", "90.5" (초)
    /// - 콜론: "1:30", "1:30.25", "01:02:03", "1:02:03,250". 첫 칸 말고는 60 미만이어야 한다 ("1:60" 은 nil, "90:00" 은 90분).
    /// - 단위: "1m30s", "1h2m3s", "90s", "2m", "1.5m", "1h 2m", "1분 30초", "90초", "1시간". 단위는 시 → 분 → 초 순서로 한 번씩만.
    /// 음수, 빈 문자열, 단위 없는 꼬리("1m 30"), 알 수 없는 단위 → nil. 0 은 받는다 (처음부터).
    public static func parse(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
        if trimmed.contains(":") { return Subtitles.parseTimestamp(trimmed) }
        if let plain = plainNumber(trimmed) { return plain }
        return unitForm(trimmed)
    }

    /// 표시·기본값용: 0.1 초로 반올림하고 끝의 ".0" 은 뺀다. 한 시간이 넘으면 "h:mm:ss".
    /// 83.5 → "1:23.5", 3723 → "1:02:03", 5 → "0:05", 59.999 → "1:00". 음수·NaN → "0:00".
    public static func display(_ seconds: Double) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        let tenths = Int(min(clamped * 10, 9e15).rounded())
        let hours = tenths / 36_000
        let minutes = (tenths / 600) % 60
        let secs = (tenths / 10) % 60
        let tenth = tenths % 10
        let fraction = tenth > 0 ? ".\(tenth)" : ""
        if hours > 0 {
            return "\(hours):\(twoDigits(minutes)):\(twoDigits(secs))\(fraction)"
        }
        return "\(minutes):\(twoDigits(secs))\(fraction)"
    }

    /// ffmpeg 인자용 "HH:MM:SS.mmm" (3723.5 → "01:02:03.500"). 밀리초로 반올림, 음수 → 0.
    public static func ffmpeg(_ seconds: Double) -> String {
        Subtitles.timestamp(seconds, millisecondSeparator: ".")
    }

    // MARK: 내부

    private static func twoDigits(_ value: Int) -> String {
        value < 10 ? "0\(value)" : "\(value)"
    }

    /// 숫자와 점 하나만 ("90", "90.5", ".5")
    private static func plainNumber(_ text: String) -> Double? {
        guard text.allSatisfy({ isASCIIDigit($0) || $0 == "." }),
              text.contains(where: isASCIIDigit),
              text.filter({ $0 == "." }).count <= 1,
              let value = Double(text), value.isFinite
        else { return nil }
        return value
    }

    /// "1h 2m 3s", "1분 30초": (수, 단위) 의 나열. 단위는 큰 것부터 한 번씩.
    private static func unitForm(_ text: String) -> Double? {
        let characters = Array(text)
        var index = 0
        var total = 0.0
        var lastRank = Int.max
        var sawUnit = false

        func skipSpaces() {
            while index < characters.count, characters[index].isWhitespace { index += 1 }
        }

        while true {
            skipSpaces()
            guard index < characters.count else { break }
            let numberStart = index
            while index < characters.count, isASCIIDigit(characters[index]) || characters[index] == "." { index += 1 }
            guard index > numberStart, let value = plainNumber(String(characters[numberStart..<index])) else { return nil }
            skipSpaces()
            let unitStart = index
            while index < characters.count,
                  !isASCIIDigit(characters[index]), characters[index] != ".", !characters[index].isWhitespace {
                index += 1
            }
            guard let unit = timeUnits[String(characters[unitStart..<index])], unit.rank < lastRank else { return nil }
            lastRank = unit.rank
            total += value * unit.seconds
            sawUnit = true
        }
        guard sawUnit, total.isFinite else { return nil }
        return total
    }

    private static let timeUnits: [String: (seconds: Double, rank: Int)] = [
        "h": (3600, 3), "hr": (3600, 3), "hrs": (3600, 3), "hour": (3600, 3), "hours": (3600, 3), "시간": (3600, 3), "시": (3600, 3),
        "m": (60, 2), "min": (60, 2), "mins": (60, 2), "minute": (60, 2), "minutes": (60, 2), "분": (60, 2),
        "s": (1, 1), "sec": (1, 1), "secs": (1, 1), "second": (1, 1), "seconds": (1, 1), "초": (1, 1),
    ]
}

// MARK: - 시간 구간

public enum TimeRangeError: Error, Sendable, Equatable {
    /// 잘라 낸 뒤 시작이 끝보다 앞이 아니다
    case startNotBeforeEnd
    /// 시작이 전체 길이 이상이다
    case startBeyondDuration
}

/// 영상·음성 자르기 구간 규칙
public enum TimeRangeRule {
    /// 요청한 [start, end] 를 [0, duration] 안으로 맞춘다: end 가 nil 이거나 duration 보다 크면 duration, start 가 음수면 0.
    /// start >= duration 이면 `.startBeyondDuration`, 맞춘 뒤 start >= end 면 `.startNotBeforeEnd`. 무한·NaN 시작은 0 으로 본다.
    public static func clamp(start: Double, end: Double?, duration: Double) -> Result<(start: Double, end: Double), TimeRangeError> {
        let lower = start.isFinite ? max(0, start) : 0
        var upper = end ?? duration
        if upper.isNaN || upper > duration { upper = duration }
        guard lower < duration else { return .failure(.startBeyondDuration) }
        guard lower < upper else { return .failure(.startNotBeforeEnd) }
        return .success((start: lower, end: upper))
    }
}

// MARK: - 쪽 범위

public enum PageRangeError: Error, Sendable, Equatable {
    /// 아무것도 입력하지 않았다
    case empty
    /// 읽을 수 없거나 거꾸로 된 범위. 값은 그 조각 (소문자로 바꾸고 "~" "–" ".." 를 "-" 로 맞춘 뒤의 모양)
    case invalid(String)
    /// 0 쪽 또는 전체 쪽 수를 넘는 쪽 (1부터 센 번호)
    case outOfRange(Int)
}

/// PDF 쪽 범위 입력 ("1-3, 5, 7-"). 사람에게는 1부터, 코드에는 0부터 센 번호.
public enum PageRanges {
    /// "1-3, 5, 7-" → 0부터 센 쪽 번호, 입력한 순서대로, 겹치면 처음 것만 남긴다.
    /// - 형식: "n", "a-b" (a<=b, "a~b", "a–b"(en dash), "a—b", "a..b" 도 같음), "-b" (1…b), "a-" (a…끝), "끝"/"last"/"end" 는 마지막 쪽 ("3-끝").
    /// - 나눔: 쉼표, 공백, 세미콜론. 범위 기호 둘레의 공백("1 - 3")은 범위의 일부로 본다.
    /// - 0 쪽이나 쪽 수를 넘으면 `.outOfRange(그 번호)`, a>b 이거나 읽을 수 없는 조각은 `.invalid(조각)`, 아무것도 없으면 `.empty`.
    public static func parse(_ text: String, pageCount: Int) -> Result<[Int], PageRangeError> {
        let tokens = tokenize(text)
        guard !tokens.isEmpty else { return .failure(.empty) }

        var result: [Int] = []
        var seen = Set<Int>()
        for token in tokens {
            let pages: ClosedRange<Int>
            switch pageRange(token, pageCount: pageCount) {
            case .success(let range): pages = range
            case .failure(let error): return .failure(error)
            }
            for page in pages where seen.insert(page - 1).inserted {
                result.append(page - 1)
            }
        }
        return .success(result)
    }

    /// 0부터 센 번호 → 1부터 센 짧은 글: [0,1,2,4] → "1-3, 5". 먼저 정렬하고 겹침·음수는 뺀다. 빈 입력 → "".
    public static func describe(_ indices: [Int]) -> String {
        let sorted = Array(Set(indices.filter { $0 >= 0 })).sorted()
        var parts: [String] = []
        var runStart: Int?
        var previous = 0
        for index in sorted {
            if runStart != nil, index == previous + 1 {
                previous = index
                continue
            }
            if let start = runStart { parts.append(runText(start, previous)) }
            runStart = index
            previous = index
        }
        if let start = runStart { parts.append(runText(start, previous)) }
        return parts.joined(separator: ", ")
    }

    /// 여집합 ("쪽 지우기" 용): 0..<pageCount 중 `indices` 에 없는 번호, 오름차순.
    public static func complement(of indices: [Int], pageCount: Int) -> [Int] {
        let removed = Set(indices)
        return (0..<max(0, pageCount)).filter { !removed.contains($0) }
    }

    // MARK: 내부

    private static func runText(_ start: Int, _ end: Int) -> String {
        start == end ? "\(start + 1)" : "\(start + 1)-\(end + 1)"
    }

    /// 나눔 기호로 자르되, 범위 기호 둘레의 공백은 붙여 "1 - 3" 을 한 조각으로 만든다
    private static func tokenize(_ text: String) -> [String] {
        var normalized = text.lowercased()
        for dash in ["..", "~", "–", "—", "‥"] {
            normalized = normalized.replacingOccurrences(of: dash, with: "-")
        }
        // "1 - 3", "3- 5", "-  4" → 공백 제거
        var compact = ""
        let characters = Array(normalized)
        for (offset, character) in characters.enumerated() {
            if character.isWhitespace {
                let before = characters[..<offset].last { !$0.isWhitespace }
                let after = characters[(offset + 1)...].first { !$0.isWhitespace }
                if before == "-" || after == "-" { continue }
            }
            compact.append(character)
        }
        return compact
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "，" || $0.isWhitespace })
            .map(String.init)
    }

    private static func pageRange(_ token: String, pageCount: Int) -> Result<ClosedRange<Int>, PageRangeError> {
        let parts = token.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        switch parts.count {
        case 1:
            guard let page = pageNumber(parts[0], pageCount: pageCount) else { return .failure(.invalid(token)) }
            guard page >= 1, page <= pageCount else { return .failure(.outOfRange(page)) }
            return .success(page...page)
        case 2:
            guard !(parts[0].isEmpty && parts[1].isEmpty) else { return .failure(.invalid(token)) }
            guard let first = parts[0].isEmpty ? 1 : pageNumber(parts[0], pageCount: pageCount),
                  let last = parts[1].isEmpty ? pageCount : pageNumber(parts[1], pageCount: pageCount)
            else { return .failure(.invalid(token)) }
            for page in [first, last] where page < 1 || page > pageCount {
                return .failure(.outOfRange(page))
            }
            guard first <= last else { return .failure(.invalid(token)) }
            return .success(first...last)
        default:
            return .failure(.invalid(token))
        }
    }

    /// "12" → 12, "끝"/"last"/"end" → pageCount. 그 밖은 nil.
    private static func pageNumber(_ text: String, pageCount: Int) -> Int? {
        if ["끝", "last", "end"].contains(text) { return pageCount }
        guard !text.isEmpty, text.count <= 9, text.allSatisfy(isASCIIDigit) else { return nil }
        return Int(text)
    }
}

// MARK: - 화면비

/// 가로:세로 비율. 사진 비율 자르기에 쓴다.
public struct AspectRatio: Sendable, Hashable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// 메뉴 순서의 기본 비율
    public static let presets: [AspectRatio] = [
        AspectRatio(width: 1, height: 1),
        AspectRatio(width: 4, height: 3),
        AspectRatio(width: 3, height: 2),
        AspectRatio(width: 16, height: 9),
        AspectRatio(width: 9, height: 16),
        AspectRatio(width: 4, height: 5),
    ]

    /// "16:9", "16x9", "16×9", "16/9", "1920x1080"(→ 16:9), "1.5"(→ 3:2), "2.39:1"(→ 239:100).
    /// 항상 약분한다. 소수가 있으면 두 변을 100 배 해 반올림한 뒤 약분한다. 수 하나면 "n:1".
    /// 0·음수·쓰레기·너무 큰 수 → nil.
    public static func parse(_ text: String) -> AspectRatio? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let separators: Set<Character> = [":", "x", "×", "/", "：", "∶", "*"]
        let parts = trimmed.split(omittingEmptySubsequences: false, whereSeparator: { separators.contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let sides: (String, String)
        switch parts.count {
        case 1: sides = (parts[0], "1")
        case 2: sides = (parts[0], parts[1])
        default: return nil
        }
        guard let first = side(sides.0), let second = side(sides.1) else { return nil }

        var width: Int
        var height: Int
        if first.isInteger, second.isInteger {
            width = Int(first.value)
            height = Int(second.value)
        } else {
            width = Int((first.value * 100).rounded())
            height = Int((second.value * 100).rounded())
        }
        guard width > 0, height > 0 else { return nil }
        let divisor = greatestCommonDivisor(width, height)
        width /= divisor
        height /= divisor
        return AspectRatio(width: width, height: height)
    }

    /// "16:9"
    public var label: String { "\(width):\(height)" }

    /// width×height 이미지 안에서 이 비율로 가장 크게, 가운데 맞춰 자를 사각형 (정수 픽셀).
    /// 이미지보다 커지지 않고 적어도 1×1 이다. 비율이 0 이하면 이미지 전체. 이미지 크기가 0 이하면 1 로 본다.
    public func centeredCrop(width imageWidth: Int, height imageHeight: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        let fullWidth = max(1, imageWidth)
        let fullHeight = max(1, imageHeight)
        guard width > 0, height > 0 else { return (0, 0, fullWidth, fullHeight) }

        let ratio = Double(width) / Double(height)
        var cropWidth: Int
        var cropHeight: Int
        if Double(fullWidth) / Double(fullHeight) >= ratio {
            // 이미지가 더 넓다: 높이를 다 쓰고 가로를 줄인다
            cropHeight = fullHeight
            cropWidth = Int((Double(fullHeight) * ratio).rounded())
        } else {
            cropWidth = fullWidth
            cropHeight = Int((Double(fullWidth) / ratio).rounded())
        }
        cropWidth = min(fullWidth, max(1, cropWidth))
        cropHeight = min(fullHeight, max(1, cropHeight))
        return ((fullWidth - cropWidth) / 2, (fullHeight - cropHeight) / 2, cropWidth, cropHeight)
    }

    // MARK: 내부

    /// 한 변: 숫자와 점 하나, 1e7 미만
    private static func side(_ text: String) -> (value: Double, isInteger: Bool)? {
        guard !text.isEmpty,
              text.allSatisfy({ isASCIIDigit($0) || $0 == "." }),
              text.contains(where: isASCIIDigit),
              text.filter({ $0 == "." }).count <= 1,
              let value = Double(text), value.isFinite, value > 0, value < 10_000_000
        else { return nil }
        return (value, !text.contains(".") && value == value.rounded())
    }

    private static func greatestCommonDivisor(_ a: Int, _ b: Int) -> Int {
        var (x, y) = (abs(a), abs(b))
        while y != 0 { (x, y) = (y, x % y) }
        return max(1, x)
    }
}

// MARK: - 나누기 계획

/// 영상·음성 나누기 구간 계산
public enum SegmentPlan {
    /// 구간 수 상한. 넘으면 계획을 세우지 않는다 ([]): 잘못 입력한 아주 짧은 길이로 수십만 개를 만들지 않기 위해.
    public static let maximumSegments = 10_000

    /// [0, total) 을 `length` 초씩 차례로 자른다. 마지막 조각은 짧아도 되지만, `minimumTail` (기본 1초) 보다 짧은 꼬리는 앞 조각에 붙인다.
    /// 조각이 하나뿐이면 짧아도 그대로 둔다. length <= 0, total <= 0, 무한·NaN, 상한 초과 → [].
    public static func bySegmentLength(_ length: Double, total: Double, minimumTail: Double = 1) -> [(start: Double, end: Double)] {
        guard length > 0, total > 0, length.isFinite, total.isFinite else { return [] }
        // 부동소수 오차로 생기는 아주 작은 꼬리 조각은 세지 않는다
        let exact = total / length
        guard exact <= Double(maximumSegments) + 1 else { return [] }
        let count = max(1, Int((exact - 1e-9).rounded(.up)))
        var segments: [(start: Double, end: Double)] = (0..<count).map { offset in
            (start: Double(offset) * length, end: min(Double(offset + 1) * length, total))
        }
        segments[segments.count - 1].end = total
        if segments.count >= 2, let tail = segments.last, tail.end - tail.start < max(minimumTail, 1e-9) {
            segments.removeLast()
            segments[segments.count - 1].end = total
        }
        guard segments.count <= maximumSegments else { return [] }
        return segments
    }

    /// `count` 개의 같은 길이로 자른다. count < 1, total <= 0, 상한 초과 → []. 마지막 끝은 정확히 total.
    public static func byCount(_ count: Int, total: Double) -> [(start: Double, end: Double)] {
        guard count >= 1, count <= maximumSegments, total > 0, total.isFinite else { return [] }
        let size = total / Double(count)
        return (0..<count).map { offset in
            (start: Double(offset) * size, end: offset == count - 1 ? total : Double(offset + 1) * size)
        }
    }
}

// MARK: - 공용

private func isASCIIDigit(_ character: Character) -> Bool {
    ("0"..."9").contains(character)
}
