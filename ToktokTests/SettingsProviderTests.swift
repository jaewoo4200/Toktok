import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 톡톡 설정 검색 (SettingsProvider) 과 설정 열기 액션의 매핑
@Suite("SettingsProvider")
@MainActor
struct SettingsProviderTests {
    private let provider = SettingsProvider()

    private func search(_ text: String, mode: QueryMode = .default) async -> [SearchItem] {
        await provider.search(ParsedQuery(raw: text, mode: mode, text: text), limit: 20)
    }

    @Test(arguments: ["설정", "환경설정", "preferences", "Settings", "톡톡"])
    func genericQueriesReturnTheSettingsWindowItemFirst(query: String) async {
        let items = await search(query)
        #expect(items.first?.id == "settings:")
        #expect(items.first?.title == "톡톡 설정")
        #expect(items.first?.kind == .command)
        #expect(items.first?.icon == .systemSymbol("gearshape"))
        #expect(items.first?.payload[SettingsProvider.payloadKey] == "")
    }

    @Test func plainSettingsWordDoesNotFloodWithEverySection() async {
        let items = await search("설정")
        #expect(items.map(\.id) == ["settings:"], "섹션 항목은 '설정' 한 단어에 나오지 않는다")
    }

    @Test(arguments: [
        ("호출", SettingsSection.trigger),
        ("단축키", .trigger),
        ("검색 범위", .searchScope),
        ("모양", .appearance),
        ("투명", .appearance),
        ("유리", .appearance),
        ("ㅁㅇ", .appearance),
        ("시스템", .system),
        ("로그인", .system),
        ("연락처", .contacts),
        ("caffeinate", .caffeinate),
        ("웹 검색", .webSearch),
        ("통계", .statistics),
        ("클립보드", .clipboard),
        ("워크플로", .workflows),
        ("드래그 휠", .dragWheel),
        ("스니펫", .snippets),
        ("계산기", .features),
        // 설정 창에 보이는 항목 이름
        ("변환 도구", .dragWheel),
        ("pandoc", .dragWheel),
        ("ffmpeg", .dragWheel),
        ("imagemagick", .dragWheel),
        ("자동 확장", .snippets),
        ("접두 문자", .snippets),
        ("핫키", .workflows),
        ("브라우저 북마크", .bookmarks),
        ("hotkey", .trigger),
    ] as [(String, SettingsSection)])
    func sectionQueriesReturnThatSectionFirst(query: String, section: SettingsSection) async {
        let items = await search(query)
        #expect(items.first?.id == section.itemID, "\(query) → \(section)")
        #expect(items.first?.payload[SettingsProvider.payloadKey] == section.rawValue)
        #expect(items.first?.title == "톡톡 설정 › \(section.title)")
    }

    /// 런처에서 자주 치는 명령 키워드·앱 이름은 설정 줄을 끌어오지 않는다 (설정 창 사이드바에서만 찾는다)
    @Test(arguments: ["quit", "eject", "define", "safari", "chrome", "libreoffice", "미리보기", "미리"])
    func launcherCommandWordsAndAppNamesDoNotBringUpSettings(query: String) async {
        #expect(await search(query).isEmpty, "\(query)")
    }

    @Test func respondsOnlyInDefaultMode() async {
        #expect(await search("설정", mode: .files).isEmpty)
        #expect(await search("설정", mode: .keyword("caf")).isEmpty)
        #expect(await search("").isEmpty)
        #expect(await search("zzqqxx").isEmpty)
    }

    @Test func everySectionHasAnItemAndTheOpenActionHandlesIt() {
        let registry = ActionRegistry.makeDefault()
        let items = SettingsProvider.makeItems()
        #expect(items.count == SettingsSection.allCases.count + 1)
        for item in items {
            #expect(registry.defaultAction(for: item)?.id == "openSettings", "\(item.id)")
            // 다른 기능의 범용 액션(큰 글자 등)이 뒤에 붙을 수 있다. 설정 전용 액션은 열기 하나뿐이어야 한다.
            let ids = registry.actions(for: item).map(\.id)
            #expect(ids.first == "openSettings", "\(item.id)")
            #expect(ids.filter { $0.hasPrefix("openSettings") } == ["openSettings"], "\(item.id)")
        }
        // 설정 항목이 아닌 명령에는 적용되지 않는다
        let other = SearchItem(id: "caffeinate:on", title: "x", kind: .command, payload: ["caffeinate": "indefinite"])
        #expect(!OpenSettingsAction().canHandle(other))
    }
}
