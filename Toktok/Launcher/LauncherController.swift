import AppKit
import ToktokCore

/// F-02 검색창의 창 관리자. 패널 생성/표시/숨김, 디스플레이 선택과 위치, 키 입력 라우팅, 액션 실행.
///
/// 계약:
/// - `toggle()` 은 보이면 숨기고 아니면 보인다. `show()` 는 현재 마우스가 있는 디스플레이의 상단 중앙(가시 영역 높이의 약 20% 지점)에 패널을 띄우고 입력 포커스를 준다. 앱을 활성화하지 않는다 (nonactivating).
/// - Esc, 포커스 이탈(resignKey) 시 숨긴다. 숨길 때 질의를 비운다 (설정으로 유지 옵션은 나중).
/// - ↑/↓ 선택 이동, ↩ 기본 액션, ⌘↩/⌥↩ 수정키 액션, → 액션 목록 열기, ← 또는 Esc 로 액션 목록 닫기, Tab 은 ↓ 와 같음.
/// - 액션이 성공하면 실행 시점의 질의로 학습을 기록하고 패널을 숨긴다. 실패하면 패널 안에 짧은 오류 문구를 보여준다.
/// - 사용 통계(F-54): 패널이 실제로 열릴 때 호출 경로(더블 탭/메뉴/훅)를, 액션이 성공하면 항목 종류별 카테고리를 `statistics` 에 기록한다.
@MainActor
final class LauncherController {
    /// 패널을 연 경로 (사용 통계 카테고리)
    enum Invocation {
        case doubleTap
        case menu
        case hook
        /// 클립보드 뷰어 전역 핫키 (`ClipboardHotkeyController`)
        case clipboardHotkey
        /// 런처 호출 핫키 (키 조합, `ToktokHotkeys.launcher`)
        case launcherHotkey
        /// 스니펫 뷰어 핫키 (`ToktokHotkeys.snippetViewer`)
        case snippetHotkey
        /// 워크플로가 연 런처 (`WorkflowLauncherBridge`)
        case workflow
        /// 선택 항목 액션 핫키 (Universal Actions, `ToktokHotkeys.universalActions`)
        case universalActionsHotkey

        var usageCategory: UsageCategory {
            switch self {
            case .doubleTap: return .panelDoubleTap
            case .menu: return .panelMenu
            case .hook: return .panelHook
            case .clipboardHotkey: return .panelClipboardHotkey
            case .launcherHotkey: return .panelLauncherHotkey
            case .snippetHotkey: return .panelSnippetHotkey
            case .workflow: return .panelWorkflow
            case .universalActionsHotkey: return .panelUniversalActionsHotkey
            }
        }
    }

    let coordinator: SearchCoordinator
    let actions: ActionRegistry
    let usageStore: UsageStore
    let settings: SettingsStore
    /// 사용 통계 기록 (nil 이면 기록하지 않는다. 테스트용)
    let statistics: UsageStatistics?

    private let viewModel: LauncherViewModel
    private let searchField = LauncherTextField()
    private let panel: LauncherPanel

    /// show() 이후 hide() 전까지 true. resignKey → hide 재진입을 막는 데도 쓴다.
    private var isShown = false
    /// 패널을 열 때마다 1씩 늘어난다. 늦게 끝난 액션이 새로 연 패널을 건드리지 않게 한다.
    private var sessionID = 0
    /// 지금 세션에서 실행 중인 액션이 있으면 그 세션 번호. 실행 중에는 같은 세션의 ↩ 를 무시하고,
    /// 패널이 먼저 가려져도(액션이 다른 앱을 활성화) 학습 기록이 끝날 때까지 질의를 지우지 않는다.
    private var runningActionSession: Int?

