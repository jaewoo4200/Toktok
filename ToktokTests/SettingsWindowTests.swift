import AppKit
import SwiftUI
import Testing
import ToktokCore
@testable import Toktok

/// 설정 창 사이드바 구조: 섹션 → 페이지 매핑, 마지막 페이지 복원, 이동 요청 처리, 사이드바 검색, 개발 훅 대상 해석.
/// 실제 설정 창은 띄우지 않는다 (SettingsNavigator 는 테스트마다 새 UserDefaults 도메인을 쓴다).
/// 테스트가 만든 도메인은 테스트가 끝나면(인스턴스 해제) 값과 ~/Library/Preferences 의 plist 파일까지 지운다.
@Suite("SettingsWindow")
@MainActor
final class SettingsWindowTests {
    private var suites: [TestSupport.TestDefaults] = []

    deinit {
        for suite in suites { suite.cleanup() }
    }

    private func makeSuite() -> TestSupport.TestDefaults {
        let suite = TestSupport.makeDefaults("settings")
        suites.append(suite)
        return suite
    }

    private func makeDefaults() -> UserDefaults {
        makeSuite().defaults
    }

    /// 화면에 띄우지 않는 설정 창 컨트롤러: 앱을 활성화하지 않고, 창 위치를 표준 UserDefaults 에 기억하지 않고, 별도 도메인의 설정을 쓴다.
    /// 창은 만들어지지만 보이지 않는다. 테스트 끝에 `window?.close()`.
    private func makeController(layoutDelay: Duration = .milliseconds(60)) -> SettingsWindowController {
        let controller = SettingsWindowController(
            navigator: SettingsNavigator(defaults: makeDefaults()),
            settings: SettingsStore(defaults: makeDefaults()),
            frameAutosaveName: nil,
            present: { _ in }
        )
        controller.layoutDelay = layoutDelay
        return controller
    }

    // MARK: - 섹션 → 페이지

    @Test func everySectionIsOnExactlyOnePage() {
        let placed = SettingsPage.allCases.flatMap(\.sections)
        #expect(placed.count == SettingsSection.allCases.count, "섹션이 두 페이지에 들어가거나 빠지지 않는다")
        #expect(Set(placed) == Set(SettingsSection.allCases))
        for section in SettingsSection.allCases {
            #expect(section.page.sections.contains(section), "\(section) → \(section.page)")
        }
    }

    @Test(arguments: [
        (SettingsSection.trigger, SettingsPage.general),
        (.system, .general),
        (.searchScope, .search),
        (.defaultKinds, .search),
        (.contacts, .search),
        (.webSearch, .search),
        (.caffeinate, .features),
        (.features, .features),
        (.snippets, .snippets),
        (.clipboard, .clipboard),
        (.workflows, .workflows),
        (.dragWheel, .dragWheel),
        (.appearance, .appearance),
        (.statistics, .statistics),
        (.advanced, .advanced),
    ] as [(SettingsSection, SettingsPage)])
    func sectionsLiveOnTheirPage(section: SettingsSection, page: SettingsPage) {
        #expect(section.page == page)
    }

    @Test func pagesHaveDistinctNamesAndRealSymbols() {
        let pages = SettingsPage.allCases
        #expect(Set(pages.map(\.title)).count == pages.count)
        #expect(Set(pages.map(\.symbol)).count == pages.count)
        for page in pages {
            #expect(NSImage(systemSymbolName: page.symbol, accessibilityDescription: nil) != nil, "\(page.symbol)")
            #expect(!page.summary.isEmpty)
        }
        #expect(pages.first == .general, "사이드바 첫 줄은 일반")
    }

    @Test func primarySectionIsTheSameNamedSection() {
        #expect(SettingsPage.appearance.primarySection == .appearance)
        #expect(SettingsPage.statistics.primarySection == .statistics)
        #expect(SettingsPage.advanced.primarySection == .advanced)
        #expect(SettingsPage.features.primarySection == .features, "Caffeinate 가 먼저 와도 이름이 같은 섹션")
        #expect(SettingsPage.workflows.primarySection == .workflows, "Alfred 워크플로 › 워크플로")
        #expect(SettingsPage.general.primarySection == nil)
        #expect(SettingsPage.search.primarySection == nil, "검색 범위·웹 검색 키워드는 페이지 전체가 아니다")
    }

    // MARK: - 마지막 페이지 복원

    @Test func firstLaunchOpensGeneral() {
        #expect(SettingsNavigator(defaults: makeDefaults()).page == .general)
    }

