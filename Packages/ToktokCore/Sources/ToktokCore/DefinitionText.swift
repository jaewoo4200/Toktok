import Foundation

/// 사전 정의문 요약 (DCSCopyTextDefinition 이 돌려주는 한 덩어리 글을 미리보기 줄로 나눈다).
public struct DefinitionSummary: Sendable, Equatable {
    /// 첫 뜻 번호 앞부분: 표제어, 발음, 품사 (예: "apple ap·ple | ˈap(ə)l | noun")
    public var head: String
    /// 번호 붙은 뜻들 (번호 제외). 번호가 없는 정의문이면 빈 배열이고 전체가 head 에 들어간다.
    public var senses: [String]

    public init(head: String, senses: [String]) {
        self.head = head
        self.senses = senses
    }
}

/// 규칙:
/// - 공백 덩어리(줄바꿈 포함)는 공백 하나로 줄인다.
/// - 영어 사전의 부록 표시(PHRASES, PHRASAL VERBS, DERIVATIVES, ORIGIN, USAGE) 뒤는 버린다.
/// - 뜻 번호는 공백 뒤에 오는 1~2자리 숫자 + 공백 (`1 the round…`), 또는 `「1」`, `1.` 꼴. 1, 2, 3… 순서로 이어질 때만 번호로 본다
///   (품사가 바뀌어 1 부터 다시 시작하는 것도 받는다). 그래서 본문 속 숫자("1754:")는 번호로 오해하지 않는다.
public enum DefinitionText {
    public static func summarize(_ definition: String) -> DefinitionSummary {
        var body = collapseWhitespace(definition)
        for marker in sectionMarkers {
            if let range = body.range(of: " \(marker) ") ?? body.range(of: " \(marker)", options: .anchored.union(.backwards)) {
                body = String(body[..<range.lowerBound])
            }
        }
        body = body.trimmingCharacters(in: .whitespaces)

        let marks = senseMarks(in: body)
        guard let first = marks.first else { return DefinitionSummary(head: body, senses: []) }
        let head = String(body[..<first.start]).trimmingCharacters(in: .whitespaces)
        var senses: [String] = []
        for (index, mark) in marks.enumerated() {
            let end = index + 1 < marks.count ? marks[index + 1].start : body.endIndex
            let sense = String(body[mark.contentStart..<end]).trimmingCharacters(in: .whitespaces)
            if !sense.isEmpty { senses.append(sense) }
        }
        return DefinitionSummary(head: head, senses: senses)
    }

    public static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - 내부

    private static let sectionMarkers = ["PHRASAL VERBS", "PHRASES", "DERIVATIVES", "ORIGIN", "USAGE"]

    private struct SenseMark {
        var start: String.Index
        var contentStart: String.Index
    }

    /// 뜻 번호 자리들. 번호는 공백 뒤에서만 찾고, 기대 번호(직전 + 1) 또는 1 일 때만 받는다.
    private static func senseMarks(in body: String) -> [SenseMark] {
        var marks: [SenseMark] = []
        var expected = 1
        var index = body.startIndex
        while index < body.endIndex {
            let atBoundary = index == body.startIndex || body[body.index(before: index)] == " "
            if atBoundary, let (number, contentStart) = senseNumber(in: body, at: index),
               number == expected || (number == 1 && !marks.isEmpty) {
                marks.append(SenseMark(start: index, contentStart: contentStart))
                expected = number + 1
                index = contentStart
                continue
            }
            index = body.index(after: index)
        }
        return marks
    }

    /// `index` 에서 시작하는 뜻 번호를 읽는다: `「12」`, `12.`, `12)` 또는 `12` 뒤에 공백. 번호와 내용 시작 위치.
    private static func senseNumber(in body: String, at index: String.Index) -> (Int, String.Index)? {
        var cursor = index
        let bracketed = body[cursor] == "「"
        if bracketed { cursor = body.index(after: cursor) }
        var digits = ""
        while cursor < body.endIndex, body[cursor].isASCII, body[cursor].isNumber, digits.count < 3 {
            digits.append(body[cursor])
            cursor = body.index(after: cursor)
        }
        guard (1...2).contains(digits.count), let number = Int(digits), number > 0 else { return nil }
        if bracketed {
            guard cursor < body.endIndex, body[cursor] == "」" else { return nil }
            cursor = body.index(after: cursor)
        } else if cursor < body.endIndex, body[cursor] == "." || body[cursor] == ")" {
            cursor = body.index(after: cursor)
        }
        // 번호 뒤에는 공백이 와야 한다 (「1」 은 바로 붙어도 된다)
        if cursor < body.endIndex, body[cursor] == " " {
            cursor = body.index(after: cursor)
        } else if !bracketed {
            return nil
        }
        guard cursor < body.endIndex else { return nil }
        return (number, cursor)
    }
}