    /// 패널을 띄운 화면의 가시 영역과 그 안의 패널 가로 위치. 높이가 바뀌어도 윗변은 그대로 둔다.
    private var visibleFrame: CGRect = .zero
    private var anchorTop: CGFloat = 0
    private var originX: CGFloat = 0
    private var panelWidth: CGFloat = 0
    /// 마지막으로 요청한 패널 높이 (애니메이션 중에는 panel.frame 이 중간값이라 따로 둔다)
    private var targetHeight: CGFloat = 0
    /// ⇧ 탭 / ⌘Y 미리보기 (QuickLookController.swift)
    private var quickLook: QuickLookController?
    /// 클립 미리보기 임시 파일: 보일 때 쓰기를 허용(true), 숨길 때 막고 지운다(false). 테스트는 기록하는 클로저를 넣는다.
    private let setPreviewFilesActive: @MainActor (Bool) -> Void
    /// 워크플로 연결의 "Don't close"(vitoclose) 요청을 한 번 꺼낸다 (WorkflowLauncherBridge). 테스트는 따로 만든 통로를 넣는다.
    private let consumeKeepOpenRequest: @MainActor () -> Bool
    /// 런처가 닫힌 뒤(또는 다시 연 뒤) 끝난 액션의 실패를 알리는 곳 (제목, 문구). 앱은 사용자 알림, 테스트는 기록하는 가짜.
    private let notifyFailure: @MainActor (_ title: String, _ message: String) -> Void

    init(
        coordinator: SearchCoordinator,
        actions: ActionRegistry,
        usageStore: UsageStore,
        settings: SettingsStore,
        statistics: UsageStatistics? = nil,
        setPreviewFilesActive: @escaping @MainActor (Bool) -> Void = { ClipboardPreviewFiles.shared.setActive($0) },
        consumeKeepOpenRequest: @escaping @MainActor () -> Bool = { WorkflowLauncherBridge.shared.consumeKeepOpenRequest() },
        notifyFailure: @escaping @MainActor (_ title: String, _ message: String) -> Void = LauncherController.postFailureNotification
    ) {
        self.coordinator = coordinator
        self.actions = actions
        self.usageStore = usageStore
        self.settings = settings
        self.statistics = statistics
        self.setPreviewFilesActive = setPreviewFilesActive
        self.consumeKeepOpenRequest = consumeKeepOpenRequest
        self.notifyFailure = notifyFailure
        viewModel = LauncherViewModel(coordinator: coordinator, registry: actions, settings: settings)
        panel = LauncherPanel(width: CGFloat(settings.panelWidth))

        panel.setRootView(LauncherView(
            model: viewModel,
            searchField: searchField,
            onCommand: { [weak self] command in self?.handle(command) ?? false }
        ))
        panel.commandHandler = { [weak self] command in self?.handle(command) ?? false }
        panel.controlTapOpensActions = { [settings] in settings.controlTapShowsActions }
        panel.fnOpensActions = { [settings] in settings.fnShowsActions }
        panel.onResignKey = { [weak self] in
            DebugLog.log("panel resignKey → hide (key#\(NSApp.keyWindow?.windowNumber ?? -1) active=\(NSApp.isActive) panelVisible=\(self?.panel.isVisible ?? false))")
            self?.hide()
        }

        // 첫 호출 지연을 줄이려고 SwiftUI 계층을 미리 한 번 배치해 둔다 (N-01).
        panel.contentView?.layoutSubtreeIfNeeded()
        observePreferredHeight()
        installKeyWindowTracing()
        quickLook = QuickLookController(panel: panel) { [weak self] in self?.viewModel.selectedResult?.item }
    }

