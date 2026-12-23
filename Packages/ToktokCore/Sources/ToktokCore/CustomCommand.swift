import Foundation

/// 사용자 정의 명령 (SPEC F-55): 키워드 → 스크립트. 설정 창에서 만들고 런처에서 `키워드 인자` 로 실행한다.
/// 스크립트 안의 `{query}` 는 인자로 바뀐다 (언어에 맞게 이스케이프). 셸 스크립트는 인자를 `$1` 로도 받는다.
public struct CustomCommand: Codable, Sendable, Hashable, Identifiable {
    public enum Language: String, Codable, Sendable, CaseIterable {
        case zsh
        case bash
        case appleScript

        public var displayName: String {
            switch self {
            case .zsh: return "zsh"
            case .bash: return "bash"
            case .appleScript: return "AppleScript"
            }
        }
    }

    /// 표준 출력을 어디로 보낼지
    public enum Output: String, Codable, Sendable, CaseIterable {
        case largeType
        case notification
        case clipboard
        case none

        public var displayName: String {
            switch self {
            case .largeType: return "큰 글자"
            case .notification: return "알림"
            case .clipboard: return "클립보드에 복사"
            case .none: return "보이지 않음"
            }
        }
    }

    public var id: UUID
    /// 런처 키워드 (소문자, 공백 없음)
    public var keyword: String
    /// 결과 줄 제목 (비면 키워드)
    public var title: String
    public var language: Language
    public var script: String
    public var output: Output
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        keyword: String,
        title: String = "",
        language: Language = .zsh,
        script: String = "",
        output: Output = .largeType,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.keyword = keyword
        self.title = title
        self.language = language
        self.script = script
        self.output = output
        self.isEnabled = isEnabled
    }

    /// 키워드로 쓸 수 있는 형태 (앞뒤 공백 제거, 소문자). 공백이 들었거나 비면 nil.
    public static func normalizedKeyword(_ raw: String) -> String? {
        let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty, !keyword.contains(where: \.isWhitespace) else { return nil }
        return keyword
    }

    /// 키워드로 쓸 수 없는 이유 (쓸 수 있으면 nil). 비었거나 띄어 쓴 것, 파일 검색 예약어(`QueryParser.reservedKeywords`: open·find·in …),
    /// `'` 로 시작하는 것(이름 부분 일치 접두), 글자·숫자 없는 기호(`>`·`=` 같은 기호 키워드 규칙과 겹친다)는 런처에서 닿지 못한다.
    public static func keywordIssue(_ raw: String) -> String? {
        guard let keyword = normalizedKeyword(raw) else { return "키워드는 비우거나 띄어 쓸 수 없습니다" }
        if QueryParser.reservedKeywords.contains(keyword) { return "‘\(keyword)’ 는 파일 검색 예약어라 쓸 수 없습니다" }
        if keyword.hasPrefix("'") { return "‘ 로 시작하는 키워드는 이름 부분 일치 검색이 됩니다" }
        if keyword.contains("`") { return "키워드에 ` 를 쓸 수 없습니다" }
        if QueryParser.isSymbolKeyword(keyword) { return "글자나 숫자가 하나는 있어야 합니다" }
        return nil
    }

    /// 런처에 등록할 키워드 (`keywordIssue` 가 없을 때만)
    public static func usableKeyword(_ raw: String) -> String? {
        keywordIssue(raw) == nil ? normalizedKeyword(raw) : nil
    }

    /// 새 명령의 기본 키워드: 아직 쓰이지 않은 가장 작은 `cmdN`
    public static func defaultKeyword(existing: [CustomCommand]) -> String {
        let taken = Set(existing.compactMap { normalizedKeyword($0.keyword) })
        var number = existing.count + 1
        while taken.contains("cmd\(number)") { number += 1 }
        return "cmd\(number)"
    }

    /// 보이는 제목
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? keyword : trimmed
    }

    /// `{query}` 를 인자로 바꾼 스크립트 본문.
    /// - 셸: 큰따옴표 안에 쓰는 것을 전제로 `\ " $ \`` 를 이스케이프한다 (`echo "{query}"`). 따옴표 없이 쓰면 낱말이 나뉠 수 있다.
    /// - AppleScript: 문자열 리터럴 안에 쓰는 것을 전제로 `\ "` 를 이스케이프한다 (`display dialog "{query}"`).
    public func scriptBody(query: String) -> String {
        script.replacingOccurrences(of: Self.placeholder, with: Self.escape(query, for: language))
    }

    public static let placeholder = "{query}"

    static func escape(_ text: String, for language: Language) -> String {
        let specials: Set<Character> = language == .appleScript ? ["\\", "\""] : ["\\", "\"", "$", "`"]
        var result = ""
        for character in text {
            if specials.contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    /// 클립보드에 넣을 출력: 앞뒤 공백·줄바꿈만 떼고 자르지 않는다
    public static func clipboardText(_ stdout: String) -> String {
        stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 큰 글자·알림에 보일 출력: 끝의 줄바꿈·공백을 떼고, 아주 길면 앞부분만 (`limit` 글자).
    public static func outputText(_ stdout: String, limit: Int = 4000) -> String {
        let trimmed = stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }

    /// 겹치는 키워드 (켜진 명령끼리). 설정 창 경고용.
    public static func duplicateKeywords(in commands: [CustomCommand]) -> Set<String> {
        var seen = Set<String>()
        var duplicates = Set<String>()
        for command in commands where command.isEnabled {
            guard let keyword = usableKeyword(command.keyword) else { continue }
            if !seen.insert(keyword).inserted { duplicates.insert(keyword) }
        }
        return duplicates
    }
}
