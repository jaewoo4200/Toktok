import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 설정 "모양" 의 보이기 옵션(결과 줄 ⌘1~⌘9 표시, 메뉴 막대 아이콘과 처음 숨길 때 한 번 안내)과
/// 새 "큰 글자" 섹션의 자리(모양 페이지)·설정 검색 순서. 메뉴 막대 아이콘·창은 만들지 않는다 (메모리 UserDefaults).
@Suite("AppearanceOptions")
@MainActor
final class AppearanceOptionsTests {
    private var suites: [TestSupport.TestDefaults] = []

    deinit {
        for suite in suites { suite.cleanup() }
    }

    private func makeSuite() -> TestSupport.TestDefaults {
        let suite = TestSupport.makeDefaults("appearance-options")
        suites.append(suite)
        return suite
    }

    private func makeStore(suite: TestSupport.TestDefaults? = nil) -> SettingsStore {
        SettingsStore(defaults: (suite ?? makeSuite()).defaults)
    }

    // MARK: - 결과 줄 ⌘1~⌘9

    @Test func rowShortcutsAreShownByDefaultAndPersist() {
        let suite = makeSuite()
        let store = makeStore(suite: suite)
        #expect(store.showsRowShortcuts)
        store.showsRowShortcuts = false
        #expect(suite.defaults.object(forKey: "appearance.showsRowShortcuts") as? Bool == false)
        #expect(makeStore(suite: suite).showsRowShortcuts == false)
    }

    private func row(showsShortcutNumber: Bool? = nil) -> ResultRowView {
        let ranked = RankedSearchItem(
            item: SearchItem(id: "x:row", title: "보고서", kind: .file),
            score: 1,
            match: MatchResult(kind: .prefix, score: 1, ranges: [])
        )
        let text = LauncherTextPalette(tone: nil, shadow: false)
        guard let showsShortcutNumber else {
            return ResultRowView(ranked: ranked, index: 1, isSelected: false, text: text)
        }
        return ResultRowView(ranked: ranked, index: 1, isSelected: false, text: text, showsShortcutNumber: showsShortcutNumber)
    }

    @Test func rowShowsShortcutNumbersUnlessTurnedOff() {
        #expect(row().showsShortcutNumber, "기본은 예전처럼 보인다")
        #expect(row(showsShortcutNumber: false).showsShortcutNumber == false)
        #expect(row() != row(showsShortcutNumber: false), "Equatable 줄이라 설정이 바뀌면 다시 그린다")
    }

    // MARK: - 메뉴 막대 아이콘

    @Test func menuBarIconIsShownByDefaultAndPersists() {
        let suite = makeSuite()
        let store = makeStore(suite: suite)
        #expect(store.showsMenuBarIcon)
        #expect(store.menuBarIconNoticeShown == false)
        store.showsMenuBarIcon = false
        #expect(suite.defaults.object(forKey: "appearance.showsMenuBarIcon") as? Bool == false)
        #expect(makeStore(suite: suite).showsMenuBarIcon == false)
    }

    @Test(arguments: [
        (true, false, false),
        (true, true, false),
        (false, false, true),
        (false, true, false),
    ] as [(Bool, Bool, Bool)])
    func noticeOnlyWhenHidingForTheFirstTime(showsIcon: Bool, alreadyShown: Bool, presents: Bool) {
        #expect(MenuBarIconNotice.shouldPresent(showsIcon: showsIcon, alreadyShown: alreadyShown) == presents)
    }

    @Test func hidingTheIconShowsTheNoticeOnceEver() {
        let suite = makeSuite()
        let store = makeStore(suite: suite)
        #expect(MenuBarIconNotice.apply(showsIcon: false, to: store), "처음 숨기면 안내")
        #expect(store.showsMenuBarIcon == false)
        #expect(store.menuBarIconNoticeShown)
        #expect(!MenuBarIconNotice.apply(showsIcon: true, to: store), "다시 보이기는 안내 없음")
        #expect(store.showsMenuBarIcon)
        #expect(!MenuBarIconNotice.apply(showsIcon: false, to: store), "두 번째 숨기기는 안내 없음")
        // 다음 실행에서도 다시 묻지 않는다
        let reloaded = makeStore(suite: suite)
        #expect(reloaded.menuBarIconNoticeShown)
        #expect(!MenuBarIconNotice.apply(showsIcon: false, to: reloaded))
    }

    @Test func noticeNamesTheWaysBackToSettings() {
        #expect(MenuBarIconNotice.message.contains("settings"))
        #expect(MenuBarIconNotice.message.contains("⌘,"))
        #expect(MenuBarIconNotice.message.contains("다시 열어도"))
    }

    @Test func launcherSettingsQueryStillOpensTheSettingsWindow() async {
        // 아이콘을 숨겼을 때의 길: 런처에서 settings/설정 → 설정 창 항목 → 설정 열기 액션
        let provider = SettingsProvider()
        for query in ["settings", "설정"] {
            let items = await provider.search(ParsedQuery(raw: query, mode: .default, text: query), limit: 5)
            #expect(items.first?.id == "settings:", "\(query)")
            if let item = items.first {
                #expect(ActionRegistry.makeDefault().defaultAction(for: item)?.id == "openSettings")
            }
        }
    }

    // MARK: - 큰 글자 섹션의 자리와 검색

    @Test func largeTypeSectionLivesOnTheAppearancePage() {
        #expect(SettingsSection.largeType.page == .appearance)
        #expect(SettingsSection.largeType.title == "큰 글자")
        #expect(SettingsPage.appearance.sections == [.appearance, .largeType])
        #expect(SettingsPage.appearance.primarySection == .appearance, "모양 페이지를 대표하는 섹션은 그대로 모양")
        #expect(SettingsWindowController.destination(forHookTarget: "settings.largeType") == .section(.largeType))
    }

    @Test(arguments: ["큰 글자", "large type", "글꼴", "화면 채우기"])
    func launcherFindsTheLargeTypeSectionFirst(query: String) async {
        let items = await SettingsProvider().search(ParsedQuery(raw: query, mode: .default, text: query), limit: 20)
        #expect(items.first?.id == SettingsSection.largeType.itemID, "\(query)")
    }

    @Test func sidebarFindsTheLargeTypeSectionFirstAndTheToggleByItsSummary() {
        let results = SettingsSearch.results(for: "큰 글자")
        #expect(results.first?.section == .largeType)
        #expect(results.first?.page == .appearance)
        #expect(results.contains { $0.page == .features }, "켜기/끄기가 있는 기능 페이지도 요약 글로 나온다")
    }

    @Test(arguments: ["모양", "투명", "유리", "글자", "메뉴 막대 아이콘"])
    func appearanceWordsStillLeadToTheAppearanceSection(query: String) async {
        let items = await SettingsProvider().search(ParsedQuery(raw: query, mode: .default, text: query), limit: 20)
        #expect(items.first?.id == SettingsSection.appearance.itemID, "\(query)")
    }

    @Test func sidebarFindsDarkModeAndMenuBarOnTheAppearancePage() {
        #expect(SettingsSearch.results(for: "다크 모드").first?.page == .appearance)
        #expect(SettingsSearch.results(for: "메뉴 막대").first?.section == .appearance)
    }
}
