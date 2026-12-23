import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// LauncherViewModel: 선택 유지, 모드 전환, 명령 → 효과 매핑, 패널 높이.
/// 실제 SearchCoordinator 와 기본 ActionRegistry 를 쓰고, 결과 도착은 가짜 프로바이더로 흉내 낸다 (fast 먼저, slow 나중).
@Suite("LauncherViewModel")
@MainActor
final class LauncherViewModelTests {
    private let directory: URL
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let slow = FakeProvider(id: "slow")
    private let viewModel: LauncherViewModel

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        let settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(
            providers: [fast, slow],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    // 같은 길이의 제목이라 순서는 kindPriority 로 정해진다: z(90) > x(50) > y(40)
    private let x = TestSupport.fileItem("abc1", priority: 50)
    private let y = TestSupport.fileItem("abc2", priority: 40)
    private let z = TestSupport.fileItem("abc3", priority: 90)

    /// 검색어를 입력하고 fast 결과가 반영될 때까지 기다린다 (slow 는 아직 진행 중)
    private func typeQuery(_ text: String, fast items: [SearchItem]) async {
        fast.respond = { _ in items }
        let waitingBefore = slow.waitingCount
        viewModel.setQuery(text)
        await TestSupport.waitUntil("fast 결과 반영") {
            slow.waitingCount == waitingBefore + 1 && viewModel.coordinator.pendingProviders == 1
        }
    }

    /// slow 결과를 도착시키고 검색이 끝날 때까지 기다린다
    private func finish(_ items: [SearchItem] = []) async {
        slow.release(items)
        await TestSupport.waitUntil("검색 완료") { viewModel.coordinator.pendingProviders == 0 }
    }

    private var resultIDs: [String] { viewModel.results.map(\.id) }

    private var actionState: (itemID: String, actionIDs: [String], selected: Int)? {
        guard case .actions(let ranked, let list, let selected) = viewModel.mode else { return nil }
        return (ranked.id, list.map(\.id), selected)
    }

    // MARK: - 선택

    @Test func selectionFollowsChosenItemWhenResultsReorder() async {
        await typeQuery("abc", fast: [x, y])
        #expect(resultIDs == [x.id, y.id])

        #expect(viewModel.handle(.moveDown).isHandled)
        #expect(viewModel.selectedResult?.id == y.id)

        // 더 높은 순위의 항목이 늦게 도착해 y 가 한 칸 밀려도 선택은 y 에 남는다
        await finish([z])
        #expect(resultIDs == [z.id, x.id, y.id])
        #expect(viewModel.selectedIndex == 2)
        #expect(viewModel.selectedResult?.id == y.id)
    }

    /// Spotlight 의 점진 발행처럼 같은 프로바이더가 중간 결과를 여러 번 바꿔치기해도 고른 항목을 따라간다
    @Test func selectionFollowsChosenItemAcrossPartialPublishes() async throws {
        let streaming = FakeStreamingProvider(id: "stream")
        let coordinator = SearchCoordinator(
            providers: [fast, streaming],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: viewModel.settings
        )
        let model = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: viewModel.settings)
        fast.respond = { _ in [self.x, self.y] }
        model.setQuery("abc")
        await TestSupport.waitUntil("fast 결과 반영") { streaming.waitingCount == 1 && coordinator.pendingProviders == 1 }
        #expect(model.results.map(\.id) == [x.id, y.id])
        _ = model.handle(.moveDown)
        #expect(model.selectedResult?.id == y.id)

        // 중간 결과 1: 더 높은 순위의 z 가 끼어들어 y 가 밀린다
        streaming.emitPartial([z])
        #expect(model.results.map(\.id) == [z.id, x.id, y.id])
        #expect(model.selectedIndex == 2)
        #expect(model.selectedResult?.id == y.id)

        // 중간 결과 2: 스냅샷이 바뀌어도(z 가 빠지고 w 가 옴) 선택은 y
        let w = TestSupport.fileItem("abc4", priority: 45)
        streaming.emitPartial([w])
        #expect(model.results.map(\.id) == [x.id, w.id, y.id])
        #expect(model.selectedResult?.id == y.id)

        // 최종 결과
        streaming.release([z, w])
        await TestSupport.waitUntil("검색 완료") { coordinator.pendingProviders == 0 }
        #expect(model.results.map(\.id) == [z.id, x.id, w.id, y.id])
        #expect(model.selectedIndex == 3)
        #expect(model.selectedResult?.id == y.id)

        // 맨 윗줄을 고른 상태는 고정하지 않으므로 새 1위를 따라간다
        _ = model.handle(.moveToFirst)
        streaming.emitPartial([])
        #expect(model.selectedIndex == 0)
        #expect(model.selectedResult?.id == z.id)
    }