    @Test func lastPageIsRestoredByTheNextNavigator() {
        let defaults = makeDefaults()
        let first = SettingsNavigator(defaults: defaults)
        first.open(.workflows)
        #expect(defaults.string(forKey: SettingsNavigator.lastPageKey) == "workflows")
        #expect(SettingsNavigator(defaults: defaults).page == .workflows)

        // 섹션 이동으로 바뀐 페이지도 기록한다
        first.go(to: .caffeinate)
        #expect(SettingsNavigator(defaults: defaults).page == .features)
    }

    @Test func unknownStoredPageFallsBackToGeneral() {
        let defaults = makeDefaults()
        defaults.set("removedPage", forKey: SettingsNavigator.lastPageKey)
        #expect(SettingsNavigator(defaults: defaults).page == .general)
    }

    // MARK: - 이동 요청

    @Test func goingToASectionSelectsItsPageAndRequestsAScroll() {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        #expect(navigator.target == nil && navigator.token == 0)

        navigator.go(to: .webSearch)
        #expect(navigator.page == .search)
        #expect(navigator.target == .webSearch)
        #expect(navigator.token == 1)

        // 같은 섹션을 다시 요청해도 다시 스크롤하도록 토큰이 바뀐다
        navigator.go(to: .webSearch)
        #expect(navigator.token == 2)

        navigator.go(to: .trigger)
        #expect(navigator.page == .general)
        #expect(navigator.target == .trigger)
        #expect(navigator.token == 3)
    }

    @Test func openingAPageDoesNotRequestAScroll() {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.go(to: .contacts)
        navigator.open(.clipboard)
        #expect(navigator.page == .clipboard)
        #expect(navigator.token == 1, "페이지만 열면 섹션 이동 요청은 늘지 않는다")
        #expect(navigator.target?.page != navigator.page, "지난 요청은 지금 페이지의 섹션이 아니므로 SettingsView 가 다시 스크롤하지 않는다")
    }

    // MARK: - 미룬 섹션 이동 (막 만든 창)

    @Test func deferredGoIsDroppedWhenThePageChangesFirst() async {
        let defaults = makeDefaults()
        let navigator = SettingsNavigator(defaults: defaults)
        navigator.open(.clipboard)
        let task = navigator.goAfterLayout(to: .clipboard, delay: .milliseconds(30))
        navigator.open(.appearance) // 그 사이 사이드바에서 모양을 고름
        await task.value
        #expect(navigator.page == .appearance, "고른 페이지가 이전 요청으로 되돌려지지 않는다")
        #expect(navigator.token == 0)
        #expect(defaults.string(forKey: SettingsNavigator.lastPageKey) == "appearance")
    }

    @Test func deferredGoIsDroppedWhenAnotherSectionIsRequested() async {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.open(.clipboard)
        let task = navigator.goAfterLayout(to: .clipboard, delay: .milliseconds(30))
        navigator.go(to: .workflows) // 그 사이 검색 결과로 다른 섹션
        await task.value
        #expect(navigator.target == .workflows)
        #expect(navigator.page == SettingsSection.workflows.page)
        #expect(navigator.token == 1)
    }

    @Test func deferredGoRunsWhenNothingChanged() async {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.open(.clipboard)
        await navigator.goAfterLayout(to: .clipboard, delay: .milliseconds(10)).value
        #expect(navigator.target == .clipboard)
        #expect(navigator.token == 1)
    }

    @Test func reselectingTheCurrentPageIsNotAMove() async {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.open(.clipboard)
        let before = navigator.revision
        let task = navigator.goAfterLayout(to: .clipboard, delay: .milliseconds(10))
        navigator.open(.clipboard) // 사이드바 목록이 처음 붙으며 지금 값을 다시 넣는 경우
        #expect(navigator.revision == before)
        await task.value
        #expect(navigator.token == 1, "같은 페이지를 다시 고른 것은 미룬 이동을 막지 않는다")
    }

    @Test func cancelledDeferredGoDoesNothing() async {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        let task = navigator.goAfterLayout(to: .contacts, delay: .milliseconds(30))
        task.cancel()
        await task.value
        #expect(navigator.token == 0)
        #expect(navigator.page == .general)
    }

