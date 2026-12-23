import Foundation

/// 1Password 항목 목록 (SPEC Alfred 1Password 대응, `1p 이름`). `op item list --format json` 의 출력을 읽는다.
/// 이 목록에는 비밀 값(암호·필드 값)이 들어 있지 않다. 여기서도 제목·분류·금고·웹 주소만 남기고 나머지(사용자 이름이 담긴
/// `additional_information` 등)는 읽지 않는다. 순수 함수.
public struct OnePasswordItem: Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var title: String
    /// `LOGIN`, `SECURE_NOTE` … 원문
    public var category: String
    public var vaultID: String
    public var vaultName: String
    /// 웹사이트 항목의 대표 주소 (http/https, 없으면 nil)
    public var websiteURL: String?

    public init(id: String, title: String, category: String, vaultID: String, vaultName: String, websiteURL: String? = nil) {
        self.id = id
        self.title = title
        self.category = category
        self.vaultID = vaultID
        self.vaultName = vaultName
        self.websiteURL = websiteURL
    }

    /// `op item list --format json` → 항목들. 배열이 아니면 nil, 필수 값(id·title·vault.id)이 없는 항목은 건너뛴다.
    public static func parseList(_ data: Data) -> [OnePasswordItem]? {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return nil }
        return array.compactMap { element in
            guard let object = element as? [String: Any],
                  let id = object["id"] as? String, !id.isEmpty,
                  let title = object["title"] as? String,
                  let vault = object["vault"] as? [String: Any],
                  let vaultID = vault["id"] as? String, !vaultID.isEmpty
            else { return nil }
            return OnePasswordItem(
                id: id,
                title: title,
                category: object["category"] as? String ?? "",
                vaultID: vaultID,
                vaultName: vault["name"] as? String ?? "",
                websiteURL: websiteURL(object["urls"])
            )
        }
    }

    /// 대표(primary) 주소, 없으면 첫 주소. 스킴이 없으면 https:// 를 붙이고, http/https 가 아니면 nil.
    static func websiteURL(_ value: Any?) -> String? {
        guard let urls = value as? [[String: Any]], !urls.isEmpty else { return nil }
        let primary = urls.first { ($0["primary"] as? Bool) == true } ?? urls[0]
        guard let raw = (primary["href"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let full = raw.contains("://") ? raw : "https://" + raw
        let lower = full.lowercased()
        guard lower.hasPrefix("https://") || lower.hasPrefix("http://") else { return nil }
        return full
    }

    /// 분류 이름 (한국어). 모르는 분류는 원문.
    public var categoryName: String {
        Self.categoryNames[category] ?? (category.isEmpty ? "항목" : category)
    }

    /// 웹 주소의 호스트 (www. 제외). 부제·검색용.
    public var websiteHost: String? {
        guard let websiteURL, let host = URL(string: websiteURL)?.host else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// 1Password 앱에서 이 항목을 여는 주소. 계정 UUID 를 알면 `a` 도 넣는다.
    public func appURLString(accountID: String?) -> String {
        var components = URLComponents()
        components.scheme = "onepassword"
        components.host = "view-item"
        components.path = "/"
        var query: [URLQueryItem] = []
        if let accountID, !accountID.isEmpty { query.append(URLQueryItem(name: "a", value: accountID)) }
        query += [URLQueryItem(name: "v", value: vaultID), URLQueryItem(name: "i", value: id)]
        components.queryItems = query
        return components.string ?? "onepassword://"
    }

    static let categoryNames: [String: String] = [
        "LOGIN": "로그인", "PASSWORD": "암호", "SECURE_NOTE": "보안 메모", "CREDIT_CARD": "신용카드", "IDENTITY": "신원",
        "API_CREDENTIAL": "API 자격 증명", "SSH_KEY": "SSH 키", "DOCUMENT": "문서", "SOFTWARE_LICENSE": "소프트웨어 라이선스",
        "DATABASE": "데이터베이스", "SERVER": "서버", "WIRELESS_ROUTER": "무선 라우터", "BANK_ACCOUNT": "은행 계좌",
        "MEMBERSHIP": "멤버십", "PASSPORT": "여권", "DRIVER_LICENSE": "운전면허증", "EMAIL_ACCOUNT": "이메일 계정",
        "REWARD_PROGRAM": "리워드 프로그램", "MEDICAL_RECORD": "의료 기록", "CRYPTO_WALLET": "암호화폐 지갑",
    ]
}

/// `op account list --format json` → 계정 UUID 들 (이메일 등 다른 값은 읽지 않는다)
public enum OnePasswordAccounts {
    public static func accountIDs(_ data: Data) -> [String] {
        guard let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return array.compactMap { $0["account_uuid"] as? String }.filter { !$0.isEmpty }
    }
}

/// `1p <글자>` 검색: 제목의 낱말 시작 이상, 그다음 웹 주소 호스트. 같은 점수면 제목 순.
public enum OnePasswordSearch {
    public static func matches(_ text: String, in items: [OnePasswordItem], limit: Int) -> [OnePasswordItem] {
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 0 else { return [] }
        guard !needle.isEmpty else {
            return Array(items.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }.prefix(limit))
        }
        var scored: [(item: OnePasswordItem, score: Double)] = []
        for item in items {
            let keys = [item.title] + (item.websiteHost.map { [$0] } ?? [])
            guard let match = FuzzyMatcher.bestMatch(needle, keys: keys), match.kind >= .wordStart else { continue }
            scored.append((item, match.score))
        }
        scored.sort { a, b in
            a.score != b.score ? a.score > b.score : a.item.title.localizedStandardCompare(b.item.title) == .orderedAscending
        }
        return Array(scored.prefix(limit).map(\.item))
    }
}
