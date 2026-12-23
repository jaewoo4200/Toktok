import Foundation

/// 텍스트 스니펫 하나 (Alfred Snippets 대응). 설정 창에서 편집하고 JSON 파일로 저장한다.
///
/// - `keyword`: 런처에서 이 스니펫을 바로 찾는 짧은 이름 (예: "addr", "sig"). 비어 있어도 된다 (`snip` 목록에서 이름으로 찾는다).
/// - `text`: 붙여넣을 내용. `{date}` 같은 자리 표시자는 붙여넣는 순간 `SnippetExpander` 가 바꾼다.
/// - `autoExpand`: 전역 자동 확장을 허용하는지 (Alfred 의 "Auto expansion allowed" 대응). 기본 true. 끄면 런처 검색으로만 쓴다.
/// - `collectionID`: 속한 모음(`SnippetCollection`)의 ID. nil 이면 모음 없음. 없는 모음을 가리키면 모음 없음으로 다룬다.
/// - `richText`: 서식 있는 내용 (RTF 바이트). nil 이면 평문(`text`)만. Core 는 RTF 를 해석하지 않는다 (앱 계층이 AppKit 으로 읽고 쓴다).
///   `text` 는 검색·미리보기·평문 붙여넣기용으로 늘 함께 둔다. JSON 에는 base64 로 들어간다.
///
/// 저장 형식 호환: 예전 snippets.json (`[{"id","keyword","name","text"}]`) 도 그대로 읽는다. 뒤에 더한 필드는 없으면 기본값이다.
/// 인코딩은 새 필드를 함께 쓴다 (예전 앱의 JSONDecoder 는 모르는 키를 무시한다).
public struct Snippet: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var keyword: String
    public var name: String
    public var text: String
    public var autoExpand: Bool
    public var collectionID: String?
    public var richText: Data?

    public init(
        id: String = UUID().uuidString,
        keyword: String,
        name: String,
        text: String,
        autoExpand: Bool = true,
        collectionID: String? = nil,
        richText: Data? = nil
    ) {
        self.id = id
        self.keyword = keyword
        self.name = name
        self.text = text
        self.autoExpand = autoExpand
        self.collectionID = collectionID
        self.richText = richText
    }

    private enum CodingKeys: String, CodingKey {
        case id, keyword, name, text, autoExpand, collectionID, richText
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        keyword = try container.decode(String.self, forKey: .keyword)
        name = try container.decode(String.self, forKey: .name)
        text = try container.decode(String.self, forKey: .text)
        autoExpand = try container.decodeIfPresent(Bool.self, forKey: .autoExpand) ?? true
        collectionID = try container.decodeIfPresent(String.self, forKey: .collectionID)
        richText = try container.decodeIfPresent(Data.self, forKey: .richText)
    }

    /// 비교용 키워드 (앞뒤 공백 제거, 소문자)
    public var normalizedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// 목록에 보일 제목: 이름 → 키워드 → 내용 첫 줄 순으로 비어 있지 않은 것
    public var displayTitle: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKeyword.isEmpty { return trimmedKeyword }
        return Self.preview(of: text, limit: 40)
    }

    /// 한 줄 미리보기: 줄바꿈을 " ⏎ " 로, 길면 말줄임
    public static func preview(of text: String, limit: Int = 80) -> String {
        let flattened = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ⏎ ")
        guard flattened.count > limit else { return flattened }
        return String(flattened.prefix(max(1, limit - 1))) + "…"
    }
}

/// 스니펫 자리 표시자 치환. 순수 함수 (시각, 시간대, 클립보드를 인자로 받는다).
///
/// 규칙:
/// - `{date}` → `yyyy-MM-dd`, `{time}` → `HH:mm`, `{datetime}` → `yyyy-MM-dd HH:mm`, `{clipboard}` → 클립보드 텍스트 (없으면 빈 문자열).
/// - `{date:형식}` / `{time:형식}` → 그 날짜 형식(DateFormatter 패턴, 한국어 로캘)으로. 예: `{date:yyyy.MM.dd (E)}` → "2026.10.21 (수)".
/// - 이름은 대소문자를 구별하지 않는다 (`{Date}` 도 된다). 모르는 자리 표시자와 닫히지 않은 `{` 는 그대로 둔다.
public enum SnippetExpander {
    /// 설정 창 안내에 보여줄 자리 표시자 목록
    public static let placeholders = ["{date}", "{time}", "{datetime}", "{clipboard}", "{date:yyyy.MM.dd}"]

    public static func expand(_ template: String, date: Date, clipboard: String?, timeZone: TimeZone = .current) -> String {
        guard template.contains("{") else { return template }
        var result = ""
        var index = template.startIndex
        while index < template.endIndex {
            let character = template[index]
            guard character == "{", let close = template[index...].firstIndex(of: "}") else {
                result.append(character)
                index = template.index(after: index)
                continue
            }
            let body = String(template[template.index(after: index)..<close])
            if let replacement = replacement(for: body, date: date, clipboard: clipboard, timeZone: timeZone) {
                result += replacement
                index = template.index(after: close)
            } else {
                result.append(character)
                index = template.index(after: index)
            }
        }
        return result
    }

    private static func replacement(for body: String, date: Date, clipboard: String?, timeZone: TimeZone) -> String? {
        let name: String
        let format: String?
        if let colon = body.firstIndex(of: ":") {
            name = body[..<colon].lowercased()
            format = String(body[body.index(after: colon)...])
        } else {
            name = body.lowercased()
            format = nil
        }
        switch (name, format) {
        case ("date", nil): return formatted(date, pattern: "yyyy-MM-dd", timeZone: timeZone)
        case ("time", nil): return formatted(date, pattern: "HH:mm", timeZone: timeZone)
        case ("datetime", nil): return formatted(date, pattern: "yyyy-MM-dd HH:mm", timeZone: timeZone)
        case ("clipboard", nil): return clipboard ?? ""
        case ("date", let pattern?), ("time", let pattern?), ("datetime", let pattern?):
            guard !pattern.isEmpty else { return nil }
            return formatted(date, pattern: pattern, timeZone: timeZone)
        default: return nil
        }
    }

    private static func formatted(_ date: Date, pattern: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