    @Test func laterShowRequestWinsOverTheNewWindowsDeferredMove() async {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.show(section: .clipboard) // 새 창: 첫 배치가 끝날 때까지 이동을 미룬다
        #expect(controller.pendingNavigation != nil)
        #expect(controller.navigator.page == .clipboard, "페이지는 창을 그리기 전에 고른다")
        controller.show(section: .workflows) // 첫 배치 전에 다른 섹션 요청
        await controller.pendingNavigation?.value
        #expect(controller.navigator.target == .workflows)
        #expect(controller.navigator.page == .workflows)
        #expect(controller.navigator.token == 1, "먼저 요청한 클립보드 이동은 취소된다")
    }

    @Test func sidebarClickDuringTheNewWindowsDelayIsKept() async {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.show(section: .clipboard)
        controller.navigator.open(.appearance) // 그 사이 사이드바 클릭
        await controller.pendingNavigation?.value
        #expect(controller.navigator.page == .appearance)
        #expect(controller.navigator.token == 0)
    }

    @Test func showPageCancelsTheDeferredMove() async {
        let controller = makeController()
        defer { controller.window?.close() }
        controller.show(section: .clipboard)
        let pending = controller.pendingNavigation
        controller.show(page: .advanced)
        await pending?.value
        #expect(controller.navigator.page == .advanced)
        #expect(controller.navigator.token == 0)
    }

    @Test func showingASectionOnALaidOutWindowGoesRightAway() {
        let controller = makeController(layoutDelay: .zero)
        defer { controller.window?.close() }
        controller.show(section: .contacts)
        #expect(controller.pendingNavigation == nil)
        #expect(controller.navigator.target == .contacts)
        #expect(controller.navigator.token == 1)
    }

    // MARK: - 사이드바 검색 비우기

    @Test func resetSearchBumpsItsToken() {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        let before = navigator.searchResetToken
        navigator.resetSearch()
        #expect(navigator.searchResetToken == before + 1)
    }

    @Test func everyShowFromOutsideResetsTheSidebarSearch() {
        let controller = makeController(layoutDelay: .zero)
        defer { controller.window?.close() }
        controller.show(section: .clipboard)
        #expect(controller.navigator.searchResetToken == 1)
        #expect(controller.navigator.page == .clipboard)
        controller.show(page: .advanced)
        #expect(controller.navigator.searchResetToken == 2)
        controller.window?.close()
        controller.show() // 닫았다 다시 열기 (마지막 페이지)
        #expect(controller.navigator.searchResetToken == 3)
        #expect(controller.navigator.page == .advanced)
    }

    @Test func navigatingInsideTheWindowKeepsTheSearch() {
        // 사이드바 안의 이동(검색 결과 열기, 페이지 클릭)은 navigator 를 바로 부르므로 검색을 비우지 않는다
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.go(to: .contacts)
        navigator.open(.clipboard)
        #expect(navigator.searchResetToken == 0)
    }

    @Test func resetForgetsThePageBeforeSearch() {
        var state = SettingsSidebarSearchState()
        _ = state.queryChanged(to: "클", currentPage: .workflows)
        #expect(state.pageBeforeSearch == .workflows)
        state.reset()
        #expect(state.pageBeforeSearch == nil)
        // 다시 검색을 시작하면 그때 보던 페이지를 기억한다
        #expect(state.queryChanged(to: "zzqqxx", currentPage: .clipboard) == .restore(.clipboard))
        #expect(state.pageBeforeSearch == .clipboard)
    }

    @Test func findShortcutRequestsSearchFocus() {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.focusSearch()
        navigator.focusSearch()
        #expect(navigator.searchFocusToken == 2)
    }

    @Test(arguments: [
        ("settings", nil),
        ("stats", nil),
        ("settings.", nil),
        ("settings.nothing", nil),
        ("settings.trigger", SettingsWindowController.Destination.section(.trigger)),
        ("settings.caffeinate", .section(.caffeinate)),
        ("settings.general", .page(.general)),
        ("settings.search", .page(.search)),
        // 페이지와 이름이 같은 섹션은 섹션으로 (스크롤·강조까지)
        ("settings.appearance", .section(.appearance)),
        ("settings.search@dark", .page(.search)),
        ("settings.contacts@light", .section(.contacts)),
    ] as [(String, SettingsWindowController.Destination?)])
    func hookTargetsResolveToSectionsThenPages(target: String, destination: SettingsWindowController.Destination?) {
        #expect(SettingsWindowController.destination(forHookTarget: target) == destination)
    }

