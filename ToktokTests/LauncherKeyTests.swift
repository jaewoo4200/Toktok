import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 런처 키 묶음 (Alfred 기본 키 대응): ⌘C 결과 복사, Tab 자동완성, ⌃↩ 웹 검색, ⌘, ⌘O ⌘⎋, fn⌫ 클립 삭제, 입력 기록 ↑ 순회, quicklookurl.
/// 실제 SearchCoordinator + 기본 레지스트리, 가짜 프로바이더(fast)와 실제 WebSearchProvider(Fallback 용).
@Suite("런처 키 묶음")
@MainActor
final class LauncherKeyTests {
    private let directory: URL
    private let fast = FakeProvider(id: "fast") { _ in [] }
    private let settings: SettingsStore
    private let viewModel: LauncherViewModel

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        settings = TestSupport.makeSettings()
        let coordinator = SearchCoordinator(
            providers: [fast, WebSearchProvider(settings: settings)],
            usageStore: TestSupport.makeUsageStore(in: directory),
            settings: settings
        )
        viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private let file = TestSupport.fileItem("abc.txt")
    private let app = SearchItem(id: "app:/Applications/abcd.app", title: "abcd", kind: .application, path: "/Applications/abcd.app", kindPriority: 100)
    private let contact = SearchItem(
        id: "contact:7:01012345678", title: "abc 홍", kind: .contact,
        payload: [ContactPayload.contactID: "7", ContactPayload.phone: "+82 10-1234-5678", ContactPayload.dial: "+821012345678"], kindPriority: 70
    )
    private let calculation = SearchItem(
        id: "calc:1", title: "1,234", kind: .calculation,
        payload: [CalculatorPayload.plain: "1234", CalculatorPayload.formatted: "1,234", CalculatorPayload.expression: "abc"]
    )
    private let bookmark = SearchItem(
        id: "bookmark:1", title: "abc site", kind: .other,
        payload: [WebSearchPayload.url: "https://example.com/abc", BookmarkPayload.browser: "com.apple.Safari"]
    )
    private let workflow = SearchItem(
        id: "wf:1", title: "abc 워크플로", kind: .other,
        payload: [WorkflowPayload.workflowID: "w", WorkflowPayload.objectUID: "o", WorkflowPayload.arg: "arg-value", WorkflowPayload.copyText: "copy-value"]
    )
    private let clip = SearchItem(id: "clip:9", title: "abc clip", kind: .clipboard, payload: [ClipboardPayload.entryID: "9"])

    /// 검색어를 치고 fast 의 결과가 모두 반영될 때까지 기다린다
    private func search(_ text: String, items: [SearchItem]) async {
        fast.respond = { _ in items }
        viewModel.setQuery(text)
        await TestSupport.waitUntil("검색 완료") {
            viewModel.coordinator.pendingProviders == 0 && viewModel.coordinator.resultsAreCurrent
        }
    }

    private func copiedText(_ effect: LauncherEffect) -> String? {
        if case .copyText(let text) = effect { return text }
        return nil
    }

    /// 결과 순서는 종류 우선순위(앱 100 > 연락처 70 > 클립 50 > 파일 40)로 정해지므로 항목을 ID 로 고른다
    private func select(_ item: SearchItem) {
        guard let index = viewModel.results.firstIndex(where: { $0.id == item.id }) else {
            Issue.record("\(item.id) 가 결과에 없다")
            return
        }
        viewModel.selectedIndex = index
    }

    // MARK: - ⌘C 결과 복사

    @Test func commandCCopiesSelectedResultByKind() async {
        await search("abc", items: [app, file, contact, calculation, bookmark, workflow])
        let expected: [(id: String, text: String)] = [
            (app.id, "/Applications/abcd.app"),
            (file.id, file.path!),
            (contact.id, "010-1234-5678"),
            (calculation.id, "1234"),
            (bookmark.id, "https://example.com/abc"),
            (workflow.id, "copy-value"),
        ]
        for pair in expected {
            guard let index = viewModel.results.firstIndex(where: { $0.id == pair.id }) else {
                Issue.record("\(pair.id) 가 결과에 없다")
                continue
            }
            viewModel.selectedIndex = index
            #expect(copiedText(viewModel.handle(.copy)) == pair.text, Comment(rawValue: pair.id))
        }
        #expect(viewModel.mode.isActions == false)
        #expect(viewModel.errorMessage == nil)
    }