    @Test func topRowSelectionStaysOnTopRow() async {
        await typeQuery("abc", fast: [x, y])
        #expect(viewModel.selectedIndex == 0)

        await finish([z])
        #expect(viewModel.selectedIndex == 0)
        #expect(viewModel.selectedResult?.id == z.id)
    }

    @Test func moveSelectionClampsToResults() async {
        await typeQuery("abc", fast: [x, y, z])
        await finish()

        _ = viewModel.handle(.moveUp)
        #expect(viewModel.selectedIndex == 0)
        for _ in 0..<5 { _ = viewModel.handle(.moveDown) }
        #expect(viewModel.selectedIndex == 2)
        _ = viewModel.handle(.moveUp)
        #expect(viewModel.selectedIndex == 1)
    }

    @Test func newQueryResetsSelectionModeAndError() async {
        await typeQuery("abc", fast: [x, y])
        _ = viewModel.handle(.moveDown)
        _ = viewModel.handle(.openActions)
        viewModel.showError("오류")
        #expect(viewModel.mode.isActions)

        await typeQuery("abcd", fast: [x, y])
        #expect(viewModel.selectedIndex == 0)
        #expect(!viewModel.mode.isActions)
        #expect(viewModel.errorMessage == nil)

        // 같은 검색어는 다시 검색하지 않는다
        let calls = fast.received.count
        viewModel.setQuery("abcd")
        #expect(fast.received.count == calls)
    }

    @Test func resetClearsEverything() async {
        await typeQuery("abc", fast: [x, y])
        _ = viewModel.handle(.moveDown)
        _ = viewModel.handle(.openActions)

        viewModel.reset()
        #expect(viewModel.query.isEmpty)
        #expect(viewModel.results.isEmpty)
        #expect(viewModel.selectedIndex == 0)
        #expect(!viewModel.mode.isActions)
        #expect(viewModel.preferredHeight == Theme.searchBarHeight)
    }

    // MARK: - 페이지 이동 (결과가 보이는 줄 수보다 많을 때)

    @Test func pageAndHomeEndMoveSelectionThroughLongList() async {
        let many = (0..<25).map { TestSupport.fileItem("abc\($0 % 10)\($0 / 10)", priority: $0) }
        await typeQuery("abc", fast: many)
        await finish()
        #expect(viewModel.results.count == 25)
        #expect(viewModel.visibleRowLimit == 9)

        #expect(viewModel.handle(.pageDown).isHandled)
        #expect(viewModel.selectedIndex == 9)
        _ = viewModel.handle(.pageDown)
        #expect(viewModel.selectedIndex == 18)
        _ = viewModel.handle(.pageDown)
        #expect(viewModel.selectedIndex == 24, "마지막 줄에서 멈춘다")
        _ = viewModel.handle(.pageUp)
        #expect(viewModel.selectedIndex == 15)
        #expect(viewModel.handle(.moveToFirst).isHandled)
        #expect(viewModel.selectedIndex == 0)
        #expect(viewModel.handle(.moveToLast).isHandled)
        #expect(viewModel.selectedIndex == 24)
        #expect(viewModel.selectedResult?.id == many.first?.id, "우선순위가 가장 낮은 항목이 맨 아래")
        _ = viewModel.handle(.moveUp)
        #expect(viewModel.selectedIndex == 23)
    }