    @Test func forcedHookAppearanceDoesNotOutliveTheSnapshot() throws {
        // 개발 훅 스냅샷: 창을 화면 밖 뒤쪽에 놓아 보이게만 한다 (앱 활성화·초점 이동 없음)
        let controller = SettingsWindowController(
            navigator: SettingsNavigator(defaults: makeDefaults()),
            settings: SettingsStore(defaults: makeDefaults()),
            frameAutosaveName: nil,
            present: { window in
                window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
                window.orderBack(nil)
            }
        )
        controller.layoutDelay = .zero
        let directory = try TestSupport.makeTemporaryDirectory()
        defer {
            controller.window?.close()
            try? FileManager.default.removeItem(at: directory)
        }

        controller.show(hookTarget: "settings.general@dark")
        #expect(controller.window?.appearance?.name == .darkAqua)
        // 메뉴로 다시 열면 시스템 모양 (스냅샷을 찍지 않고 창이 남은 경우)
        controller.show()
        #expect(controller.window?.appearance == nil)

        controller.show(hookTarget: "settings@light")
        #expect(controller.window?.appearance?.name == .aqua)
        #expect(controller.window?.isVisible == true)
        _ = controller.writeSnapshotAndClose(to: directory.appending(path: "settings.png", directoryHint: .notDirectory))
        #expect(controller.window?.isVisible == false)
        #expect(controller.window?.appearance == nil, "스냅샷 뒤에는 강제 모양을 풀어 둔다")
    }

    @Test func hookTargetSuffixForcesAnAppearance() {
        #expect(SettingsWindowController.appearanceName(forHookTarget: "settings.search@dark") == .darkAqua)
        #expect(SettingsWindowController.appearanceName(forHookTarget: "settings@light") == .aqua)
        #expect(SettingsWindowController.appearanceName(forHookTarget: "settings.search") == nil)
    }

    // MARK: - 사이드바 검색

    @Test(arguments: [
        ("클립보드", SettingsPage.clipboard, nil),
        ("ㅋㄹㅂㄷ", .clipboard, nil),
        ("clipboard", .clipboard, nil),
        ("스니펫", .snippets, nil),
        ("워크플로", .workflows, nil),
        ("alfred", .workflows, nil),
        ("드래그", .dragWheel, nil),
        ("ffmpeg", .dragWheel, nil),
        ("계산기", .features, nil),
        ("일반", .general, nil),
        ("호출", .general, SettingsSection.trigger),
        ("로그인", .general, .system),
        ("연락처", .search, .contacts),
        ("웹 검색", .search, .webSearch),
        ("caf", .features, .caffeinate),
        ("모양", .appearance, .appearance),
        ("투명", .appearance, .appearance),
        ("통계", .statistics, .statistics),
        ("고급", .advanced, .advanced),
        ("학습 데이터", .advanced, .advanced),
        // 화면에 보이는 항목 이름 (드래그 휠 페이지의 변환 도구 표, 스니펫 자동 확장, 워크플로 핫키, 기능 페이지의 키워드 기본값, 검색 페이지의 브라우저 북마크)
        ("변환 도구", .dragWheel, .dragWheel),
        ("pandoc", .dragWheel, nil),
        ("libreoffice", .dragWheel, nil),
        ("LibreOffice", .dragWheel, nil),
        ("magick", .dragWheel, nil),
        ("imagemagick", .dragWheel, nil),
        ("unar", .dragWheel, nil),
        ("cwebp", .dragWheel, nil),
        ("자동 확장", .snippets, nil),
        ("접두 문자", .snippets, nil),
        ("핫키", .workflows, nil),
        ("hotkeys", .workflows, nil),
        // 북마크는 검색 페이지 (leftovers-11)
        ("safari", .search, nil),
        ("Chrome", .search, nil),
        ("브라우저 북마크", .search, .bookmarks),
        ("북마크", .search, .bookmarks),
        ("define", .features, nil),
        ("quit", .features, nil),
        ("eject", .features, nil),
    ] as [(String, SettingsPage, SettingsSection?)])
    func searchOpensTheRightPageFirst(query: String, page: SettingsPage, section: SettingsSection?) {
        let first = SettingsSearch.results(for: query).first
        #expect(first?.page == page, "\(query)")
        // section 이 nil 인 줄은 페이지만 본다 (그 페이지에 같은 이름의 섹션이 생기면 섹션 줄이 대신 나온다)
        if let section {
            #expect(first?.section == section, "\(query)")
        }
    }

    @Test func hotkeyFindsTheTriggerFirstThenWorkflowHotkeys() {
        let results = SettingsSearch.results(for: "hotkey")
        #expect(results.first?.section == .trigger, "호출 단축키가 정확히 맞는다")
        #expect(results.contains { $0.page == .workflows }, "워크플로 핫키도 나온다")
    }