    @Test func copyTextRulesForOtherItems() {
        var noCopy = workflow
        noCopy.payload[WorkflowPayload.copyText] = nil
        #expect(LauncherViewModel.copyText(for: noCopy) == "arg-value", "text.copy 가 없으면 arg")
        noCopy.payload[WorkflowPayload.arg] = nil
        #expect(LauncherViewModel.copyText(for: noCopy) == nil)
        let plain = SearchItem(id: "x:1", title: "  제목  ", kind: .other)
        #expect(LauncherViewModel.copyText(for: plain) == "제목")
        #expect(LauncherViewModel.copyText(for: SearchItem(id: "x:2", title: "   ", kind: .other)) == nil)
        let web = SearchItem(id: "web:naver", title: "네이버에서 “x” 검색", kind: .webSearch, payload: [WebSearchPayload.url: "https://n/?q=x"])
        #expect(LauncherViewModel.copyText(for: web) == "https://n/?q=x")
        let noPhone = SearchItem(id: "contact:2", title: "홍길순", kind: .contact, payload: [ContactPayload.contactID: "2"])
        #expect(LauncherViewModel.copyText(for: noPhone) == "홍길순")
    }

    @Test func commandCInActionListCopiesBoundItemAndClipboardItemUsesCopyAction() async {
        await search("abc", items: [file, clip])
        select(file)
        _ = viewModel.handle(.openActions)
        #expect(copiedText(viewModel.handle(.copy)) == file.path)
        _ = viewModel.handle(.closeActions)

        select(clip)
        #expect(viewModel.selectedResult?.id == clip.id)
        #expect(viewModel.handle(.copy).performed?.actionID == "clipboardCopy", "클립 항목은 내용 복사 액션")
    }

    @Test func commandCWithoutResultsIsIgnoredSoTheFieldCopies() async {
        #expect(viewModel.handle(.copy).isIgnored)
        await search("abc", items: [file])
        viewModel.setQuery("abcd")   // 새 질의의 결과가 오기 전: 이전 목록은 복사하지 않는다
        #expect(viewModel.handle(.copy).isIgnored)
    }

    @Test func noticeShowsInBannerAndClearsError() {
        viewModel.showError("오류")
        viewModel.showNotice("복사됨")
        #expect(viewModel.errorMessage == nil)
        #expect(viewModel.noticeMessage == "복사됨")
        #expect(viewModel.preferredHeight == Theme.searchBarHeight + Theme.errorBannerHeight)
        viewModel.showError("오류")
        #expect(viewModel.noticeMessage == nil)
        viewModel.reset()
        #expect(viewModel.noticeMessage == nil && viewModel.errorMessage == nil)
    }

    // MARK: - Tab 자동완성

    @Test func tabFillsSelectedTitleKeepingModePrefix() async {
        await search("ab", items: [file, app])
        select(file)
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "abc.txt")