    @Test func pageCommandsAreIgnoredWithoutResults() {
        #expect(viewModel.handle(.pageDown).isIgnored)
        #expect(viewModel.handle(.pageUp).isIgnored)
        #expect(viewModel.handle(.moveToFirst).isIgnored)
        #expect(viewModel.handle(.moveToLast).isIgnored)
    }

    @Test func pageCommandsWorkInActionList() async {
        await typeQuery("abc", fast: [x])
        _ = viewModel.handle(.openActions)
        // 파일 액션 5개에 다른 기능의 범용 액션(큰 글자, 변환 등)이 더 붙을 수 있다
        let count = actionState?.actionIDs.count ?? 0
        #expect(count >= 5)
        _ = viewModel.handle(.moveToLast)
        #expect(actionState?.selected == count - 1)
        _ = viewModel.handle(.pageUp)
        #expect(actionState?.selected == 0)
        _ = viewModel.handle(.pageDown)
        #expect(actionState?.selected == count - 1)
        _ = viewModel.handle(.moveToFirst)
        #expect(actionState?.selected == 0)
    }

    @Test func commandNumberTargetsListPositionNotVisibleRow() async {
        let many = (0..<25).map { TestSupport.fileItem("abc\($0 % 10)\($0 / 10)", priority: $0) }
        await typeQuery("abc", fast: many)
        await finish()
        _ = viewModel.handle(.moveToLast)

        // 맨 아래로 스크롤해 둔 상태에서도 ⌘3 은 목록의 3번째
        let effect = viewModel.handle(.activateRow(2))
        #expect(effect.performed?.itemID == viewModel.results[2].id)
        #expect(viewModel.selectedIndex == 2)
    }

    // MARK: - 수정키 홀드 힌트

