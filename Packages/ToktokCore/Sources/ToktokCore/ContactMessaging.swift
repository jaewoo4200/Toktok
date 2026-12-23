import Foundation

/// 연락처에서 메일·메시지 보내기 주소 (SPEC F-07 확장: `email 이름`, `im 이름`). 순수 함수.
public enum EmailCompose {
    /// 새 메일을 쓰는 곳
    public enum Composer: String, Codable, Sendable, CaseIterable {
        /// 기본 메일 앱 (`mailto:`)
        case mailApp
        /// Gmail 웹 작성 창
        case gmail

        public var displayName: String {
            switch self {
            case .mailApp: return "기본 메일 앱"
            case .gmail: return "Gmail 웹"
            }
        }
    }

    /// 메일 주소처럼 보이는지 (이름@도메인.끝, 공백 없음). 검사는 느슨하다: 보내기 전에 메일 앱이 다시 본다.
    public static func isAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace) else { return false }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        guard let dot = domain.lastIndex(of: "."), dot != domain.startIndex, domain.index(after: dot) != domain.endIndex else { return false }
        return true
    }

    /// 새 메일 주소. 받는 사람이 비면 nil.
    public static func urlString(to address: String, composer: Composer) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch composer {
        case .mailApp:
            guard let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: mailtoAllowed) else { return nil }
            return "mailto:" + encoded
        case .gmail:
            return URLQuery.string("https://mail.google.com/mail/", [("view", "cm"), ("fs", "1"), ("to", trimmed)])
        }
    }

    /// mailto 주소 부분에 그대로 둘 글자 (RFC 6068: @ 는 그대로, ? & # 와 공백 등은 인코딩)
    private static let mailtoAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "@.-_+!~*'()")
        return set
    }()
}

/// 메시지 앱(iMessage) 주소. 전화번호(정규화 번호)나 메일 주소로 대화를 연다.
public enum MessagesURL {
    public static func iMessage(_ target: String) -> String? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "imessage://" + encoded
    }

    public static func sms(_ target: String) -> String? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return "sms:" + encoded
    }

    private static let allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "@.-_+")
        return set
    }()
}

/// 주소를 여는 지도 (연락처 카드 주소 줄, SPEC F-07 확장). 순수 함수.
public enum MapsProvider: String, Codable, Sendable, CaseIterable {
    case apple
    case google
    case naver
    case kakao

    public var displayName: String {
        switch self {
        case .apple: return "Apple 지도"
        case .google: return "Google 지도"
        case .naver: return "네이버 지도"
        case .kakao: return "카카오맵"
        }
    }

    /// 주소 검색 URL. 빈 주소는 nil.
    public func urlString(for address: String) -> String? {
        let query = address.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        switch self {
        case .apple: return Self.withQuery("maps://", name: "q", value: query)
        case .google: return Self.withQuery("https://www.google.com/maps/search/", items: [("api", "1"), ("query", query)])
        case .kakao: return Self.withQuery("https://map.kakao.com/", name: "q", value: query)
        case .naver:
            guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))) else { return nil }
            return "https://map.naver.com/p/search/" + encoded
        }
    }

    private static func withQuery(_ base: String, name: String, value: String) -> String? {
        URLQuery.string(base, [(name, value)])
    }

    private static func withQuery(_ base: String, items: [(String, String)]) -> String? {
        URLQuery.string(base, items)
    }
}

/// 쿼리 문자열 만들기. `URLComponents.queryItems` 는 값의 `+` 를 그대로 두는데, 받는 쪽(Gmail·지도)은 `+` 를 공백으로 읽는다.
/// 그래서 값은 직접 인코딩한다: 영문·숫자와 `-._~@` 만 그대로, 나머지(`+ & = ; /` 공백 포함)는 퍼센트 인코딩.
enum URLQuery {
    static func string(_ base: String, _ items: [(String, String)]) -> String? {
        var components = URLComponents(string: base)
        components?.percentEncodedQueryItems = items.compactMap { name, value in
            value.addingPercentEncoding(withAllowedCharacters: allowed).map { URLQueryItem(name: name, value: $0) }
        }
        return components?.string
    }

    private static let allowed: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        set.insert(charactersIn: "-._~@")
        return set
    }()
}