    // MARK: - 사이드바 검색 칸 (입력마다 이동)

    /// 검색 칸에 글자를 하나씩 친 것처럼 상태를 굴리고, 사이드바가 하듯 navigator 에 적용한다
    private func type(
        _ queries: [String], into state: inout SettingsSidebarSearchState, navigator: SettingsNavigator
    ) -> [SettingsSidebarSearchState.Route] {
        queries.map { query in
            let route = state.queryChanged(to: query, currentPage: navigator.page)
            switch route {
            case .open(let result):
                if let section = result.section { navigator.go(to: section) } else { navigator.open(result.page) }
            case .restore(let page):
                navigator.open(page)
            case .stay:
                break
            }
            return route
        }
    }

    @Test func noMatchReturnsToThePageBeforeSearch() {
        let defaults = makeDefaults()
        let navigator = SettingsNavigator(defaults: defaults)
        navigator.open(.workflows)
        var state = SettingsSidebarSearchState()

        _ = type(["클", "클립"], into: &state, navigator: navigator)
        #expect(navigator.page == .clipboard)
        #expect(state.pageBeforeSearch == .workflows)

        // 마지막 글자에 맞는 결과가 없다: 직전 접두어가 연 클립보드에 머물지 않는다
        #expect(type(["클립x"], into: &state, navigator: navigator) == [.restore(.workflows)])
        #expect(navigator.page == .workflows)
        #expect(defaults.string(forKey: SettingsNavigator.lastPageKey) == "workflows")

        // 지우면 다시 맞는다
        _ = type(["클립"], into: &state, navigator: navigator)
        #expect(navigator.page == .clipboard)

        // 검색어를 다 지우면(Esc) 지금 페이지에 그대로 있고, 기억한 페이지도 지운다
        #expect(type([""], into: &state, navigator: navigator) == [.stay])
        #expect(navigator.page == .clipboard)
        #expect(state.pageBeforeSearch == nil)
    }

    @Test func noMatchFromTheFirstLetterStaysOnTheCurrentPage() {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.open(.advanced)
        var state = SettingsSidebarSearchState()
        #expect(type(["zzqqxx"], into: &state, navigator: navigator) == [.restore(.advanced)])
        #expect(navigator.page == .advanced)
        #expect(navigator.token == 0)
    }

    @Test func whitespaceOnlyQueryDoesNotMove() {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.open(.snippets)
        var state = SettingsSidebarSearchState()
        #expect(type(["  "], into: &state, navigator: navigator) == [.stay])
        #expect(state.pageBeforeSearch == nil)
        #expect(navigator.page == .snippets)
    }

    @Test(arguments: [
        (["드", "들", "드래", "드랙", "드래그"], SettingsPage.dragWheel),
        (["클", "클ㄹ", "클리", "클립", "클립ㅂ", "클립볻", "클립보드"], .clipboard),
    ] as [([String], SettingsPage)])
    func hangulCompositionPrefixesLandOnTheFinalPage(prefixes: [String], page: SettingsPage) {
        // 한글 조합 중간 글자(받침이 다음 음절로 넘어가기 전)도 같은 페이지를 연다
        var state = SettingsSidebarSearchState()
        for prefix in prefixes {
            let route = state.queryChanged(to: prefix, currentPage: .general)
            guard case .open(let result) = route else {
                Issue.record("\(prefix): \(route)")
                continue
            }
            #expect(result.page == page, "\(prefix)")
        }
    }

    @Test func searchFallsBackToSummaryText() {
        // 이름·검색어에는 없고 요약 글에만 있는 말
        let results = SettingsSearch.results(for: "JPEG 품질")
        #expect(results.first?.page == .dragWheel)
        #expect(SettingsSearch.results(for: "보관 개수").contains { $0.page == .clipboard })
    }

    @Test func everyPageIsFoundByItsName() {
        for page in SettingsPage.allCases {
            #expect(SettingsSearch.results(for: page.title).first?.page == page, "\(page.title)")
        }
    }

    @Test func pageRowIsDroppedWhenItsSameNamedSectionMatches() {
        let ids = SettingsSearch.results(for: "모양").map(\.id)
        #expect(ids.contains("section:appearance"))
        #expect(!ids.contains("page:appearance"), "모양 페이지와 모양 섹션이 둘 다 나오지 않는다")
        #expect(Set(ids).count == ids.count)
    }