    @Test func holdingModifierShowsMappedActionForSelectedRow() async {
        await typeQuery("abc", fast: [x, y])
        #expect(viewModel.selectedRowHint == nil)

        #expect(viewModel.handle(.modifiersChanged(.command_)).isHandled)
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "Finder에서 보기", shortcut: "⌘↩"))

        _ = viewModel.handle(.modifiersChanged(.option_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "경로 복사 · \(x.path!)", shortcut: "⌥↩"))

        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "터미널에서 열기", shortcut: "⌃↩"))

        // 수정키를 떼면 원래 부제로
        _ = viewModel.handle(.modifiersChanged(.plain))
        #expect(viewModel.selectedRowHint == nil)
        #expect(viewModel.heldTrigger == .plain)
    }

    @Test func holdHintFollowsSelectionAndItemKind() async {
        let app = SearchItem(id: "app:/Applications/abcd.app", title: "abcd", kind: .application, path: "/Applications/abcd.app", kindPriority: 100)
        let contact = SearchItem(
            id: "contact:1", title: "abce", kind: .contact,
            payload: [ContactPayload.contactID: "1", ContactPayload.phone: "010-1234-5678", ContactPayload.dial: "01012345678"],
            kindPriority: 80
        )
        await typeQuery("abc", fast: [app, contact, x])
        await finish()
        #expect(resultIDs == [app.id, contact.id, x.id])

        // 앱에는 터미널 액션이 없으므로 ⌃ 힌트가 없다 (매핑은 있지만 처리할 수 없는 항목)
        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == nil)
        _ = viewModel.handle(.modifiersChanged(.command_))
        #expect(viewModel.selectedRowHint?.subtitle == "Finder에서 보기")

        // 같은 ⌘ 라도 연락처는 문자 보내기, ⌥ 는 번호 복사 + 번호
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "문자 보내기", shortcut: "⌘↩"))
        _ = viewModel.handle(.modifiersChanged(.option_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "번호 복사 · 010-1234-5678", shortcut: "⌥↩"))

        // 매핑이 없는 조합(⇧)은 힌트 없음
        _ = viewModel.handle(.modifiersChanged(ActionTrigger(shift: true)))
        #expect(viewModel.selectedRowHint == nil)
    }

    @Test func holdHintIsHiddenInActionListAndClearedOnReset() async {
        await typeQuery("abc", fast: [x])
        _ = viewModel.handle(.modifiersChanged(.command_))
        #expect(viewModel.selectedRowHint != nil)
        _ = viewModel.handle(.openActions)
        #expect(viewModel.selectedRowHint == nil, "액션 목록에서는 힌트를 보이지 않는다")
        _ = viewModel.handle(.closeActions)
        #expect(viewModel.selectedRowHint != nil)

        viewModel.reset()
        #expect(viewModel.heldTrigger == .plain)
    }

    @Test func keyCapLabelFollowsMacOrder() {
        #expect(ActionTrigger.plain.keyCapLabel == "")
        #expect(ActionTrigger.command_.keyCapLabel == "⌘")
        #expect(ActionTrigger(command: true, option: true, control: true, shift: true).keyCapLabel == "⌃⌥⇧⌘")
    }

    // MARK: - 결과 목록의 실행

    @Test func commandNumberSelectsRowAndRunsDefaultAction() async {
        await typeQuery("abc", fast: [x, y])
        await finish([z])

        let effect = viewModel.handle(.activateRow(2))
        #expect(effect.performed?.actionID == "open")
        #expect(effect.performed?.itemID == y.id)
        #expect(viewModel.selectedIndex == 2)
    }

    @Test func commandNumberOutsideResultsDoesNothing() async {
        await typeQuery("abc", fast: [x, y])
        await finish()

        let effect = viewModel.handle(.activateRow(5))
        #expect(effect.isHandled)
        #expect(viewModel.selectedIndex == 0)
    }

    @Test(arguments: [
        (ActionTrigger.plain, "open"),
        (.command_, "reveal"),
        (.option_, "copyPath"),
        // 매핑이 없는 조합은 기본 액션
        (ActionTrigger(shift: true), "open"),
    ])
    func submitInResultsUsesModifierMapping(trigger: ActionTrigger, expected: String) async {
        await typeQuery("abc", fast: [x, y])
        _ = viewModel.handle(.moveDown)

        let effect = viewModel.handle(.submit(trigger))
        #expect(effect.performed?.actionID == expected)
        #expect(effect.performed?.itemID == y.id)
    }

    @Test func submitAndActionsIgnoreStaleListUntilNewQueryHasResults() async {
        await typeQuery("abc", fast: [x])
        await finish()
        #expect(resultIDs == [x.id])

        // 새 질의: fast 는 0개, slow 는 아직. 이전 목록(x)이 보이지만 실행·액션 목록·⌘1 은 막힌다.
        await typeQuery("abcd", fast: [])
        #expect(resultIDs == [x.id])
        #expect(!viewModel.coordinator.resultsAreCurrent)
        #expect(viewModel.handle(.submit(.plain)).performed == nil)
        #expect(viewModel.handle(.submit(.command_)).performed == nil)
        #expect(viewModel.handle(.activateRow(0)).performed == nil)
        #expect(viewModel.handle(.openActions).isIgnored)
        #expect(!viewModel.mode.isActions)
        #expect(viewModel.errorMessage == nil)

        await finish([y])
        #expect(resultIDs == [y.id])
        #expect(viewModel.handle(.submit(.plain)).performed?.itemID == y.id)
    }

    @Test func preferredHeightKeepsSettledRowsWhileNextSearchIsPending() async {
        await typeQuery("abc", fast: [x, y, z])
        await finish()
        let list = Theme.dividerThickness + Theme.listVerticalPadding
        let threeRows = Theme.searchBarHeight + list + 3 * Theme.resultRowHeight
        #expect(viewModel.preferredHeight == threeRows)

        // 다음 질의의 첫 결과는 1개뿐이지만 검색이 끝날 때까지 3줄 높이를 유지한다 (목록 내용은 바로 바뀐다)
        await typeQuery("abcd", fast: [x])
        #expect(resultIDs == [x.id])
        #expect(viewModel.preferredHeight == threeRows)

        await finish()
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + list + 1 * Theme.resultRowHeight)
    }

    @Test func submitWithoutResultsIsHandledQuietly() {
        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.isHandled)
        #expect(viewModel.errorMessage == nil)
    }

    @Test func submitWithoutApplicableActionShowsError() async {
        // 경로 없는 항목에는 기본 액션이 하나도 적용되지 않는다
        let calculation = SearchItem(id: "calc:1+1", title: "abc", kind: .calculation)
        await typeQuery("abc", fast: [calculation])

        let effect = viewModel.handle(.submit(.plain))
        #expect(effect.isHandled)
        #expect(viewModel.errorMessage == "이 항목에 실행할 동작이 없습니다.")
        // 액션 목록에는 모든 항목에 적용되는 "크게 보기"만 남는다 (↩ 의 대체 액션으로는 쓰지 않는다)
        #expect(viewModel.handle(.openActions).isHandled)
        #expect(actionState?.actionIDs == ["largeType"])
    }

    // MARK: - 액션 목록

    @Test func openActionsListsApplicableActions() async {
        let app = SearchItem(id: "app:/Applications/abcd.app", title: "abcd", kind: .application, path: "/Applications/abcd.app", kindPriority: 100)
        await typeQuery("abc", fast: [app, x])
        await finish()

        #expect(viewModel.handle(.openActions).isHandled)
        #expect(actionState?.itemID == app.id)
        #expect(actionState?.actionIDs == ["open", "reveal", "copyPath", "largeType"])
        #expect(actionState?.selected == 0)

        _ = viewModel.handle(.closeActions)
        _ = viewModel.handle(.moveDown)
        _ = viewModel.handle(.openActions)
        #expect(actionState?.itemID == x.id)
        #expect(actionState?.actionIDs == ["open", "reveal", "copyPath", "terminal", "trash", "largeType"])
    }

    @Test func actionMenuGroupsOpenAsSubmenusAndCloseBackToParent() async throws {
        // 실제 PNG: 변환 메뉴가 "이미지로 변환 ›" 묶음과 "PDF로 변환" 으로 펼쳐진다
        let png = try SampleFiles.makePNG(in: directory)
        let item = SearchItem(id: "file:\(png.path)", title: "photo.png", kind: .file, path: png.path, kindPriority: 100)
        await typeQuery("photo", fast: [item])
        await finish()

        #expect(viewModel.handle(.openActions).isHandled)
        let parent = try #require(actionState)
        let groupIndex = try #require(parent.actionIDs.firstIndex(of: "convert.group.image"))
        #expect(parent.actionIDs.contains("convert.to.pdf"))
        #expect(!parent.actionIDs.contains("convert.menu"), "메뉴 자체는 펼쳐져 보이지 않는다")

        // ↩(목록에서 클릭) 로 묶음에 들어간다: 실행하지 않고 하위 목록
        #expect(viewModel.handle(.activateAction(groupIndex)).isHandled)
        #expect(actionState?.actionIDs.first == "convert.to.jpeg")
        #expect(actionState?.itemID == item.id)
        #expect(actionState?.selected == 0)

        // ← 는 한 단 위로, 선택은 묶음 자리에
        #expect(viewModel.handle(.closeActions).isHandled)
        #expect(actionState?.actionIDs == parent.actionIDs)
        #expect(actionState?.selected == groupIndex)

        // → 로도 들어가고, Esc 는 한 단씩 나온다
        #expect(viewModel.handle(.openActions).isHandled)
        #expect(actionState?.actionIDs.first == "convert.to.jpeg")
        #expect(viewModel.handle(.cancel).isHandled)
        #expect(actionState?.actionIDs == parent.actionIDs)
        #expect(viewModel.handle(.cancel).isHandled)
        #expect(!viewModel.mode.isActions)
    }

    @Test func openActionsWithoutResultsIsIgnored() {
        #expect(viewModel.handle(.openActions).isIgnored)
        #expect(!viewModel.mode.isActions)
    }

    @Test func actionModeMapsModifierReturnToShortcutAction() async {
        await typeQuery("abc", fast: [x, y])
        _ = viewModel.handle(.openActions)

        // 선택된 줄(열기)과 상관없이 ⌘↩ 는 Finder 에서 보기, ⌥↩ 는 경로 복사
        #expect(viewModel.handle(.submit(.command_)).performed?.actionID == "reveal")
        #expect(viewModel.handle(.submit(.option_)).performed?.actionID == "copyPath")
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "open")

        for _ in 0..<3 { _ = viewModel.handle(.moveDown) }
        #expect(actionState?.selected == 3)
        #expect(viewModel.handle(.submit(.plain)).performed?.actionID == "terminal")
        // 매핑이 없는 조합은 선택된 액션
        let shifted = viewModel.handle(.submit(ActionTrigger(shift: true)))
        #expect(shifted.performed?.actionID == "terminal")
        #expect(shifted.performed?.itemID == x.id)
    }

    @Test func actionModeIgnoresCommandNumber() async {
        await typeQuery("abc", fast: [x, y])
        _ = viewModel.handle(.openActions)
        _ = viewModel.handle(.moveDown)

        let effect = viewModel.handle(.activateRow(1))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
        #expect(actionState?.itemID == x.id)
        #expect(actionState?.selected == 1)
        #expect(viewModel.selectedIndex == 0, "결과 목록의 선택도 그대로")
    }

    @Test func actionModeStaysBoundToItemWhileResultsStream() async {
        await typeQuery("abc", fast: [x, y])
        _ = viewModel.handle(.openActions)

        // 맨 윗줄 선택은 고정되지 않으므로 z 가 오면 선택된 결과는 z 가 되지만, 열린 액션 목록의 대상은 x 그대로다
        await finish([z])
        #expect(viewModel.selectedResult?.id == z.id)
        #expect(actionState?.itemID == x.id)
        #expect(viewModel.handle(.submit(.plain)).performed?.itemID == x.id)
    }

    @Test func actionSelectionClampsAndClickRunsAction() async {
        await typeQuery("abc", fast: [x])
        _ = viewModel.handle(.openActions)

        _ = viewModel.handle(.moveUp)
        #expect(actionState?.selected == 0)
        for _ in 0..<10 { _ = viewModel.handle(.moveDown) }
        #expect(actionState?.selected == 5)

        let clicked = viewModel.handle(.activateAction(2))
        #expect(clicked.performed?.actionID == "copyPath")
        #expect(actionState?.selected == 2)
        #expect(viewModel.handle(.activateAction(9)).isHandled)
    }

    @Test func activateActionOutsideActionModeDoesNothing() async {
        await typeQuery("abc", fast: [x])
        let effect = viewModel.handle(.activateAction(0))
        #expect(effect.isHandled)
        #expect(effect.performed == nil)
    }

    @Test func cancelClosesActionsBeforeHiding() async {
        await typeQuery("abc", fast: [x])
        #expect(viewModel.handle(.closeActions).isIgnored)

        _ = viewModel.handle(.openActions)
        #expect(viewModel.handle(.openActions).isHandled, "이미 열려 있으면 그대로")
        #expect(viewModel.handle(.cancel).isHandled)
        #expect(!viewModel.mode.isActions)
        #expect(viewModel.handle(.cancel).isHide)

        _ = viewModel.handle(.openActions)
        #expect(viewModel.handle(.closeActions).isHandled)
        #expect(!viewModel.mode.isActions)
    }

    // MARK: - 상태 표시

    @Test func isSearchingOnlyWhileResultsAreShownAndProvidersPending() async {
        #expect(!viewModel.isSearching)
        await typeQuery("abc", fast: [])
        #expect(!viewModel.isSearching, "아직 보여줄 결과가 없다")
        await finish([x])

        await typeQuery("abcd", fast: [x])
        #expect(viewModel.isSearching)
        await finish()
        #expect(!viewModel.isSearching)
    }

    @Test func preferredHeightTracksRowsActionsAndError() async {
        #expect(viewModel.preferredHeight == Theme.searchBarHeight)

        await typeQuery("abc", fast: [x, y, z])
        let list = Theme.dividerThickness + Theme.listVerticalPadding
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + list + 3 * Theme.resultRowHeight)

        viewModel.showError("오류")
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + Theme.errorBannerHeight + list + 3 * Theme.resultRowHeight)

        // 파일 항목의 액션 목록 머리에는 미리보기 썸네일이 붙는다 (설정 기본 켬). 끄면 보통 머리 높이.
        _ = viewModel.handle(.openActions)
        #expect(viewModel.showsActionPreview)
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + Theme.errorBannerHeight + list
            + Theme.actionPreviewHeaderHeight + 6 * Theme.actionRowHeight)
        viewModel.settings.actionListPreviews = false
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + Theme.errorBannerHeight + list
            + Theme.actionHeaderHeight + 6 * Theme.actionRowHeight)
    }

    @Test func preferredHeightIsCappedAtVisibleRowLimit() async {
        let many = (0..<12).map { TestSupport.fileItem("abc\($0 % 10)\($0 / 10)", priority: $0) }
        await typeQuery("abc", fast: many)
        await finish()

        let rows = CGFloat(min(viewModel.results.count, viewModel.visibleRowLimit))
        #expect(rows == 9)
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + Theme.dividerThickness + Theme.listVerticalPadding
            + rows * Theme.resultRowHeight)
    }

    // MARK: - 하이라이트

    private func ranked(_ title: String, keys: [String], keyIndex: Int, ranges: [Range<Int>]) -> RankedSearchItem {
        RankedSearchItem(
            item: SearchItem(id: "x:" + title, title: title, kind: .file, matchKeys: keys),
            score: 1,
            match: MatchResult(kind: .prefix, score: 1, ranges: ranges, keyIndex: keyIndex)
        )
    }

    @Test func highlightRangesOnlyWhenMatchedKeyOverlaysTitle() {
        // 제목 자체
        #expect(LauncherViewModel.highlightRanges(for: ranked("Safari", keys: ["Safari", "사파리"], keyIndex: 0, ranges: [0..<3])) == [0..<3])
        // 별칭(다른 이름)으로 찾으면 제목에 겹쳐 보이지 않는다
        #expect(LauncherViewModel.highlightRanges(for: ranked("Safari", keys: ["Safari", "사파리"], keyIndex: 1, ranges: [0..<2])).isEmpty)
        // 초성 문자열은 글자 수가 같아 그대로 겹친다
        #expect(LauncherViewModel.highlightRanges(for: ranked("카카오톡", keys: ["카카오톡", "ㅋㅋㅇㅌ"], keyIndex: 1, ranges: [0..<2])) == [0..<2])
        // 확장자 뺀 파일 이름은 제목의 앞부분
        #expect(LauncherViewModel.highlightRanges(for: ranked("보고서.txt", keys: ["보고서.txt", "보고서"], keyIndex: 1, ranges: [0..<3])) == [0..<3])
    }

    @Test func highlightRangesAreClampedToTitle() {
        let item = ranked("abc", keys: ["abc"], keyIndex: 0, ranges: [-1..<1, 2..<10, 5..<7])
        #expect(LauncherViewModel.highlightRanges(for: item) == [0..<1, 2..<3])
        #expect(LauncherViewModel.highlightRanges(for: ranked("abc", keys: ["abc"], keyIndex: 0, ranges: [])).isEmpty)
        #expect(LauncherViewModel.highlightRanges(for: ranked("abc", keys: ["abc"], keyIndex: 3, ranges: [0..<1])).isEmpty)
    }
}