        await search("open ab", items: [file])
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "open abc.txt", "파일 모드 접두 유지")

        await search(" ab", items: [file])
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == " abc.txt")

        await search("'ab", items: [file])
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "'abc.txt")

        await search("in ab", items: [file])
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "in abc.txt")
    }

    @Test func tabPrefersAutocompletePayloadAndFallsBackToMoveDownWhenAlreadyFilled() async {
        var item = file
        item.payload[LauncherViewModel.autocompletePayloadKey] = "wf abc"
        await search("ab", items: [item, app])
        select(item)
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "wf abc")

        let sibling = TestSupport.fileItem("abc.txt2")
        await search("abc.txt", items: [file, sibling])
        #expect(viewModel.results.count == 2)
        select(file)
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "abc.txt", "이미 같으면 그대로")
        #expect(viewModel.selectedResult?.id == sibling.id, "↓ 와 같다")
    }

    @Test func tabKeepsDescriptiveTitlesAndMovesDownInstead() async {
        // 웹 검색 키워드 항목: 제목("네이버에서 “사과” 검색")을 채우지 않는다
        await search("n 사과", items: [])
        #expect(viewModel.handle(.autocomplete).isHandled)
        #expect(viewModel.query == "n 사과")

        // Fallback 목록: Tab 은 다음 엔진으로 (질의는 그대로)
        await search("zzqx", items: [])
        #expect(viewModel.coordinator.isShowingFallback)
        #expect(viewModel.results.count >= 2)
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "zzqx")
        #expect(viewModel.selectedIndex == 1)

        // 클립보드 기록 항목: 내용을 질의에 넣지 않는다
        await search("abc", items: [clip, file])
        select(clip)
        _ = viewModel.handle(.autocomplete)
        #expect(viewModel.query == "abc")
        #expect(viewModel.selectedResult?.id == file.id)

        #expect(!LauncherViewModel.autocompletesTitle(clip, mode: .default, isKeywordItem: false, isFallback: false))
        #expect(LauncherViewModel.autocompletesTitle(file, mode: .files, isKeywordItem: false, isFallback: false))
        #expect(!LauncherViewModel.autocompletesTitle(file, mode: .default, isKeywordItem: false, isFallback: true))
        #expect(!LauncherViewModel.autocompletesTitle(calculation, mode: .default, isKeywordItem: true, isFallback: false), "계산기 같은 명령 항목")
        #expect(!LauncherViewModel.autocompletesTitle(file, mode: .keyword("caf"), isKeywordItem: true, isFallback: false), "키워드 명령의 설명형 제목")
        #expect(LauncherViewModel.autocompletesTitle(workflow, mode: .keyword("wf"), isKeywordItem: true, isFallback: false), "워크플로 항목만 키워드 모드에서 채운다")
    }

    @Test func autocompletePrefixRules() {
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: "abc", mode: .default, text: "abc")) == "")
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: "open 보고", mode: .files, text: "보고")) == "open ")
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: " 보고", mode: .files, text: "보고")) == " ")
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: "open ", mode: .files, text: "")) == "open ")
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: "caf 1h", mode: .keyword("caf"), text: "1h")) == "caf ")
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: "caf", mode: .keyword("caf"), text: "")) == "caf ", "키워드만 쳤으면 띄어 쓴다")
        #expect(LauncherViewModel.autocompletePrefix(of: ParsedQuery(raw: ">ls", mode: .keyword(">"), text: "ls")) == ">")
    }

    // MARK: - ⌃↩ 웹 검색

    @Test func controlReturnSearchesTypedQueryRegardlessOfSelection() async {
        await search("abc", items: [app, file])
        _ = viewModel.handle(.moveDown)
        let effect = viewModel.handle(.submit(.control_))
        #expect(effect.performed?.actionID == "openURL")
        #expect(effect.performed?.itemID == "web:naver", "첫 번째 Fallback")
        if case .perform(_, let item) = effect {
            #expect(item.payload[WebSearchPayload.url]?.contains("abc") == true)
        }
        // 홀드 힌트도 웹 검색 문구
        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "네이버에서 “abc” 검색", shortcut: "⌃↩"))
        _ = viewModel.handle(.modifiersChanged(.plain))
    }

    @Test func controlReturnUsesParsedTextAndLeavesKeywordModeAndWebItemsAlone() async {
        // 파일 모드: 접두 `open ` 을 뺀 검색어로
        await search("open ab", items: [file])
        let files = viewModel.handle(.submit(.control_))
        #expect(files.performed?.itemID == "web:naver")
        if case .perform(_, let item) = files {
            let url = item.payload[WebSearchPayload.url] ?? ""
            #expect(url.hasSuffix("query=ab"), Comment(rawValue: url))
        }

        // 웹 검색 키워드 모드('n 사과'): 그 엔진의 항목을 그대로 연다 (키워드째 네이버로 보내지 않는다). ⌃ 힌트도 없다.
        await search("n 사과", items: [])
        #expect(viewModel.selectedResult?.item.kind == .webSearch)
        let keyword = viewModel.handle(.submit(.control_))
        #expect(keyword.performed?.itemID == "web:naver")
        if case .perform(_, let item) = keyword {
            #expect(item.payload[WebSearchPayload.url]?.contains("search.naver.com") == true)
            #expect(item.payload[WebSearchPayload.url]?.contains("n%20") != true)
        }
        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == nil)
        _ = viewModel.handle(.modifiersChanged(.plain))

        // 결과가 없어 Fallback 이 보일 때도 고른 엔진
        await search("zzqx", items: [])
        #expect(viewModel.coordinator.isShowingFallback)
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.handle(.submit(.control_)).performed?.itemID == "web:google")
    }

    @Test func controlReturnFallsBackToTerminalWhenSettingIsOff() async {
        settings.controlReturnWebSearch = false
        await search("abc", items: [file, app])
        select(file)
        #expect(viewModel.handle(.submit(.control_)).performed?.actionID == "terminal")
        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "터미널에서 열기", shortcut: "⌃↩"))
        _ = viewModel.handle(.modifiersChanged(.plain))
        // 앱(터미널 액션 없음)에서는 기본 액션으로
        select(app)
        #expect(viewModel.handle(.submit(.control_)).performed?.actionID == "open")
    }

    @Test func controlReturnWithoutQueryOrFallbackUsesNormalMapping() async {
        // 글자가 없으면 할 일이 없다 (오류도 없다)
        #expect(viewModel.handle(.submit(.control_)).isHandled)
        #expect(viewModel.errorMessage == nil)

        // Fallback 엔진이 하나도 없으면 평소 ⌃↩ 매핑(파일은 터미널에서 열기)과 힌트
        settings.webSearchEngines = settings.webSearchEngines.map { engine in
            var engine = engine
            engine.isFallback = false
            return engine
        }
        await search("abc", items: [file])
        #expect(viewModel.handle(.submit(.control_)).performed?.actionID == "terminal")
        _ = viewModel.handle(.modifiersChanged(.control_))
        #expect(viewModel.selectedRowHint == RowHint(subtitle: "터미널에서 열기", shortcut: "⌃↩"))
        _ = viewModel.handle(.modifiersChanged(.plain))
    }

    // MARK: - ⌘, ⌘O ⌘⎋

    @Test func commandCommaOpensSettingsAndCommandEscapeHidesFromAnyMode() async {
        if case .openSettings = viewModel.handle(.openSettings) {} else { Issue.record("⌘, 는 설정 창") }
        await search("abc", items: [file])
        _ = viewModel.handle(.openActions)
        #expect(viewModel.mode.isActions)
        #expect(viewModel.handle(.cancelAll).isHide, "액션 목록이 열려 있어도 ⌘⎋ 는 바로 닫는다")
    }

    @Test func commandOOpensSelectedItemWithOpenActionOrShowsError() async {
        await search("abc", items: [file, contact])
        select(file)
        #expect(viewModel.handle(.openSelected).performed?.actionID == "open")
        select(contact)
        #expect(viewModel.handle(.openSelected).isHandled)
        #expect(viewModel.errorMessage == "기본 앱으로 열 수 있는 항목이 아닙니다.")
        // 액션 목록에서도 대상 항목
        select(file)
        _ = viewModel.handle(.openActions)
        for _ in 0..<3 { _ = viewModel.handle(.moveDown) }
        #expect(viewModel.handle(.openSelected).performed?.actionID == "open")
    }

    // MARK: - fn⌫ 클립 삭제

    @Test func deleteForwardRemovesClipboardItemInPlaceAndIgnoresOthers() async {
        await search("abc", items: [clip, file])
        let effect = viewModel.handle(.deleteSelected)
        guard case .performInPlace(let action, let item) = effect else {
            Issue.record("클립 항목의 fn⌫ 는 제자리 삭제여야 한다: \(effect)")
            return
        }
        #expect(action.id == "clipboardDelete")
        #expect(item.id == clip.id)
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.handle(.deleteSelected).isIgnored, "파일에서는 필드의 앞으로 지우기")
        #expect(viewModel.handle(.cancel).isHide)
        #expect(viewModel.handle(.deleteSelected).isIgnored)
    }

    @Test func refreshResultsKeepsRowIndexSoNextItemGetsSelected() async {
        let other = SearchItem(id: "clip:10", title: "abc clip 2", kind: .clipboard, payload: [ClipboardPayload.entryID: "10"], kindPriority: 50)
        var first = clip
        first.kindPriority = 60
        await search("abc", items: [first, other, file])
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.selectedResult?.id == other.id)
        // 두 번째 항목을 지운 뒤 다시 검색: 같은 줄 번호의 다음 항목(파일)이 선택된다
        fast.respond = { _ in [first, self.file] }
        viewModel.refreshResults()
        await TestSupport.waitUntil("재검색") { viewModel.coordinator.pendingProviders == 0 && viewModel.results.count == 2 }
        #expect(viewModel.selectedIndex == 1)
        #expect(viewModel.selectedResult?.id == file.id)
        #expect(viewModel.query == "abc")
    }

    // MARK: - 입력 기록

    @Test func upArrowOnEmptyFieldCyclesHistoryAndDownReturnsToEmpty() async {
        settings.queryHistory.record("둘째")
        settings.queryHistory.record("첫째")
        fast.respond = { _ in [self.file] }
        #expect(viewModel.handle(.moveUp).isHandled)
        #expect(viewModel.query == "첫째")
        _ = viewModel.handle(.moveUp)
        #expect(viewModel.query == "둘째")
        _ = viewModel.handle(.moveUp)
        #expect(viewModel.query == "둘째", "가장 오래된 기록에서 멈춘다")
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.query == "첫째")
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.query == "", "맨 최근 다음은 빈 검색창")
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.query == "")

        // 꺼낸 글자를 고치면 기록 탐색이 끝나고 ↓ 는 결과 선택
        _ = viewModel.handle(.moveUp)
        viewModel.fieldTextChanged("첫째a")
        await TestSupport.waitUntil("검색 완료") { viewModel.coordinator.pendingProviders == 0 && viewModel.results.count == 1 }
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.query == "첫째a")
        #expect(viewModel.selectedIndex == 0)
    }

    @Test func historyIsNotBrowsedWhileTypingOrWhenDisabled() async {
        settings.queryHistory.record("첫째")
        await search("abc", items: [file, app])
        _ = viewModel.handle(.moveDown)
        #expect(viewModel.selectedIndex == 1)
        _ = viewModel.handle(.moveUp)
        #expect(viewModel.query == "abc", "글자가 있으면 ↑ 는 선택 이동")
        #expect(viewModel.selectedIndex == 0)

        viewModel.reset()
        settings.storeQueryHistory = false
        #expect(viewModel.handle(.moveUp).isHandled)
        #expect(viewModel.query == "")
    }

    @Test func settingsPersistHistoryInTheirOwnDefaults() {
        let defaults = TestSupport.makeDefaults("history")
        defer { defaults.cleanup() }
        let store = SettingsStore(defaults: defaults.defaults)
        #expect(store.storeQueryHistory && store.restoreLastQuery && store.controlReturnWebSearch && store.controlTapShowsActions && !store.fnShowsActions)
        store.queryHistory.record(" 보고서")
        store.queryHistory.record("abc")
        let reloaded = SettingsStore(defaults: defaults.defaults)
        #expect(reloaded.queryHistory.entries == ["abc", " 보고서"], "앞 공백(파일 모드)이 그대로 남는다")
        #expect(reloaded.queryHistory.latest(within: 300) == "abc")
        reloaded.queryHistory.clear()
        #expect(SettingsStore(defaults: defaults.defaults).queryHistory.isEmpty)

        // 저장을 끄면 쌓인 기록도 지운다
        store.queryHistory.record("secret")
        store.storeQueryHistory = false
        #expect(store.queryHistory.isEmpty)
        #expect(SettingsStore(defaults: defaults.defaults).queryHistory.isEmpty)
        #expect(!SettingsStore(defaults: defaults.defaults).storeQueryHistory)
    }

    @Test func keywordProviderIDIdentifiesPrivateKeywordModes() {
        let coordinator = viewModel.coordinator
        #expect(coordinator.keywordProviderID(for: "n") == "web")
        #expect(coordinator.keywordProviderID(for: "G") == "web")
        #expect(coordinator.keywordProviderID(for: "zzz") == nil)
        // 사용자 정의 명령 인자와 1Password 검색어도 입력 기록에 남기지 않는다
        #expect(LauncherController.privateKeywordProviderIDs == ["clipboard", "terminal", "workflows", "customCommands", "onePassword"])
    }

    // MARK: - fn⌫ 의 필드 매핑

    @Test func deleteForwardReachesViewModelOnlyAtCaretEndWithForwardDeleteKey() throws {
        var commands: [LauncherCommand] = []
        let field = LauncherTextField()
        let view = SearchFieldView(
            field: field, text: "", placeholder: "톡톡", palette: LauncherTextPalette(tone: nil, shadow: false),
            onTextChange: { _ in }, onCommand: { commands.append($0); return true }
        )
        let coordinator = view.makeCoordinator()
        coordinator.isForwardDeleteKey = { true }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 60), styleMask: [.borderless], backing: .buffered, defer: false)
        field.frame = window.contentView?.bounds ?? .zero
        window.contentView?.addSubview(field)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.string = "clip 회의록"
        let deleteForward = #selector(NSResponder.deleteForward(_:))

        editor.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(!coordinator.control(field, textView: editor, doCommandBy: deleteForward), "글 가운데의 캐럿: 필드가 지운다")
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(!coordinator.control(field, textView: editor, doCommandBy: deleteForward), "글자 선택 중: 필드가 지운다")
        #expect(commands.isEmpty)

        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        #expect(coordinator.control(field, textView: editor, doCommandBy: deleteForward))
        #expect(commands == [.deleteSelected])

        // ⌃D 도 deleteForward: 로 오지만 앞으로 지우기 키가 아니므로 필드의 몫
        coordinator.isForwardDeleteKey = { false }
        #expect(!coordinator.control(field, textView: editor, doCommandBy: deleteForward))
        #expect(commands.count == 1)
        window.orderOut(nil)
    }

    // MARK: - 액션 목록 파일 미리보기

    @Test func actionListPreviewAppliesToFilesOnlyAndFollowsSetting() async {
        let image = SearchItem(id: "file:/tmp/toktok-tests/a.png", title: "a.png", kind: .image, path: "/tmp/toktok-tests/a.png", kindPriority: 40)
        await search("a", items: [image, app])
        #expect(!viewModel.showsActionPreview, "결과 목록에서는 없다")
        select(image)
        _ = viewModel.handle(.openActions)
        #expect(viewModel.showsActionPreview)
        if case .actions(_, let list, _) = viewModel.mode {
            let expected = Theme.searchBarHeight + Theme.dividerThickness + Theme.actionPreviewHeaderHeight
                + CGFloat(min(list.count, viewModel.visibleRowLimit)) * Theme.actionRowHeight + Theme.listVerticalPadding
            #expect(viewModel.preferredHeight == expected)
        }
        _ = viewModel.handle(.closeActions)

        select(app)
        _ = viewModel.handle(.openActions)
        #expect(!viewModel.showsActionPreview, "앱은 아이콘으로 충분하다")
        _ = viewModel.handle(.closeActions)

        settings.actionListPreviews = false
        select(image)
        _ = viewModel.handle(.openActions)
        #expect(!viewModel.showsActionPreview)

        #expect(LauncherViewModel.canPreview(file))
        #expect(!LauncherViewModel.canPreview(contact))
        #expect(!LauncherViewModel.canPreview(SearchItem(id: "folder:1", title: "f", kind: .folder, path: "/tmp")))
        #expect(!LauncherViewModel.canPreview(SearchItem(id: "doc:1", title: "d", kind: .document)))
    }

    @Test func thumbnailCacheGeneratesQuickLookImageForPNG() async throws {
        let png = try SampleFiles.makePNG(in: directory)
        let thumbnail = try #require(await ThumbnailCache.shared.thumbnail(forPath: png.path, size: Theme.actionPreviewSize))
        #expect(thumbnail.size.width > 0 && thumbnail.size.height > 0)
        #expect(thumbnail.size.width <= Theme.actionPreviewSize.width + 1)
        let cachedAgain = await ThumbnailCache.shared.thumbnail(forPath: png.path, size: Theme.actionPreviewSize)
        #expect(cachedAgain === thumbnail, "같은 경로·크기·파일은 캐시에서")
        let missing = await ThumbnailCache.shared.thumbnail(forPath: directory.appending(path: "없음.png").path, size: Theme.actionPreviewSize)
        #expect(missing == nil)

        // 파일이 바뀌면(수정 시각) 키가 달라져 다시 만든다
        let before = try #require(ThumbnailCache.cacheKey(for: png, size: Theme.actionPreviewSize))
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: png.path)
        let after = try #require(ThumbnailCache.cacheKey(for: png, size: Theme.actionPreviewSize))
        #expect(before != after)
        let regenerated = try #require(await ThumbnailCache.shared.thumbnail(forPath: png.path, size: Theme.actionPreviewSize))
        #expect(regenerated !== thumbnail)
        #expect(ThumbnailCache.cacheKey(for: png, size: CGSize(width: 10, height: 10)) != after, "요청 크기도 키에 든다")
        #expect(ThumbnailCache.cacheKey(for: directory.appending(path: "없음.png"), size: Theme.actionPreviewSize) == nil)
    }

    // MARK: - Quick Look 의 quicklookurl

    @Test func quickLookPrefersWorkflowFilePathAndSkipsWebURL() throws {
        let fileURL = directory.appending(path: "preview.txt", directoryHint: .notDirectory)
        try "x".write(to: fileURL, atomically: true, encoding: .utf8)
        #expect(QuickLookController.quickLookFileURL(from: fileURL.path) == fileURL)
        #expect(QuickLookController.quickLookFileURL(from: "file://" + fileURL.path) == fileURL)
        #expect(QuickLookController.quickLookFileURL(from: "https://example.com/a.png") == nil)
        #expect(QuickLookController.quickLookFileURL(from: directory.appending(path: "없음.txt").path) == nil)
        #expect(QuickLookController.quickLookFileURL(from: "") == nil)
        #expect(QuickLookController.quickLookFileURL(from: nil) == nil)

        var current: SearchItem?
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        let controller = QuickLookController(panel: panel) { current }
        current = SearchItem(id: "wf:q", title: "q", kind: .other, path: file.path, payload: [WorkflowPayload.quickLookURL: fileURL.path])
        #expect(controller.selectedURL() == fileURL, "quicklookurl 파일이 먼저")
        current = SearchItem(id: "wf:w", title: "w", kind: .other, path: fileURL.path, payload: [WorkflowPayload.quickLookURL: "https://example.com"])
        // 웹 주소는 웹 미리보기 패널로 (workflows-2): 파일 미리보기 대상은 없다
        #expect(controller.selectedURL() == nil, "웹 주소가 항목 경로보다 먼저")
        #expect(controller.selectedTarget() == .web(URL(string: "https://example.com")!))
        current = SearchItem(id: "wf:n", title: "n", kind: .other, payload: [WorkflowPayload.quickLookURL: "https://example.com"])
        #expect(controller.selectedURL() == nil)
    }
}
