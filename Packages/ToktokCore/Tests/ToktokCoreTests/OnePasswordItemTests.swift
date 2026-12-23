import Foundation
import Testing
@testable import ToktokCore

/// 1Password 목록 읽기 (비밀 값 없는 합성 픽스처), 앱 주소, 검색
@Suite("OnePasswordItem")
struct OnePasswordItemTests {
    // MARK: - 1Password

    private let itemsJSON = """
    [{"id":"i1","title":"GitHub","category":"LOGIN","vault":{"id":"v1","name":"개인"},
      "additional_information":"someone","urls":[{"label":"website","href":"github.com"},{"primary":true,"href":"https://www.github.com/login"}]},
     {"id":"i2","title":"와이파이","category":"WIRELESS_ROUTER","vault":{"id":"v1","name":"개인"}},
     {"id":"i3","title":"메모","category":"SECURE_NOTE","vault":{"id":"v2"},"urls":[{"href":"ftp://x"}]},
     {"title":"no id","vault":{"id":"v1"}}]
    """

    @Test func onePasswordParsesListWithoutSecrets() throws {
        let items = try #require(OnePasswordItem.parseList(Data(itemsJSON.utf8)))
        #expect(items.map(\.id) == ["i1", "i2", "i3"])
        #expect(items[0].websiteURL == "https://www.github.com/login")
        #expect(items[0].websiteHost == "github.com")
        #expect(items[0].categoryName == "로그인")
        #expect(items[1].websiteURL == nil)
        #expect(items[2].websiteURL == nil) // ftp 는 웹 주소가 아니다
        #expect(items[2].vaultName == "")
        #expect(OnePasswordItem.parseList(Data("{}".utf8)) == nil)
    }

    @Test func onePasswordAppURL() {
        let item = OnePasswordItem(id: "i1", title: "x", category: "LOGIN", vaultID: "v1", vaultName: "")
        #expect(item.appURLString(accountID: "A") == "onepassword://view-item/?a=A&v=v1&i=i1")
        #expect(item.appURLString(accountID: nil) == "onepassword://view-item/?v=v1&i=i1")
    }

    @Test func onePasswordAccountsAndSearch() throws {
        #expect(OnePasswordAccounts.accountIDs(Data(#"[{"account_uuid":"U1","email":"e"},{"url":"x"}]"#.utf8)) == ["U1"])
        #expect(OnePasswordAccounts.accountIDs(Data("nope".utf8)).isEmpty)
        let items = try #require(OnePasswordItem.parseList(Data(itemsJSON.utf8)))
        #expect(OnePasswordSearch.matches("git", in: items, limit: 5).map(\.id) == ["i1"])
        #expect(OnePasswordSearch.matches("와이", in: items, limit: 5).map(\.id) == ["i2"])
        #expect(OnePasswordSearch.matches("", in: items, limit: 2).count == 2)
        #expect(OnePasswordSearch.matches("zzz", in: items, limit: 5).isEmpty)
    }
}
