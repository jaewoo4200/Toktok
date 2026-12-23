import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// `?` 도움말: 주제 목록, 키워드 목록(↩ 검색창에 넣기), 단축키 목록(↩ 설정), 기능 안내. 키워드·핫키는 가짜 목록을 넣는다.
@Suite("Help provider")
@MainActor
struct HelpProviderTests {
    private let owners = [
        HelpKeywordOwner(name: "웹 검색", providerID: "web", keywords: ["n", "google"]),
        HelpKeywordOwner(name: "터미널", providerID: "terminal", keywords: [">"]),
        HelpKeywordOwner(name: "클립보드", providerID: "clipboard", keywords: ["clip"]),
        HelpKeywordOwner(name: "도움말", providerID: "help", keywords: ["?"]),
    ]
    private let hotkeys = [
        HelpHotkey(keys: "⌥ 더블 탭", title: "런처 열기·닫기", section: .trigger),
        HelpHotkey(keys: "⌥⌘K", title: "워크플로 ‘메모’", section: .workflows),
    ]

    private func provider() -> HelpProvider {
        let owners = self.owners
        let hotkeys = self.hotkeys
        return HelpProvider(keywordOwners: { owners }, hotkeys: { hotkeys })
    }

    private func search(_ raw: String) async -> [SearchItem] {
        let provider = provider()
        return await provider.search(QueryParser.parse(raw, keywords: provider.keywords), limit: 50)
    }

    @Test func questionMarkIsASymbolKeyword() {
        let parsed = QueryParser.parse("?hotkeys", keywords: provider().keywords)
        #expect(parsed.keyword == "?")
        #expect(parsed.text == "hotkeys")
    }

    @Test func bareQuestionMarkListsTopicsThatFillTheField() async {
        let items = await search("?")
        #expect(items.map(\.id) == ["help:topic:keywords", "help:topic:hotkeys", "help:topic:feature"])
        #expect(items.first?.payload[LauncherViewModel.autocompletePayloadKey] == "?keywords")
        #expect(items.first?.payload[LauncherViewModel.invalidPayloadKey] == "1")
    }

    @Test func keywordsListsEveryRegisteredKeywordExceptHelp() async {
        let items = await search("?keywords")
        #expect(items.map(\.title) == ["google", "n", ">", "clip"])
        #expect(items.first?.subtitle?.hasPrefix("웹 검색") == true)
        // ↩ 는 키워드를 검색창에 넣는다: 글자 키워드는 뒤에 공백, 기호 키워드는 붙여 쓴다
        #expect(items.first?.payload[LauncherViewModel.autocompletePayloadKey] == "google ")
        #expect(items[2].payload[LauncherViewModel.autocompletePayloadKey] == ">")
        #expect(await search("?키워드").count == 4)
    }

    /// 기능 안내 줄은 그 기능의 설정이 있는 섹션을 연다: 북마크는 검색 페이지의 북마크 섹션 (리뷰 G 8)
    @Test func featureTopicsOpenTheSectionWhereTheirSettingsLive() async {
        let bookmarks = await search("?북마크")
        #expect(bookmarks.first?.payload[SettingsProvider.payloadKey] == SettingsSection.bookmarks.rawValue)
        #expect(SettingsSection.bookmarks.page == .search)
        for feature in HelpProvider.features where feature.providerIDs == ["bookmarks"] {
            #expect(feature.section == .bookmarks)
        }
    }

    @Test func hotkeysOpenTheirSettingsSection() async {
        let items = await search("?hotkeys")
        #expect(items.map(\.title) == ["⌥ 더블 탭  런처 열기·닫기", "⌥⌘K  워크플로 ‘메모’"])
        #expect(items.last?.payload[SettingsProvider.payloadKey] == SettingsSection.workflows.rawValue)
        #expect(ActionRegistry.makeDefault().defaultAction(for: items[0])?.id == "openSettings")
        #expect(await search("?단축키").count == 2)
    }

    @Test func featureNameShowsGuideAndMatchingKeywords() async {
        let clipboard = await search("?클립보드")
        #expect(clipboard.first?.title == "클립보드")
        #expect(clipboard.first?.subtitle?.contains("clip") == true, "그 기능의 지금 키워드를 보인다")
        #expect(clipboard.first?.payload[SettingsProvider.payloadKey] == SettingsSection.clipboard.rawValue)

        let calc = await search("?calc")
        #expect(calc.first?.title == "계산기")

        // 기능 이름이 아니어도 그 글자로 시작하는 키워드는 나온다
        let goo = await search("?goo")
        #expect(goo.map(\.title) == ["google"])
        #expect(await search("?zzzz").isEmpty)
    }

    @Test func launcherKeyTableCoversTheMainKeys() {
        let keys = HelpProvider.launcherKeys.map(\.keys)
        for key in ["↩", "⌘↩", "⌥↩", "⌃↩", "⌘L", "fn⌫"] {
            #expect(keys.contains(key), "\(key)")
        }
    }
}