    /// 문제 추적: 이 앱의 어떤 창이 key 가 되고 잃는지 기록한다 (패널이 예기치 않게 닫히는 원인 추적용).
    private func installKeyWindowTracing() {
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didBecomeMainNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let window = note.object as? NSWindow else { return }
                let panelNumber = self?.panel.windowNumber ?? -1
                let children = self?.panel.childWindows?.map { "\(type(of: $0))#\($0.windowNumber)" } ?? []
                DebugLog.log("\(name.rawValue.replacingOccurrences(of: "NSWindow", with: "")) \(type(of: window))#\(window.windowNumber) level=\(window.level.rawValue) visible=\(window.isVisible) panel#\(panelNumber) key#\(NSApp.keyWindow?.windowNumber ?? -1) children=\(children)")
            }
        }
    }

    var isVisible: Bool {
        isShown && panel.isVisible
    }

    /// `query` 를 주면 마지막 입력을 되살리지 않고 그 글자로 연다 (이미 보이면 질의만 바꾼다). 캐럿은 끝에 두어 바로 이어 칠 수 있다.
    func show(source: Invocation = .hook, query initialQuery: String? = nil) {
        DebugLog.log("show() isShown=\(self.isShown) visible=\(self.panel.isVisible) source=\(source)")
        var restored = false
        if !isShown {
            sessionID += 1
            resetState()
            statistics?.record(source.usageCategory)
            setPreviewFilesActive(true)
            if initialQuery == nil { restored = restoreRecentQuery() }
        }
        if let initialQuery {
            // 필드를 먼저 채운다 (restoreRecentQuery 와 같은 이유)
            searchField.stringValue = initialQuery
            viewModel.setQuery(initialQuery)
        }
        place()
        panel.orderFrontRegardless()
        panel.makeKey()
        panel.makeFirstResponder(searchField)
        isShown = true
        // 되살린 마지막 입력은 전체 선택: 바로 타이핑하면 덮어쓰고, ↩ 는 그 결과를 실행한다
        if restored { searchField.currentEditor()?.selectAll(nil) }
        if let initialQuery {
            searchField.currentEditor()?.selectedRange = NSRange(location: (initialQuery as NSString).length, length: 0)
        }
    }

    /// 검색창 캐럿을 맨 앞으로 (워크플로 'Show Alfred' 핫키의 왼쪽 커서, workflows-8)
    func placeCaretAtStart() {
        searchField.currentEditor()?.selectedRange = NSRange(location: 0, length: 0)
    }

    /// Universal Actions 핫키 (UniversalActions.swift): 빈 검색창으로 열고 선택의 액션 목록을 바로 보인다. 고른 것이 없으면 안내 문구만.
    func showUniversalActions(_ selection: UniversalSelection) {
        show(source: .universalActionsHotkey, query: "")
        viewModel.showUniversalActions(selection)
    }

    /// 지금 검색창의 글자 (클립보드 핫키가 뷰어가 열려 있는지 판단하는 데 쓴다)
    var currentQuery: String {
        viewModel.query
    }

    /// 테스트용: 검색 필드(NSTextField)에 보이는 글자
    var searchFieldText: String {
        searchField.stringValue
    }

    /// 5분 안에 되살린 마지막 입력. 손대지 않고 닫으면 다시 기록하지 않는다 (5분 창이 끝없이 늘어나지 않게).
    private var restoredQuery: String?
    /// 이 세션의 질의가 클립보드·선택 텍스트에서 왔다 (워크플로 'Show Alfred' 핫키): 입력 기록에 남기지 않는다
    private var isSensitiveSession = false

    /// 워크플로가 클립보드·선택 텍스트로 연 세션이라고 표시한다 (다음에 닫을 때까지)
    func markSensitiveSession() {
        isSensitiveSession = true
    }
    /// 입력 기록에 남기지 않는 키워드 모드의 프로바이더: 클립보드 기록(clip/cb), 터미널 명령(>), 워크플로 인자
    static let privateKeywordProviderIDs: Set<String> = ["clipboard", "terminal", "workflows", "customCommands", "onePassword"]

    /// 마지막 입력 뒤 5분 안에 다시 열면 그 입력을 검색창에 되살린다 (설정 `restoreLastQuery`). 되살렸으면 true.
    private func restoreRecentQuery() -> Bool {
        guard settings.storeQueryHistory, settings.restoreLastQuery,
              let last = settings.queryHistory.latest(within: QueryHistory.restoreWindow) else { return false }
        // 필드를 먼저 채운다: SwiftUI 가 뷰 모델의 글자를 필드에 반영하며 캐럿을 끝으로 옮기지 않게 (전체 선택을 지키려고)
        searchField.stringValue = last
        viewModel.setQuery(last)
        restoredQuery = last
        return true
    }

    /// 닫힐 때 입력한 글자를 원문 그대로 기록에 남긴다 (설정 `storeQueryHistory`). 기록 여부는 `QueryHistory.shouldRecord`:
    /// 공백만·되살린 글자 그대로·너무 긴 입력·비공개 키워드 모드(clip/cb, >, 워크플로)는 남기지 않는다.
    private func recordQueryForHistory() {
        guard settings.storeQueryHistory, !isSensitiveSession else { return }
        let raw = viewModel.query
        let isPrivate = isPrivateKeywordMode(coordinator.query)
        guard QueryHistory.shouldRecord(raw, restored: restoredQuery, isPrivateKeywordMode: isPrivate) else { return }
        settings.queryHistory.record(raw)
    }

    /// 파싱된 질의가 비공개 키워드 모드인지 (키워드를 가진 프로바이더가 `privateKeywordProviderIDs` 에 들면)
    private func isPrivateKeywordMode(_ parsed: ParsedQuery) -> Bool {
        guard let keyword = parsed.keyword, let providerID = coordinator.keywordProviderID(for: keyword) else { return false }
        return Self.privateKeywordProviderIDs.contains(providerID)
    }

    func hide() {
        DebugLog.log("hide() isShown=\(self.isShown) query=\(DebugLog.sensitive(self.viewModel.query))")
        guard isShown else { return }
        isShown = false
        recordQueryForHistory()
        quickLook?.close()
        // Quick Look·→ 미리보기용으로 임시 폴더에 쓴 클립 텍스트를 지우고, 다시 보일 때까지 쓰지 않게 한다
        // (숨긴 뒤 늦게 도는 썸네일 작업이 다시 쓰지 않게)
        setPreviewFilesActive(false)
        panel.orderOut(nil)
        // 실행 중인 액션이 있으면 학습 기록(coordinator.query 를 읽는다)이 끝난 뒤에 비운다.
        if runningActionSession != sessionID {
            resetState()
        }
    }

    func toggle(source: Invocation = .hook) {
        if isVisible { hide() } else { show(source: source) }
    }

    /// 검색어를 프로그램으로 설정한다 (개발 훅, 나중에 "선택 텍스트로 검색" 같은 기능용).
    func setQuery(_ text: String) {
        DebugLog.log("setQuery(\(DebugLog.sensitive(text)))")
        viewModel.setQuery(text)
    }

    /// 키 입력 없이 런처 명령을 넣는다 (개발 훅: 스크롤·수정키 힌트 확인용). 처리했으면 true.
    @discardableResult
    func inject(_ command: LauncherCommand) -> Bool {
        DebugLog.log("inject(\(command))")
        return handle(command)
    }

    /// 개발용: 선택·힌트·스크롤 상태 한 줄 (스냅샷 보고서용). 스크롤 값은 SwiftUI ScrollView 를 받치는 NSScrollView 에서 읽는다.
    var debugState: String {
        var line = "selected=\(viewModel.selectedIndex) results=\(viewModel.results.count) visibleRows=\(viewModel.visibleRowLimit) held=\(viewModel.heldTrigger.keyCapLabel)"
        if let hint = viewModel.selectedRowHint { line += " hint=\"\(hint.subtitle)\" shortcut=\(hint.shortcut)" }
        if let card = viewModel.contactCardState {
            line += " card=\"\(card.card.name)\" fields=\(card.visibleFields.count)/\(card.card.fields.count) field=\(card.selectedField?.id ?? "-") filter=\"\(card.filter)\""
        }
        if let scrollView = panel.contentView.flatMap(Self.findScrollView) {
            let offset = scrollView.contentView.bounds.origin.y
            let documentHeight = scrollView.documentView?.frame.height ?? 0
            line += " scroll=\(Int(offset))/\(Int(documentHeight)) viewport=\(Int(scrollView.contentView.bounds.height))"
        }
        return line
    }

    private static func findScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) { return found }
        }
        return nil
    }

    /// 개발용: 패널을 PNG 로 저장한다. 화면 픽셀(유리 포함)을 먼저 시도하고, 안 되면 뷰 계층 캐시(유리 없음)로 대신한다.
    @discardableResult
    func writeSnapshot(to url: URL) -> Bool {
        if panel.isVisible, WindowSnapshot.write(panel, to: url) { return true }
        guard let contentView = panel.contentView else { return false }
        contentView.layoutSubtreeIfNeeded()
        let bounds = contentView.bounds
        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else { return false }
        contentView.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: url)
            return true
        } catch {
            return false
        }
    }

    // MARK: - 명령

    /// 키·마우스 명령을 뷰 모델에 넘기고, 결과에 따라 창을 닫거나 액션을 실행한다. 처리했으면 true.
    private func handle(_ command: LauncherCommand) -> Bool {
        switch viewModel.handle(command) {
        case .ignored:
            return false
        case .handled:
            return true
        case .hide:
            hide()
            return true
        case .perform(let action, let item):
            perform(action, on: item)
            return true
        case .openContactCard(let item):
            openContactCard(for: item)
            return true
        case .copyText(let text):
            Pasteboard.copy(text)
            viewModel.showNotice("복사됨")
            return true
        case .openSettings:
            hide()
            SettingsWindowController.shared.show()
            return true
        case .performInPlace(let action, let item):
            performInPlace(action, on: item)
            return true
        case .togglePreview:
            quickLook?.toggle()
            return true
        }
    }

    /// 패널을 닫지 않는 액션 (클립보드 항목 삭제): 성공하면 같은 질의로 다시 검색해 지운 자리의 다음 항목이 선택되게 한다. 실패는 검색창에 보인다.
    private func performInPlace(_ action: any ItemAction, on item: SearchItem) {
        let session = sessionID
        Task { [weak self] in
            do {
                try await action.perform(item)
                guard let self, session == self.sessionID, self.isShown else { return }
                self.viewModel.refreshResults()
            } catch {
                guard let self, session == self.sessionID, self.isShown else { return }
                self.viewModel.showError(error.localizedDescription)
            }
        }
    }

    /// ↩ 연락처 카드 (F-07): 상세(이메일·전화·주소·생일·URL·사진)를 지금 읽어 뷰 모델에 넘긴다 (검색 때는 읽지 않는다).
    /// 읽지 못하면(권한 없음, 연락처 삭제됨) 카드 이전의 기본 동작인 연락처 앱에서 보기로 대신한다.
    private func openContactCard(for item: SearchItem) {
        let session = sessionID
        let identifier = item.payload[ContactPayload.contactID] ?? ""
        Task { [weak self] in
            let card = await ContactCardLoader.load(identifier: identifier)
            guard let self, session == self.sessionID, self.isShown else { return }
            if let card {
                self.viewModel.showContactCard(card, for: item)
            } else if let fallback = self.actions.actions.first(where: { $0.id == ShowInContactsAction.actionID }), fallback.canHandle(item) {
                // 항목 ID(contact:<식별자>:<번호>)는 전화번호를 담으므로 로그에는 연락처 식별자만 (리뷰 G 26)
                DebugLog.log("contact card unavailable for contact \(identifier) (contacts \(ContactsAccess.statusDescription)) → Contacts app")
                self.perform(fallback, on: item)
            } else {
                self.viewModel.showError("연락처를 읽을 수 없습니다.")
            }
        }
    }

    /// 액션을 실행한다 (테스트도 이 경로로 부른다).
    /// 변환·도구(진행을 알리는 파일 액션)는 휠과 같은 ConversionRunner 로: 진행·결과·오류를 HUD 로 보이고, HUD 를 눌러 취소할 수 있고,
    /// 앱이 끝날 때 함께 취소된다. 실행 전 시트·폴더 고르기가 key 를 가져가 검색창이 닫혀도 결과와 오류는 HUD 에 남는다 (SEC-B-9).
    func perform(_ action: any ItemAction, on item: SearchItem) {
        guard runningActionSession != sessionID else { return }
        let session = sessionID
        // 학습 질의는 랭킹이 쓰는 키와 같아야 한다 (키워드만 친 질의는 그 키워드, 파일 모드는 "open 검색어", 키워드 항목은 질의 없음)
        let queryText = coordinator.learningQuery(for: item)
        runningActionSession = session
        _ = consumeKeepOpenRequest() // 런처 밖(핫키 체인)에서 남은 창 유지 요청은 이 액션의 것이 아니다
        let title = action.title
        if let progressTargets = Self.progressTargets(for: action, item: item) {
            let anchor = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
            ConversionRunner.run(progressTargets.action, on: progressTargets.urls, near: anchor) { [weak self] failure in
                self?.finishAction(on: item, title: title, query: queryText, session: session, failure: failure, failureShownElsewhere: true)
            }
            return
        }
        // 오래 걸릴 수 있는 액션(휴지통 비우기·다크 모드·터미널 명령)은 시작할 때 닫는다: 기다리는 동안 새로 친 창이
        // 끝나는 순간 함께 닫히지 않게. 실패는 알림으로 (리뷰 G 7·25)
        if isShown, action.closesLauncherBeforeRunning(item) { hide() }
        let recordsUsage = action.recordsUsage
        Task { [weak self] in
            do {
                try await action.perform(item)
                self?.finishAction(on: item, title: title, query: queryText, session: session, failure: nil, recordsUsage: recordsUsage)
            } catch {
                self?.finishAction(on: item, title: title, query: queryText, session: session, failure: error)
            }
        }
    }

    /// 테스트용: 패널을 띄우지 않고 런처를 다시 연 것처럼 새 세션을 시작한다 (show 는 키 입력을 가져간다)
    func beginNewSessionForTesting() {
        sessionID += 1
    }

    /// 실패를 사용자에게 보일지: 취소(작업 취소, 대화상자·확인 창 취소)와 HUD 가 이미 보인 실패는 보이지 않는다
    static func shouldShowError(_ failure: Error?, shownElsewhere: Bool) -> Bool {
        guard let failure, !shownElsewhere else { return false }
        return !(failure is CancellationError) && !(failure is ConfirmationPrompt.Cancelled)
    }

    /// 앱의 실패 알림. 테스트 host 에서는 보내지 않는다 (설치본과 같은 번들 ID 로 알림 권한을 묻거나 큰 글자를 띄우지 않게).
    static func postFailureNotification(title: String, message: String) {
        guard !AppDataLocation.isHostingTests else { return }
        failureNotifier.post(title: title, body: message)
    }

    private static let failureNotifier = UserNotifier(identifierPrefix: "toktok.action")

    /// 런처가 닫혔거나 다시 열린 뒤 끝난 실패: 알림과 로그로 (전에는 조용히 버려졌다, 리뷰 G 7·9·12)
    private func reportFailureAfterClose(_ failure: Error, title: String) {
        let message = failure.localizedDescription
        DebugLog.log("action '\(title)' failed after the launcher closed: \(DebugLog.sensitive(message))")
        notifyFailure(title, message)
    }

    /// 진행을 알리는 파일 액션(변환·도구)으로 HUD 와 함께 실행할 대상. 파일 버퍼 액션이면 버퍼의 모든 파일(FileBuffer.swift),
    /// 아니면 항목의 파일 하나. 진행을 알리는 액션이 아니면 nil (보통 실행).
    static func progressTargets(for action: any ItemAction, item: SearchItem) -> (action: any ProgressReportingFileAction, urls: [URL])? {
        if let buffered = action as? BufferedFileAction {
            guard let file = buffered.base as? any ProgressReportingFileAction else { return nil }
            return (file, buffered.urls)
        }
        if let file = action as? any ProgressReportingFileAction, let url = item.url { return (file, [url]) }
        return nil
    }

    /// 실행한 항목을 학습 기록에 남길지. 파일 버퍼 항목과 Universal Actions 의 고른 글자 항목은 검색 결과가 아니라 남기지 않는다 (통계는 남긴다).
    static func recordsUsage(of item: SearchItem) -> Bool {
        !FileBuffer.isBufferItem(item) && !UniversalTextActions.isTextItem(item)
    }

    /// `failureShownElsewhere`: 오류를 이미 HUD 가 보였다 (검색창에 다시 보이지 않고 닫기만 한다).
    /// `recordsUsage`: 액션이 학습을 남기지 않는다고 했으면(기록 지우기) false.
    private func finishAction(
        on item: SearchItem, title: String, query: String, session: Int, failure: Error?, failureShownElsewhere: Bool = false, recordsUsage: Bool = true
    ) {
        let keepsOpen = consumeKeepOpenRequest() && failure == nil
        let showsError = Self.shouldShowError(failure, shownElsewhere: failureShownElsewhere)
        // 학습 기록은 실행 시점의 질의로, 패널을 다시 열었더라도 남긴다 (F-05 2차). 파일 버퍼 항목은 검색 결과가 아니라 남기지 않는다.
        if failure == nil {
            if recordsUsage, Self.recordsUsage(of: item) { usageStore.record(itemID: item.id, query: query) }
            statistics?.record(UsageCategory.forAction(on: item.kind))
        }
        // 그 사이 패널을 다시 열었다면 새 세션은 건드리지 않는다 (실패는 알림으로).
        guard session == sessionID else {
            if showsError, let failure { reportFailureAfterClose(failure, title: title) }
            return
        }
        runningActionSession = nil
        // 사용자가 액션 안의 대화상자(폴더 선택, 크기 지정, 확인 창)를 취소한 것은 오류가 아니다: 조용히 돌아온다.
        if showsError, let failure {
            guard isShown else {
                reportFailureAfterClose(failure, title: title)
                resetState()
                return
            }
            viewModel.showError(failure.localizedDescription)
            // 줄을 클릭해 실행했다면 포커스가 필드를 떠났을 수 있다. 계속 키보드로 쓸 수 있게 돌려놓는다.
            if searchField.currentEditor() == nil {
                panel.makeFirstResponder(searchField)
            }
            return
        }
        if isShown, keepsOpen {
            // 워크플로 "Don't close": 닫지 않고 같은 질의로 다시 검색하고 검색창에 포커스를 둔다 (workflows-15)
            _ = viewModel.handle(.closeActions)
            viewModel.refreshResults()
            panel.makeFirstResponder(searchField)
        } else if isShown {
            hide()
        } else {
            resetState()
        }
    }

    /// 테스트용: 검색창에 보이는 오류 문구
    var shownErrorMessage: String? {
        viewModel.errorMessage
    }

    /// 검색어, 결과, 선택, 모드, 오류를 비운다. 필드도 바로 비워 다음 표시 첫 프레임에 이전 글자가 보이지 않게 한다.
    private func resetState() {
        viewModel.reset()
        searchField.stringValue = ""
        restoredQuery = nil
        isSensitiveSession = false
    }

    // MARK: - 위치와 크기

    /// 마우스가 있는 화면의 상단 중앙에 패널을 놓는다.
    private func place() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else { return }

        let visible = screen.visibleFrame
        visibleFrame = visible
        panelWidth = min(CGFloat(settings.panelWidth), visible.width - 2 * Theme.screenMargin).rounded()
        originX = (visible.midX - panelWidth / 2).rounded()
        anchorTop = (visible.maxY - visible.height * Theme.topOffsetRatio).rounded()
        targetHeight = clampedHeight(viewModel.preferredHeight)
        panel.setFrame(frame(height: targetHeight), display: true)
    }

    /// 뷰 모델이 원하는 높이가 바뀔 때마다(결과 수, 모드, 오류 문구) 패널 높이를 맞춘다.
    private func observePreferredHeight() {
        let heights = Observations { [weak self] in
            self?.viewModel.preferredHeight ?? Theme.searchBarHeight
        }
        Task { [weak self] in
            for await height in heights {
                self?.resize(toPreferred: height)
            }
        }
    }

    /// 윗변을 고정한 채 0.12초 애니메이션으로 높이를 바꾼다.
    private func resize(toPreferred preferred: CGFloat) {
        guard isShown else { return }
        let height = clampedHeight(preferred)
        guard abs(height - targetHeight) >= 0.5 else { return }
        targetHeight = height
        let newFrame = frame(height: height)
        let panel = self.panel
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Theme.resizeDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(newFrame, display: true)
        } completionHandler: {
            // 투명 창의 그림자는 모양에서 계산되므로 크기가 바뀐 뒤 다시 계산하게 한다.
            MainActor.assumeIsolated { panel.invalidateShadow() }
        }
    }

    /// 화면 아래로 넘치지 않게 자른 높이 (최소 검색창 높이)
    private func clampedHeight(_ preferred: CGFloat) -> CGFloat {
        let available = anchorTop - visibleFrame.minY - Theme.screenMargin
        return min(preferred, max(Theme.searchBarHeight, available)).rounded()
    }

    private func frame(height: CGFloat) -> NSRect {
        NSRect(x: originX, y: anchorTop - height, width: panelWidth, height: height)
    }
}

extension LauncherController: UniversalActionsPresenting {}