    @Test func emptyOrUnknownQueryHasNoResults() {
        #expect(SettingsSearch.results(for: "").isEmpty)
        #expect(SettingsSearch.results(for: "   ").isEmpty)
        #expect(SettingsSearch.results(for: "zzqqxx").isEmpty)
    }

    @Test func resultRowsDescribeWhereTheyLead() {
        let section = SettingsSearchResult(page: .search, section: .webSearch)
        #expect(section.title == "웹 검색 키워드")
        #expect(section.subtitle.hasPrefix("검색 · "))
        let page = SettingsSearchResult(page: .snippets, section: nil)
        #expect(page.title == "스니펫")
        #expect(page.subtitle == SettingsPage.snippets.summary)
        #expect(section.id != page.id)
    }

    // MARK: - 웹 검색 기본값 복원

    @Test func restoringUnchangedDefaultsNeedsNoConfirmation() {
        #expect(WebSearchRestore.loss(current: WebSearchEngine.defaults) == .init(removed: 0, modified: 0))
        #expect(!WebSearchRestore.loss(current: WebSearchEngine.defaults).needsConfirmation)
        // 기본 엔진을 지우기만 했다면 복원은 되살리기뿐이다
        #expect(!WebSearchRestore.loss(current: Array(WebSearchEngine.defaults.dropFirst(2))).needsConfirmation)
        #expect(!WebSearchRestore.loss(current: []).needsConfirmation)
    }

    @Test func restoringAsksBeforeDroppingUserKeywords() {
        var engines = WebSearchEngine.defaults
        engines.append(WebSearchEngine(id: "custom-abc", keywords: ["gh"], title: "GitHub", urlTemplate: "https://github.com/search?q={query}"))
        let added = WebSearchRestore.loss(current: engines)
        #expect(added == .init(removed: 1, modified: 0))
        #expect(added.needsConfirmation)

        engines[0].keywords = ["nv"]
        engines[1].isFallback.toggle()
        let changed = WebSearchRestore.loss(current: engines)
        #expect(changed == .init(removed: 1, modified: 2))
        #expect(WebSearchRestore.confirmationDetail(for: changed) == "직접 추가한 키워드 1개와 고친 기본 키워드 2개가 지워집니다. 되돌릴 수 없습니다.")
        #expect(WebSearchRestore.confirmationDetail(for: .init(removed: 0, modified: 1)) == "고친 기본 키워드 1개가 지워집니다. 되돌릴 수 없습니다.")
    }

    // MARK: - 섹션 제목 강조

    /// 섹션 제목은 모두 `SettingsSectionHeader` 가 그리고, 강조는 방금 이동해 온 섹션 하나에만 (하위 뷰 파일의 클립보드·기능·드래그 휠 섹션 포함)
    @Test(arguments: SettingsSection.allCases)
    func onlyTheSectionMovedToIsHighlighted(section: SettingsSection) {
        #expect(SettingsSectionHeader.isHighlighted(section, highlighted: section))
        #expect(!SettingsSectionHeader.isHighlighted(section, highlighted: nil))
        for other in SettingsSection.allCases where other != section {
            #expect(!SettingsSectionHeader.isHighlighted(section, highlighted: other), "\(other)")
        }
    }

    @Test func sectionTitlesAreDistinctHeaders() {
        let titles = SettingsSection.allCases.map(\.title)
        #expect(Set(titles).count == titles.count, "제목이 같으면 어느 섹션이 강조됐는지 구별되지 않는다")
        #expect(!titles.contains(""))
    }

    // MARK: - 안내 문구

    @Test func featurePageSnippetHintPointsToTheSnippetsPage() {
        // 스니펫 편집은 기능 페이지 아래가 아니라 스니펫 페이지에 있다
        #expect(!FeatureSettingsView.snippetDetail.contains("아래"))
        #expect(FeatureSettingsView.snippetDetail.contains("\(SettingsPage.snippets.title) 페이지"))
        #expect(SettingsPage.snippets.sections == [.snippets])
    }

    // MARK: - 화면

    @Test(arguments: SettingsPage.allCases)
    func everyPageLaysOut(page: SettingsPage) {
        let navigator = SettingsNavigator(defaults: makeDefaults())
        navigator.open(page)
        let view = NSHostingView(rootView: SettingsView(settings: SettingsStore(defaults: makeDefaults()), navigator: navigator))
        view.frame = NSRect(origin: .zero, size: SettingsWindowController.minimumSize)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.width > 0)
    }
}
