import Foundation
import ToktokCore

/// 1Password 항목의 payload 키
enum OnePasswordPayload {
    /// 1Password 앱에서 여는 주소 (`onepassword://view-item/…`)
    static let appURL = "onePasswordURL"
    /// 웹사이트 주소 (있을 때만)
    static let website = "onePasswordWebsite"
    /// "목록 다시 읽기" 줄
    static let refresh = "onePasswordRefresh"
}

/// `1p 이름` → 1Password 항목 (Alfred 1Password 대응). `op` 가 있고 로그인돼 있을 때만 목록이 나온다.
///
/// 계약:
/// - 키워드 모드에서만. 제목(낱말 시작 이상)·웹 주소 호스트로 찾는다 (`OnePasswordSearch`). 빈 인자는 제목 순 목록 + "다시 읽기" 줄.
/// - 웹사이트 항목 ↩ 브라우저, ⌘↩ 1Password 앱, ⌥↩ 주소 복사. 그 밖의 항목 ↩ 1Password 앱.
/// - `op` 가 없거나 로그인돼 있지 않으면 안내 줄 하나 (N-05). 비밀 값은 읽지 않는다.
/// - SearchItem.id = "1password:<항목 id>". kind .command.
@MainActor
final class OnePasswordProvider: SearchProvider, KeywordSearchProvider {
    let id = "onePassword"
    private let settings: IntegrationSettings
    private let store: OnePasswordStore

    init(settings: IntegrationSettings = .shared, store: OnePasswordStore = .shared) {
        self.settings = settings
        self.store = store
    }

    var keywords: Set<String> { settings.onePasswordKeywords }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword, keywords.contains(keyword) else { return [] }
        await store.load()
        if Task.isCancelled { return [] }
        if case .failed(let error) = store.state { return [hintItem(for: error)] }
        let matches = OnePasswordSearch.matches(query.text, in: store.items, limit: limit)
        var items = matches.map(item(for:))
        if query.text.isEmpty {
            items.append(SearchItem(
                id: "1password:refresh",
                title: "1Password 목록 다시 읽기",
                subtitle: store.refreshError.map { "지금 \(store.items.count)개 항목 · 다시 읽기 실패: \($0.errorDescription ?? "")" }
                    ?? "지금 \(store.items.count)개 항목 · 10분마다 새로 읽습니다",
                kind: .command,
                icon: .systemSymbol("arrow.clockwise"),
                payload: [OnePasswordPayload.refresh: "1", ActionRegistry.defaultActionPayloadKey: RefreshOnePasswordAction.actionID],
                kindPriority: 100
            ))
        } else if items.isEmpty {
            items.append(SearchItem(
                id: "1password:none",
                title: "맞는 1Password 항목이 없습니다",
                subtitle: "제목이나 웹 주소의 낱말 첫 글자부터 쳐 보세요",
                kind: .command,
                icon: .systemSymbol("magnifyingglass"),
                payload: HintPayload.payload("맞는 1Password 항목이 없습니다"),
                kindPriority: 100
            ))
        }
        return items
    }

    private func item(for entry: OnePasswordItem) -> SearchItem {
        var payload: [String: String] = [OnePasswordPayload.appURL: entry.appURLString(accountID: store.accountID)]
        if let website = entry.websiteURL {
            payload[OnePasswordPayload.website] = website
            // ⌥↩ 주소 복사 (웹 검색의 CopyURLAction 이 payload["url"] 을 본다)
            payload["url"] = website
            payload[ActionRegistry.defaultActionPayloadKey] = OpenOnePasswordWebsiteAction.actionID
        } else {
            payload[ActionRegistry.defaultActionPayloadKey] = OpenInOnePasswordAction.actionID
        }
        let detail = [entry.categoryName, entry.vaultName, entry.websiteHost ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        return SearchItem(
            id: "1password:" + entry.id,
            title: entry.title,
            subtitle: detail,
            kind: .command,
            icon: .systemSymbol(Self.symbol(for: entry.category)),
            payload: payload,
            kindPriority: 100
        )
    }

    private func hintItem(for error: OnePasswordError) -> SearchItem {
        let detail: String
        switch error {
        case .notInstalled: detail = "Homebrew 로 설치하세요: brew install 1password-cli · 설정 › 기능 › 연동 기능에 안내가 있습니다"
        case .notSignedIn: detail = "1Password 앱 설정 › 개발자 › ‘1Password CLI 와 연동’ 을 켜세요 (터미널의 op signin 세션은 톡톡에 넘어오지 않습니다)"
        default: detail = "잠시 뒤 다시 시도하세요"
        }
        return SearchItem(
            id: "1password:hint",
            title: error.errorDescription ?? "1Password 를 쓸 수 없습니다",
            subtitle: detail,
            kind: .command,
            icon: .systemSymbol("lock.trianglebadge.exclamationmark"),
            payload: HintPayload.payload(detail),
            kindPriority: 100
        )
    }

    static func symbol(for category: String) -> String {
        switch category {
        case "LOGIN", "PASSWORD": return "key.fill"
        case "SECURE_NOTE": return "note.text"
        case "CREDIT_CARD", "BANK_ACCOUNT": return "creditcard.fill"
        case "WIRELESS_ROUTER": return "wifi"
        case "IDENTITY", "PASSPORT", "DRIVER_LICENSE": return "person.text.rectangle"
        case "SSH_KEY", "API_CREDENTIAL": return "key.horizontal.fill"
        case "DOCUMENT": return "doc.fill"
        default: return "lock.fill"
        }
    }
}
