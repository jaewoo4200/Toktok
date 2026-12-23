import Foundation

/// 웹 검색 키워드 정의 (SPEC F-09). 설정에 JSON 으로 저장되고 설정 창에서 편집한다. 기본 목록은 `WebSearchDefaults.swift`.
///
/// - `keywords`: 이 엔진을 부르는 키워드들 (소문자, 예: ["n", "na"]). QueryParser 키워드 집합에 등록된다.
/// - `urlTemplate`: `{query}` 또는 `%s` 자리에 검색어를 퍼센트 인코딩해 넣는다.
///   자리 표시자가 없으면 **사이트 바로가기**다: 검색어와 무관하게 템플릿 주소를 그대로 연다 (예: `https://xkcd.com/random/comic`).
/// - `isFallback`: 기본 Fallback 목록에 들어가는지. 설정에 저장된 Fallback 순서(`FallbackList`)가 없을 때(처음 실행, 이전 버전 설정)만 쓴다.
/// - `isEnabled`: 끄면 키워드와 Fallback 에서 빠지지만 목록에는 남는다 (기본 엔진을 지우지 않고 끄기).
/// - `spaceReplacement`: 검색어의 공백을 이 글자로 넣는다 (예: "+"). nil 이면 `%20`.
/// - `encodesQuery`: 검색어를 UTF-8 퍼센트 인코딩한다 (기본). 끄면 `/ ? & = # :` 같은 주소 구분 기호는 그대로 두고
///   주소에 쓸 수 없는 글자(공백·한글·`%` 등)만 인코딩한다 (검색어를 주소 경로로 쓰는 사이트용, 예: `github.com/{query}` 에 `owner/repo`).
/// - `iconPath`: 아이콘으로 쓸 이미지 파일. nil 이면 `symbol`.
///
/// 새 필드는 저장된 이전 JSON 에 없어도 기본값으로 읽는다 (`init(from:)`).
public struct WebSearchEngine: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var keywords: [String]
    public var title: String
    public var urlTemplate: String
    /// SF Symbol 이름 (아이콘). 비어 있으면 "globe".
    public var symbol: String
    public var isFallback: Bool
    public var isEnabled: Bool
    public var spaceReplacement: String?
    public var encodesQuery: Bool
    public var iconPath: String?

    public init(
        id: String,
        keywords: [String],
        title: String,
        urlTemplate: String,
        symbol: String = "globe",
        isFallback: Bool = false,
        isEnabled: Bool = true,
        spaceReplacement: String? = nil,
        encodesQuery: Bool = true,
        iconPath: String? = nil
    ) {
        self.id = id
        self.keywords = keywords
        self.title = title
        self.urlTemplate = urlTemplate
        self.symbol = symbol
        self.isFallback = isFallback
        self.isEnabled = isEnabled
        self.spaceReplacement = spaceReplacement
        self.encodesQuery = encodesQuery
        self.iconPath = iconPath
    }

    private enum CodingKeys: String, CodingKey {
        case id, keywords, title, urlTemplate, symbol, isFallback, isEnabled, spaceReplacement, encodesQuery, iconPath
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        keywords = try container.decode([String].self, forKey: .keywords)
        title = try container.decode(String.self, forKey: .title)
        urlTemplate = try container.decode(String.self, forKey: .urlTemplate)
        symbol = try container.decodeIfPresent(String.self, forKey: .symbol) ?? "globe"
        isFallback = try container.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        spaceReplacement = try container.decodeIfPresent(String.self, forKey: .spaceReplacement)
        encodesQuery = try container.decodeIfPresent(Bool.self, forKey: .encodesQuery) ?? true
        iconPath = try container.decodeIfPresent(String.self, forKey: .iconPath)
    }

    /// 정규화된 키워드 집합 (소문자, 공백 제거, 빈 값 제외)
    public var normalizedKeywords: [String] {
        var seen = Set<String>()
        return keywords.compactMap { keyword in
            let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty, !key.contains(where: \.isWhitespace), seen.insert(key).inserted else { return nil }
            return key
        }
    }

    /// 템플릿에 검색어 자리(`{query}`, `%s`)가 있는지. 없으면 사이트 바로가기.
    public var hasPlaceholder: Bool {
        Self.placeholders.contains { urlTemplate.contains($0) }
    }

    /// 검색 URL. 검색어가 비어 있으면 홈 URL. 사이트 바로가기는 검색어와 무관하게 템플릿 주소. 템플릿이 URL 이 아니면 nil.
    public func url(for query: String) -> URL? {
        guard hasPlaceholder else { return homeURL }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return homeURL }
        return Self.validURL(substituted(trimmed))
    }

    /// 키워드만 치고 Enter 했을 때 여는 주소. 검색 템플릿은 scheme + host 만 남긴다 (예: https://search.naver.com/).
    /// 사이트 바로가기는 템플릿 주소 그대로 (경로 포함).
    public var homeURL: URL? {
        guard hasPlaceholder else { return Self.validURL(urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard let components = URLComponents(string: Self.substitute(template: urlTemplate, query: "x")),
              let scheme = components.scheme, let host = components.host
        else { return nil }
        return URL(string: "\(scheme)://\(host)/")
    }

    /// 표시용 호스트 이름 (예: "search.naver.com")
    public var host: String? {
        URLComponents(string: Self.substitute(template: urlTemplate, query: "x"))?.host
    }

    /// 이 엔진의 인코딩 옵션으로 검색어를 넣은 템플릿
    public func substituted(_ query: String) -> String {
        Self.substitute(template: urlTemplate, query: query, spaceReplacement: spaceReplacement, encodesQuery: encodesQuery)
    }

    /// scheme 과 host 가 있는 문자열만 URL 로 인정한다 (최신 Foundation 은 "not a url" 도 URL 로 만들기 때문).
    private static func validURL(_ string: String) -> URL? {
        guard let components = URLComponents(string: string), components.scheme != nil, components.host != nil else { return nil }
        return components.url
    }

    private static let placeholders = ["{query}", "%s"]

    /// `{query}`/`%s` 를 인코딩한 검색어로 바꾼다. 자리 표시자가 없으면 템플릿을 그대로 돌려준다 (사이트 바로가기).
    /// - `spaceReplacement`: 공백 자리에 넣을 글자 (인코딩하지 않고 그대로 넣는다). nil 이면 `%20`.
    /// - `encodesQuery`: false 면 주소 구분 기호(`/ ? & = # :` 등)를 인코딩하지 않는다.
    public static func substitute(template: String, query: String, spaceReplacement: String? = nil, encodesQuery: Bool = true) -> String {
        var encoded = encodesQuery ? percentEncode(query) : relaxedEncode(query)
        if let spaceReplacement {
            encoded = encoded.replacingOccurrences(of: "%20", with: spaceReplacement)
        }
        var result = template
        for placeholder in placeholders where result.contains(placeholder) {
            result = result.replacingOccurrences(of: placeholder, with: encoded)
        }
        return result
    }

    /// RFC 3986 비예약 문자(영숫자, `-._~`)만 남기고 모두 퍼센트 인코딩한다. 공백은 %20. 한글은 UTF-8 바이트 단위.
    public static func percentEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    /// 비예약 문자와 주소 구분 기호(`! $ & ' ( ) * + , ; = : @ / ? #`)는 그대로 두고 나머지(공백, `%`, 한글 등)만 인코딩한다.
    public static func relaxedEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: relaxed) ?? s
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let relaxed = unreserved.union(CharacterSet(charactersIn: "!$&'()*+,;=:@/?#"))
}
