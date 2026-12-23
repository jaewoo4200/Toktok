import Foundation
import Observation
import ToktokCore

/// 검색창이 컨트롤러에 넘기는 사용자 의도. 키 입력(텍스트 필드, 패널)과 마우스 클릭이 모두 이 값으로 바뀐다.
enum LauncherCommand: Equatable {
    /// ↑, ⇧Tab
    case moveUp
    /// ↓, Tab
    case moveDown
    /// PageUp: 보이는 줄 수만큼 위로
    case pageUp
    /// PageDown: 보이는 줄 수만큼 아래로
    case pageDown
    /// Home: 맨 위 (⌘↑ 는 `browseParent`, 탐색 중이 아니면 같다)
    case moveToFirst
    /// End: 맨 아래 (⌘↓ 는 `browseInto`, 폴더·파일이 아니면 같다)
    case moveToLast
    /// ⌘↓: 선택한 폴더(파일이면 그 폴더)의 탐색을 시작한다. 경로가 없는 항목·결과 목록 밖에서는 `moveToLast`.
    case browseInto
    /// ⌘↑: 탐색 중이면 상위 폴더로. 아니면 `moveToFirst`.
    case browseParent
    /// ⌥⌘/: 마지막으로 탐색한 폴더로 돌아간다 (`previous` 키워드와 같다)
    case browsePrevious
    /// ⌘⇧I: 미리보기(Quick Look) 창 켜기·끄기 (⇧ 탭·⌘Y 와 같다)
    case togglePreview
    /// ⌥↑ ⌥↓ ⌥← ⌥→ ⌥⌫: 파일 버퍼 (results-nav-8)
    case buffer(FileBufferCommand)
    /// ↩ (수정키 조합 포함)
    case submit(ActionTrigger)
    /// Esc
    case cancel
    /// → (캐럿이 입력 끝에 있을 때)
    case openActions
    /// ←
    case closeActions
    /// ⌘1…⌘9 또는 결과 줄 클릭: 그 줄을 선택하고 기본 액션 실행 (0 기반)
    case activateRow(Int)
    /// 액션 목록의 줄 클릭: 그 액션 실행 (0 기반)
    case activateAction(Int)
    /// 수정키 상태가 바뀜 (flagsChanged). 눌려 있는 조합을 넘긴다 (아무것도 없으면 `.plain`).
    case modifiersChanged(ActionTrigger)
    /// ⌘L: 선택한 결과(결과가 없으면 입력한 글자)를 큰 글자로
    case largeType
    /// Tab: 선택 항목에 자동완성 문자열(`payload["autocomplete"]`)이 있으면 검색창에 채우고, 없으면 ↓ 와 같다 (Alfred 워크플로 호환)
    case autocomplete
    /// ⌘C (검색창에 선택한 글자가 없을 때): 선택한 결과 복사 — 워크플로 text.copy → arg, 파일·앱·폴더는 경로, 계산은 값, 연락처는 번호,
    /// 웹 검색·북마크는 URL, 그 밖에는 제목. 연락처 카드에서는 선택한 항목 값. 패널은 닫지 않는다.
    case copy
    /// ⌫: 연락처 카드에서 걸러내기 글자가 비어 있으면 카드를 닫고 결과 목록으로. 그 밖에는 무시해 필드가 지운다.
    case deleteBackward
    /// ⌘,: 설정 창 열기 (런처는 닫는다)
    case openSettings
    /// ⌘O: 선택 항목을 기본 앱으로 열기 (기본 액션이 열기가 아닌 항목에서도)
    case openSelected
    /// ⌘⎋: 쌓인 모드(액션 목록, 연락처 카드)와 상관없이 바로 닫기
    case cancelAll
    /// fn⌫(앞으로 지우기): 클립보드·URL 기록 항목이면 그 항목만 지우고 같은 질의로 다시 검색한다 (패널은 열린 채). 그 밖에는 무시.
    case deleteSelected
    /// ⌘S: 클립보드 텍스트 항목이면 그 내용으로 새 스니펫을 만들어 설정 창에서 연다. 그 밖에는 무시.
    case saveAsSnippet
    /// ⌘1…⌘9 (0 기반 번호): 결과 목록에서는 맨 위 안내 줄(`listHeaderPayloadKey`)을 빼고 센 줄, 그 밖에는 `activateRow` 와 같다
    case activateShortcut(Int)
}

/// 파일 버퍼 명령 (⌥ + 화살표·⌫). 버퍼가 비어 있거나 넣을 항목이 없으면 무시돼 필드의 기본 동작(단어 단위 캐럿 이동·지우기)이 된다.
enum FileBufferCommand: Equatable {
    /// ⌥↑: 선택한 항목을 넣거나 뺀다
    case toggle
    /// ⌥↓: 넣고 다음 줄로
    case addAndAdvance
    /// ⌥←: 마지막에 넣은 항목을 뺀다
    case removeLast
    /// ⌥→: 버퍼 전체에 액션 목록
    case showActions
    /// ⌥⌫: 비운다
    case clear
}

/// 뷰 모델이 명령을 처리한 결과. AppKit 이 필요한 일(창 숨김, 액션 실행)은 컨트롤러가 맡는다.
enum LauncherEffect {
    /// 뷰 모델이 할 일이 없다. 텍스트 필드의 기본 동작(캐럿 이동 등)에 맡긴다.
    case ignored
    /// 뷰 모델 안에서 처리했다 (선택 이동, 모드 전환 등)
    case handled
    /// 패널을 닫는다
    case hide
    /// 항목에 액션을 실행한다
    case perform(any ItemAction, item: SearchItem)
    /// 연락처 카드를 연다: 컨트롤러가 상세(이메일·전화·주소·생일·사진)를 읽어 `LauncherViewModel.showContactCard(_:for:)` 로 넘긴다.
    /// 읽지 못하면(권한 없음, 연락처 삭제됨) 연락처 앱에서 보기로 대신한다.
    case openContactCard(item: SearchItem)
    /// 글자를 클립보드에 쓴다 (⌘C 결과 복사). 패널은 닫지 않고 "복사됨" 을 잠깐 보인다.
    case copyText(String)
    /// 설정 창을 연다 (런처는 닫는다)
    case openSettings
    /// 액션을 실행하되 패널을 닫지 않고, 성공하면 같은 질의로 다시 검색한다 (클립보드 항목 삭제). 학습·통계에는 남기지 않는다.
    case performInPlace(any ItemAction, item: SearchItem)
    /// 미리보기(Quick Look) 창을 켜거나 끈다
    case togglePreview
}

/// 수정키를 누르고 있을 때 선택된 줄에 대신 보여줄 부제와 단축키 표기 (Alfred 의 수정키 홀드 힌트)
struct RowHint: Equatable {
    /// 예: "Finder에서 보기", "경로 복사 · /Users/me/보고서.txt"
    var subtitle: String
    /// 예: "⌘↩"
    var shortcut: String
}

/// 런처 화면 상태와 AppKit 이 필요 없는 모든 판단 (선택, 모드, 오류 문구, 패널 높이, 수정키 힌트).
///
/// - 결과 목록은 `SearchCoordinator.results` 를 그대로 읽는다 (둘 다 @Observable 이라 SwiftUI 가 함께 추적한다).
/// - 선택은 항상 결과 범위 안으로 맞춘 값으로 읽힌다. 사용자가 아래로 옮겨 고른 항목은 결과가 스트리밍으로 재정렬돼도 따라간다.
/// - 결과는 `settings.maxRankedResults` 개까지 들어오고, 패널에는 `visibleRowLimit` 줄만 보인다. 선택이 보이는 범위를 벗어나면 뷰가 따라 스크롤한다.
/// - 새 질의의 첫 결과가 오기 전(`coordinator.resultsAreCurrent == false`)에는 이전 질의의 목록이 잠시 보일 수 있다. 그동안 ↩·⌘N·→·Tab 은
///   그 목록에 손대지 않는다 (이전 질의의 항목이 새 질의의 선택으로 실행·학습되지 않게).
@MainActor
@Observable
final class LauncherViewModel {
    /// payload 키: Tab(또는 무효 항목의 ↩)으로 검색창에 채울 전체 문자열 (워크플로 스크립트 필터의 autocomplete)
    nonisolated static let autocompletePayloadKey = "autocomplete"
    /// fn⌫ 로 그 자리에서 지우는 액션 (클립보드 기록, URL 기록)
    static let inPlaceDeleteActionIDs: Set<String> = ["clipboardDelete", URLHistoryDeleteAction.actionID]
    /// payload 키: "1" 이면 ↩ 로 실행하지 않는다 (자동완성 문자열이 있으면 그걸로 채운다)
    nonisolated static let invalidPayloadKey = "invalid"

    /// ↩ 조합이 향하는 항목: 결과 목록에서는 선택한 줄, 액션 목록·연락처 카드에서는 그 화면이 묶인 항목
    private var submitTargetItem: SearchItem? {
        switch mode {
        case .results: return selectedResult?.item
        case .actions(let ranked, _, _): return ranked.item
        case .contactCard(let ranked, _): return ranked.item
        }
    }

    enum Mode {
        /// 결과 목록
        case results
        /// → 로 연 액션 목록. 열 때의 항목에 묶여 있어 결과가 바뀌어도 대상이 바뀌지 않는다.
        case actions(item: RankedSearchItem, list: [any ItemAction], selected: Int)
        /// ↩ 로 연 연락처 카드 (SPEC F-07 카드). 항목에 묶여 있어 결과가 바뀌어도 대상이 바뀌지 않는다. 검색창의 글자는 카드 항목 걸러내기가 된다.
        case contactCard(item: RankedSearchItem, state: ContactCardState)

        var isActions: Bool {
            if case .actions = self { return true }
            return false
        }

        var isContactCard: Bool {
            if case .contactCard = self { return true }
            return false
        }
    }

    private(set) var query = ""
    private(set) var mode: Mode = .results
    /// 검색창 글을 바꿔 넣는 규칙: 계산식 뒤에 `=` 를 치면 결과로 바꿔 이어 계산한다 (F-12, `CalculatorProvider.continuedQuery`).
    /// 셋째 인자는 코디네이터의 전체 키워드 (다른 기능의 키워드 질의는 바꾸지 않게). 테스트는 기능 설정만 갈아 끼운다.
    @ObservationIgnored var rewriteQuery: @MainActor (_ previous: String, _ current: String, _ keywords: Set<String>) -> String? = {
        CalculatorProvider.continuedQuery(previous: $0, current: $1, otherKeywords: $2)
    }
    /// 검색창 아래에 잠깐 보이는 오류 문구 (2.5초 뒤 사라진다)
    private(set) var errorMessage: String?
    /// 검색창 아래에 잠깐 보이는 안내 문구 ("복사됨"). 오류 문구와 같은 자리, 같은 시간.
    private(set) var noticeMessage: String?
    /// 지금 눌려 있는 수정키 조합 (패널의 flagsChanged). 결과 목록에서 선택된 줄의 부제·단축키를 그 조합의 액션으로 바꾼다.
    private(set) var heldTrigger: ActionTrigger = .plain

    let coordinator: SearchCoordinator
    let registry: ActionRegistry
    let settings: SettingsStore
    /// 연락처 카드 항목의 ↩ 설정 (테스트는 별도 도메인을 넘긴다)
    let integrations: IntegrationSettings

    /// 사용자가 고른 줄 번호 (결과 범위로 맞추기 전 값)
    private var requestedIndex = 0
    /// 사용자가 맨 위가 아닌 줄을 골랐을 때 그 항목 ID. 결과가 재정렬되면 이 항목을 따라간다.
    private var pinnedItemID: String?
    @ObservationIgnored private var errorTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    /// 빈 검색창에서 ↑ 로 꺼내 보고 있는 입력 기록의 번호 (0 이 가장 최근). 글자를 고치면 nil.
    @ObservationIgnored private var historyIndex: Int?
    /// 액션 목록에서 들어간 묶음들 (← 로 돌아갈 목록과 선택)
    @ObservationIgnored private var actionMenuStack: [(list: [any ItemAction], selected: Int)] = []
    /// 비동기 묶음(최근 문서)에 들어가며 보인 '불러오는 중…' 줄. 결과가 왔을 때 아직 이 줄이 보이면 목록을 바꾼다.
    @ObservationIgnored private var loadingNotice: ActionListNotice?
    /// 지금 액션 목록의 실행할 수 없는 이유 (변환 도구 확인은 디스크를 보므로 한 번만 계산한다). 목록이 새로 정해질 때마다 비운다
    /// (`invalidateUnavailableReasons`: 목록을 열고·들어가고·나올 때와 reset). 다시 열면 그사이 바뀐 도구 설치·메일 설정이 반영된다.
    @ObservationIgnored private var unavailableReasonCache: (itemID: String, reasons: [String: String])?
    /// ↩ 로 카드 열기를 요청한 항목. 컨트롤러가 상세를 읽어 오는 사이 질의가 바뀌면 지워져, 늦게 온 카드는 버린다.
    @ObservationIgnored private var pendingCard: RankedSearchItem?
    /// → 로 액션 목록을 열기 전의 카드 (← 나 Esc 로 돌아올 곳)
    @ObservationIgnored private var cardBehindActions: (item: RankedSearchItem, state: ContactCardState)?
    /// Universal Actions 로 연 액션 목록인지 (검색 결과 없이 바로 연 목록): 첫 단계의 ←·Esc 는 결과 목록이 아니라 패널을 닫는다.
    /// `showUniversalActions` 가 켜고, 입력이 바뀌거나 결과에서 → 로 목록을 열거나 닫으면 끈다.
    var actionListClosesPanel = false
    /// 파일 버퍼 (⌥↑ 등, LauncherViewModel+FileBrowse.swift 만 바꾼다). 결과 줄의 버퍼 표시가 읽는다. 런처를 닫으면 비운다.
    var fileBuffer = FileBuffer()

    init(coordinator: SearchCoordinator, registry: ActionRegistry, settings: SettingsStore, integrations: IntegrationSettings = .shared) {
        self.coordinator = coordinator
        self.registry = registry
        self.settings = settings
        self.integrations = integrations
    }

    // MARK: - 읽기

    var results: [RankedSearchItem] { coordinator.results }

    /// 선택된 결과 줄. 결과가 바뀌어도 항상 0..<results.count 안의 값이다 (결과가 없으면 0).
    var selectedIndex: Int {
        get {
            let results = self.results
            guard !results.isEmpty else { return 0 }
            if let pinnedItemID, let index = results.firstIndex(where: { $0.id == pinnedItemID }) {
                return index
            }
            let index = min(max(requestedIndex, 0), results.count - 1)
            // 처음 선택은 맨 위 안내 줄 다음 줄 (클립보드 뷰어: ↩ = 가장 최근 클립). 안내 줄은 ↑ 로 고르면 고정된다 (`select`).
            return index == 0 ? min(leadingHeaderCount, results.count - 1) : index
        }
        set { select(newValue) }
    }

    /// payload 키: 목록 맨 위 안내 줄 표식 ("1"). 처음 선택과 ⌘N 번호에서 건너뛴다 (클립보드 뷰어의 '모든 스니펫').
    static let listHeaderPayloadKey = "listHeader"

    /// 결과 맨 앞의 안내 줄 수 (0 또는 1). 결과 목록 모드에서만 센다.
    var leadingHeaderCount: Int {
        guard case .results = mode, results.first?.item.payload[Self.listHeaderPayloadKey] == "1" else { return 0 }
        return 1
    }

    var selectedResult: RankedSearchItem? {
        let results = self.results
        return results.isEmpty ? nil : results[selectedIndex]
    }

    /// 결과가 있는데 아직 끝나지 않은 프로바이더가 있으면 true (검색창 오른쪽 진행 표시)
    var isSearching: Bool {
        coordinator.pendingProviders > 0 && !results.isEmpty
    }

    /// 목록에 한 번에 보이는 최대 줄 수 (패널 높이). PageUp/PageDown 의 한 페이지이기도 하다.
    var visibleRowLimit: Int { max(1, settings.maxResults) }

    /// 파일 검색 모드인지 (앞 공백, `open `/`find `). 검색창의 모드 표시에 쓴다.
    var isFileMode: Bool { coordinator.query.mode == .files }

    /// 빈 검색창에서 공백(또는 `open `)만 쳐서 파일 검색 모드에 들어갔고 아직 검색어가 없을 때 안내 줄을 보여준다 (Alfred 의 "Open File…" 에 해당).
    var showsFileModeHint: Bool {
        guard case .results = mode else { return false }
        return isFileMode && coordinator.query.text.isEmpty && results.isEmpty
    }

    // MARK: - 연락처 카드 (읽기)

    /// 검색 필드에 보이는 글자: 연락처 카드에서는 항목 걸러내기 글자, 그 밖에는 검색어. 카드를 닫으면 검색어가 돌아온다.
    var fieldText: String {
        if case .contactCard(_, let state) = mode { return state.filter }
        return query
    }

    /// 검색 필드의 자리표시 글자
    var fieldPlaceholder: String {
        mode.isContactCard ? "글자를 쳐서 항목 고르기" : "톡톡"
    }

    var contactCardState: ContactCardState? {
        if case .contactCard(_, let state) = mode { return state }
        return nil
    }

    /// 카드 바닥 안내 줄: 선택 항목 종류에 맞춰 "↩ 이메일 보내기 · ⌘C 복사 · ⌘L 크게 보기 · ⌘↩ 연락처 앱" 식으로 바뀐다.
    var contactCardHint: String? {
        guard case .contactCard(_, let state) = mode else { return nil }
        guard let action = state.selectedField.map(integrations.contactFieldPreferences.choice(for:)) else { return "맞는 항목이 없습니다 · ⌫ 로 지우기" }
        var parts = ["↩ " + action.title]
        if action != .copy { parts.append("⌘C 복사") }
        parts.append("⌘L 크게 보기")
        parts.append("⌘↩ 연락처 앱")
        return parts.joined(separator: " · ")
    }

    /// 카드 항목 영역의 최대 높이 (결과 목록의 최대 높이와 같다). 넘치면 카드 안에서 스크롤.
    var contactCardMaxFieldsHeight: CGFloat {
        CGFloat(visibleRowLimit) * Theme.resultRowHeight
    }

    // MARK: - 액션 목록 미리보기

    /// → 액션 목록의 머리에 파일 미리보기를 보이는지 (설정 `actionListPreviews`, 문서·이미지·텍스트 파일과 클립보드 기록 항목만)
    var showsActionPreview: Bool {
        guard case .actions(let ranked, _, _) = mode, settings.actionListPreviews else { return false }
        return Self.canPreview(ranked.item)
    }

    /// 썸네일을 만들 수 있는 항목: 경로가 있는 일반 파일·이미지·텍스트·문서 (앱·폴더·연락처 등은 아이콘으로 충분하다),
    /// 클립보드 기록 항목(이미지·텍스트·파일. `ClipboardPreviewFiles.canPreview`, 안내 줄 제외)
    static func canPreview(_ item: SearchItem) -> Bool {
        if item.kind == .clipboard { return ClipboardPreviewFiles.canPreview(item) }
        guard let path = item.path, !path.isEmpty else { return false }
        switch item.kind {
        case .file, .image, .textFile, .document: return true
        default: return false
        }
    }

    /// 수정키를 누르고 있을 때 선택된 결과 줄에 보여줄 힌트. 그 조합에 매핑된 액션이 이 항목을 처리할 수 있을 때만 (ActionRegistry 의 trigger 매핑).
    /// 결과 종류마다 다른 액션이 매핑돼 있어도(파일 ⌘↩ Finder, 연락처 ⌘↩ 문자) 맞게 나온다.
    var selectedRowHint: RowHint? {
        guard case .results = mode, heldTrigger != .plain, let ranked = selectedResult else { return nil }
        // ⌃↩ = 입력한 글자를 웹 검색 (설정, Alfred 방식): "네이버에서 “…” 검색". 항목 고유 ⌃ 동작·키워드 모드·글자 없음이면 평소 매핑.
        if heldTrigger == .control_, let item = controlReturnItem(for: ranked.item) {
            return RowHint(subtitle: item.title, shortcut: "⌃↩")
        }
        guard let action = registry.triggeredAction(for: ranked.item, trigger: heldTrigger) else { return nil }
        var subtitle = action.title
        if let detail = action.holdHint(for: ranked.item), !detail.isEmpty {
            subtitle += " · " + detail
        }
        return RowHint(subtitle: subtitle, shortcut: heldTrigger.keyCapLabel + "↩")
    }

    /// 현재 상태를 다 보여주는 패널 높이. 보이는 줄 수까지만 커지고 컨트롤러가 화면 크기에 맞춰 한 번 더 자른다.
    var preferredHeight: CGFloat {
        var height = Theme.searchBarHeight
        if errorMessage != nil || noticeMessage != nil { height += Theme.errorBannerHeight }
        switch mode {
        case .results:
            // 검색이 끝나기 전에는 직전에 끝난 검색의 줄 수 아래로 줄이지 않는다 (키 입력마다 앱 결과가 먼저 와서 패널이 접혔다 펴지는 것을 막는다)
            var rows = min(results.count, visibleRowLimit)
            if coordinator.pendingProviders > 0 {
                rows = max(rows, min(coordinator.lastSettledResultCount, visibleRowLimit))
            }
            if rows > 0 {
                height += Theme.dividerThickness
                    + CGFloat(rows) * Theme.resultRowHeight
                    + Theme.listVerticalPadding
            } else if showsFileModeHint {
                height += Theme.dividerThickness + Theme.resultRowHeight + Theme.listVerticalPadding
            }
        case .actions(_, let list, _):
            height += Theme.dividerThickness
                + (showsActionPreview ? Theme.actionPreviewHeaderHeight : Theme.actionHeaderHeight)
                + CGFloat(min(list.count, visibleRowLimit)) * Theme.actionRowHeight
                + Theme.listVerticalPadding
        case .contactCard(_, let state):
            height += Theme.dividerThickness
                + Theme.contactCardHeaderHeight
                + min(Theme.contactCardFieldsHeight(state), contactCardMaxFieldsHeight)
                + Theme.listVerticalPadding
                + Theme.contactCardFooterHeight
        }
        return height
    }

    // MARK: - 입력

    /// 검색어가 바뀔 때마다 호출. 즉시 검색하고(코디네이터가 이전 작업을 취소한다) 선택·모드·오류를 초기화한다.
    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        actionListClosesPanel = false
        requestedIndex = 0
        pinnedItemID = nil
        mode = .results
        pendingCard = nil
        cardBehindActions = nil
        historyIndex = nil
        clearError()
        coordinator.search(text)
        recordLastBrowsedFolder()
    }

    /// 같은 질의로 다시 검색한다 (항목을 지운 뒤). 선택 줄 번호는 그대로라 지운 자리의 다음 항목이 선택된다.
    func refreshResults() {
        coordinator.search(query)
    }

    /// 검색 필드의 글자가 바뀔 때 (뷰가 부른다). 연락처 카드에서는 항목 걸러내기, 그 밖에는 검색어.
    func fieldTextChanged(_ text: String) {
        if case .contactCard(let ranked, var state) = mode {
            state.setFilter(text)
            mode = .contactCard(item: ranked, state: state)
            return
        }
        setQuery((text.hasSuffix("=") ? rewriteQuery(query, text, coordinator.allKeywords) : nil) ?? text)
    }

    /// 컨트롤러가 읽어 온 연락처 상세로 카드를 연다. ↩ 로 요청한 항목(`openContactCard`)과 같을 때만 — 그 사이 질의가 바뀌었으면 버린다.
    func showContactCard(_ card: ContactCard, for item: SearchItem) {
        guard let ranked = pendingCard, ranked.id == item.id else { return }
        pendingCard = nil
        cardBehindActions = nil
        actionMenuStack = []
        clearError()
        mode = .contactCard(item: ranked, state: ContactCardState(card: card, phonePreference: settings.contactPhoneAction))
    }

    func handle(_ command: LauncherCommand) -> LauncherEffect {
        switch command {
        case .moveUp:
            if browseHistory(older: true) { return .handled }
            moveSelection(by: -1)
            return .handled

        case .moveDown:
            if browseHistory(older: false) { return .handled }
            moveSelection(by: 1)
            return .handled

        case .pageUp:
            guard hasList else { return .ignored }
            moveSelection(by: -visibleRowLimit)
            return .handled

        case .pageDown:
            guard hasList else { return .ignored }
            moveSelection(by: visibleRowLimit)
            return .handled

        case .moveToFirst:
            guard hasList else { return .ignored }
            moveSelection(by: -Int.max / 2)
            return .handled

        case .moveToLast:
            guard hasList else { return .ignored }
            moveSelection(by: Int.max / 2)
            return .handled

        case .browseInto:
            return browseIntoSelected() ?? handle(.moveToLast)

        case .browseParent:
            return browseToParent() ?? handle(.moveToFirst)

        case .browsePrevious:
            return browsePrevious()

        case .togglePreview:
            return .togglePreview

        case .buffer(let command):
            return handleBuffer(command)

        case .submit(let pressed):
            // fn 은 그 조합에 매인 액션(워크플로 mods 의 fn)이 있는 항목에서만 뜻이 있다: 그 밖에는 fn+↩ 가 ↩ 와 같다
            let trigger = registry.normalizedTrigger(pressed, for: submitTargetItem)
            switch mode {
            case .results:
                // ⌃↩: 어떤 결과가 선택돼 있든 입력한 글자(접두·키워드 뺀 검색어)를 첫 번째 Fallback 웹 검색으로 (설정, Alfred 기본).
                // 항목 고유의 ⌃ 동작(워크플로 ⌃ 연결), 키워드 모드(로컬 전용), 웹 검색 항목, 글자·Fallback 없음이면 평소 매핑으로.
                if trigger == .control_, let webItem = controlReturnItem(for: selectedResult?.item) {
                    return controlReturnSearch(webItem)
                }
                // 이전 질의의 목록이 아직 보이는 틈에는 실행하지 않는다 (새 질의의 첫 결과는 보통 수 ms 안에 온다)
                guard coordinator.resultsAreCurrent, let ranked = selectedResult else { return .handled }
                // 탐색 목록의 폴더: ↩ 는 열지 않고 안으로 (⌘↩·⌘O 는 그대로 Finder·열기)
                if trigger == .plain, let entered = enterBrowsedFolder(ranked.item) { return entered }
                let triggered = trigger == .plain ? nil : registry.triggeredAction(for: ranked.item, trigger: trigger)
                // 무효 항목(워크플로 안내 줄 등): ↩ 는 자동완성 문자열을 채우거나 아무것도 하지 않는다 (Alfred 와 같다).
                // 수정키 조합도 그 조합에 매인 액션이 항목을 열어 주지 않는 한(mods valid) 같다.
                if ranked.item.payload[Self.invalidPayloadKey] == "1", triggered == nil {
                    if trigger == .plain, let text = ranked.item.payload[Self.autocompletePayloadKey] {
                        // 키워드 접두 안내 줄("remi" → remind)을 골라 넘어간 것은 학습에 남긴다: 같은 접두에서 자주 쓰는 워크플로가 위로 온다
                        if WorkflowProvider.isHint(ranked.item) { coordinator.recordSelection(ranked.item) }
                        setQuery(text)
                    }
                    return .handled
                }
                // 워크플로 항목은 수정키 조합에 연결이 없으면 ↩ 기본 실행으로 떨어지지 않는다 (스크립트가 mods 로 막아 둔 경로를 지킨다)
                if trigger != .plain, triggered == nil, WorkflowActions.isWorkflowItem(ranked.item) {
                    showError("\(trigger.keyCapLabel)↩ 에 연결된 동작이 없습니다.")
                    return .handled
                }
                guard let action = triggered ?? registry.defaultAction(for: ranked.item) else {
                    showError("이 항목에 실행할 동작이 없습니다.")
                    return .handled
                }
                return effect(performing: action, on: ranked)
            case .actions(let ranked, let list, let selected):
                // ⌘↩/⌥↩ 는 액션 목록 안에서도 그 단축키에 매인 액션(Finder 에서 보기, 경로 복사)을 실행한다. 줄의 힌트와 일치시키기 위함.
                if trigger != .plain, let mapped = registry.triggeredAction(for: ranked.item, trigger: trigger) {
                    return .perform(mapped, item: ranked.item)
                }
                guard list.indices.contains(selected) else { return .handled }
                if enterActionMenu(at: selected) { return .handled }
                return effect(performing: list[selected], on: ranked)
            case .contactCard(let ranked, let state):
                return submitContactCard(ranked, state, trigger: trigger)
            }

        case .cancel:
            if mode.isActions {
                if closesPanelOnLeave { return .hide }
                leaveActionMenu()
                return .handled
            }
            if mode.isContactCard {
                closeContactCard()
                return .handled
            }
            return .hide

        case .openActions:
            if case .actions(_, _, let selected) = mode {
                // → 는 묶음 액션(변환 ▸ 이미지로 …)이면 그 안으로
                _ = enterActionMenu(at: selected)
                return .handled
            }
            if case .contactCard(let ranked, let state) = mode {
                // 카드에서 → : 카드에서 고른 항목에 맞춘 액션 목록 (전화 항목이면 그 번호로 전화·문자·복사, 이메일이면 이메일 보내기 …). ←/Esc 로 카드에 돌아온다.
                let (target, list) = contactActionList(for: ranked, state: state)
                guard !list.isEmpty else { return .ignored }
                cardBehindActions = (ranked, state)
                actionMenuStack = []
                invalidateUnavailableReasons()
                mode = .actions(item: target, list: list, selected: 0)
                return .handled
            }
            guard coordinator.resultsAreCurrent, let ranked = selectedResult else { return .ignored }
            let list = registry.actions(for: ranked.item)
            guard !list.isEmpty else { return .ignored }
            actionMenuStack = []
            actionListClosesPanel = false
            invalidateUnavailableReasons()
            mode = .actions(item: ranked, list: list, selected: 0)
            return .handled

        case .closeActions:
            guard mode.isActions else { return .ignored }
            if closesPanelOnLeave { return .hide }
            leaveActionMenu()
            return .handled

        case .activateRow(let index):
            // 액션 목록에서는 ⌘N 을 무시한다. 결과 목록의 ⌘N 습관으로 휴지통 같은 액션이 실행되는 사고를 막는다.
            if mode.isActions { return .handled }
            // 연락처 카드에서는 보이는 항목의 순번 (줄 클릭, ⌘N): 그 항목을 고르고 기본 액션
            if case .contactCard(let ranked, var state) = mode {
                guard state.visibleFields.indices.contains(index) else { return .handled }
                state.select(index)
                mode = .contactCard(item: ranked, state: state)
                return handle(.submit(.plain))
            }
            guard coordinator.resultsAreCurrent, results.indices.contains(index) else { return .handled }
            select(index)
            return handle(.submit(.plain))

        case .activateShortcut(let number):
            return handle(.activateRow(number + leadingHeaderCount))

        case .activateAction(let index):
            guard case .actions(let ranked, let list, _) = mode, list.indices.contains(index) else {
                return .handled
            }
            mode = .actions(item: ranked, list: list, selected: index)
            if enterActionMenu(at: index) { return .handled }
            return effect(performing: list[index], on: ranked)

        case .modifiersChanged(let trigger):
            if heldTrigger != trigger { heldTrigger = trigger }
            return .handled
        case .largeType:
            let item: SearchItem
            if case .actions(let ranked, _, _) = mode {
                item = ranked.item
            } else if case .contactCard(_, let state) = mode {
                // 카드에서는 선택한 항목의 값(전화번호, 주소 …)을 크게
                guard let field = state.selectedField else { return .handled }
                item = LargeTypeAction.textItem(field.value)
            } else if let ranked = selectedResult {
                item = ranked.item
            } else {
                let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return .handled }
                item = LargeTypeAction.textItem(text)
            }
            guard let action = registry.actions.first(where: { $0.id == LargeTypeAction.actionID }), action.canHandle(item) else {
                showError("큰 글자가 꺼져 있습니다 (설정 > 기능)")
                return .handled
            }
            return .perform(action, item: item)
        case .autocomplete:
            // Tab: 자동완성 문자열(워크플로)이 있으면 그것, 없으면 제목이 곧 이름인 항목은 제목을 검색창에 (파일 모드 접두·키워드는 유지).
            // 설명형 제목(웹 검색·키워드 명령·Fallback·클립보드)은 ↓. 이미 같으면 ↓.
            guard case .results = mode, coordinator.resultsAreCurrent, let ranked = selectedResult else { return handle(.moveDown) }
            let item = ranked.item
            let text: String
            if let autocomplete = item.payload[Self.autocompletePayloadKey] {
                text = autocomplete
            } else if Self.autocompletesTitle(item, mode: coordinator.query.mode, isKeywordItem: coordinator.isKeywordItem(item), isFallback: coordinator.isShowingFallback) {
                text = Self.autocompletePrefix(of: coordinator.query) + item.title
            } else {
                return handle(.moveDown)
            }
            if text != query {
                setQuery(text)
                return .handled
            }
            return handle(.moveDown)

        case .copy:
            switch mode {
            case .contactCard(_, let state):
                // 결과 줄과 같이 닫지 않고 "복사됨" 만 (이어서 다른 항목을 복사할 수 있게). 학습·통계에는 남기지 않는다. ⌥↩ 는 액션이라 닫힌다.
                guard let field = state.selectedField else { return .handled }
                return .copyText(field.value)
            case .actions(let ranked, _, _):
                return copyEffect(for: ranked.item)
            case .results:
                guard coordinator.resultsAreCurrent, let ranked = selectedResult else { return .ignored }
                return copyEffect(for: ranked.item)
            }

        case .deleteBackward:
            if case .contactCard(_, let state) = mode {
                guard state.isFilterEmpty else { return .ignored }
                closeContactCard()
                return .handled
            }
            // 탐색 중 조각이 비었으면(입력이 `/` 로 끝남) 상위 폴더로. 그 밖에는 필드가 지운다.
            return browseParentOnDelete() ?? .ignored

        case .openSettings:
            return .openSettings

        case .openSelected:
            let item: SearchItem?
            switch mode {
            case .results: item = coordinator.resultsAreCurrent ? selectedResult?.item : nil
            case .actions(let ranked, _, _): item = ranked.item
            case .contactCard(let ranked, _): item = ranked.item
            }
            guard let item else { return .handled }
            guard let open = registry.actions.first(where: { $0.id == "open" }), open.canHandle(item) else {
                showError("기본 앱으로 열 수 있는 항목이 아닙니다.")
                return .handled
            }
            return .perform(open, item: item)

        case .cancelAll:
            return .hide

        case .deleteSelected:
            guard case .results = mode, coordinator.resultsAreCurrent, let ranked = selectedResult,
                  let delete = registry.actions.first(where: { Self.inPlaceDeleteActionIDs.contains($0.id) && $0.canHandle(ranked.item) })
            else { return .ignored }
            return .performInPlace(delete, item: ranked.item)

        case .saveAsSnippet:
            guard case .results = mode, coordinator.resultsAreCurrent, let ranked = selectedResult,
                  let save = registry.actions.first(where: { $0.id == ClipboardSaveAsSnippetAction.actionID }), save.canHandle(ranked.item)
            else { return .ignored }
            return .perform(save, item: ranked.item)
        }
    }

    /// Tab 으로 제목을 채울 항목인지: 제목이 곧 이름인 항목(앱·파일·폴더·연락처·북마크 …)만. 설명형 제목은 ↓ 로 둔다 —
    /// Fallback("네이버에서 “…” 검색"), 웹 검색 항목, 클립보드 기록, 키워드 프로바이더가 순서를 정한 명령 항목(caf, 계산기 …).
    /// 키워드 모드에서는 워크플로 항목(autocomplete 가 없는 스크립트 필터 결과)만 채운다. clip 모드의 클립 내용은 질의에 넣지 않는다.
    static func autocompletesTitle(_ item: SearchItem, mode: QueryMode, isKeywordItem: Bool, isFallback: Bool) -> Bool {
        guard !isFallback, item.kind != .webSearch, item.kind != .clipboard else { return false }
        if case .keyword = mode { return WorkflowActions.isWorkflowItem(item) }
        return !isKeywordItem
    }

    /// Tab 자동완성에서 제목 앞에 남길 접두: 파일 모드의 공백·`'`·`open `·`find `·`in `, 키워드 모드의 "키워드 ". 기본 모드는 없다.
    static func autocompletePrefix(of parsed: ParsedQuery) -> String {
        guard parsed.mode != .default else { return "" }
        let raw = parsed.raw
        let text = parsed.text
        var prefix = raw
        if !text.isEmpty, let range = raw.range(of: text, options: .backwards) {
            prefix = String(raw[..<range.lowerBound])
        }
        // "caf" 처럼 키워드만 쳤으면 띄어 쓴다
        if let last = prefix.last, last.isLetter || last.isNumber { prefix += " " }
        return prefix
    }

    /// ⌘C 로 복사할 글자: 워크플로 text.copy → arg, 파일·앱·폴더는 경로, 계산은 값, 연락처는 번호, 웹 검색·북마크는 URL, 그 밖에는 제목.
    static func copyText(for item: SearchItem) -> String? {
        if WorkflowActions.isWorkflowItem(item) {
            let text = WorkflowCopyTextAction.text(of: item)
            return text.isEmpty ? nil : text
        }
        if let path = item.path, !path.isEmpty { return path }
        switch item.kind {
        case .calculation:
            if let value = item.payload[CalculatorPayload.plain], !value.isEmpty { return value }
        case .contact:
            if let phone = item.payload[ContactPayload.phone], !phone.isEmpty { return PhoneNumber.formatted(phone) }
        default:
            break
        }
        if let url = item.payload[WebSearchPayload.url], !url.isEmpty { return url }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }

    /// 오류 문구를 띄우고 잠시 뒤 지운다. 새 오류가 오면 시간을 다시 잰다. 안내 문구가 떠 있었으면 치운다.
    func showError(_ message: String) {
        clearNotice()
        errorMessage = message
        errorTask?.cancel()
        errorTask = Task { [weak self] in
            try? await Task.sleep(for: Theme.errorDisplayDuration)
            guard !Task.isCancelled else { return }
            self?.errorMessage = nil
        }
    }

    /// 안내 문구("복사됨")를 띄우고 잠시 뒤 지운다. 오류 문구와 같은 자리.
    func showNotice(_ message: String) {
        errorTask?.cancel()
        errorTask = nil
        errorMessage = nil
        noticeMessage = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: Theme.errorDisplayDuration)
            guard !Task.isCancelled else { return }
            self?.noticeMessage = nil
        }
    }

    /// 패널을 닫을 때: 검색어, 결과, 선택, 모드, 오류, 수정키 상태, 파일 버퍼를 모두 비운다.
    func reset() {
        invalidateUnavailableReasons()
        actionListClosesPanel = false
        recordLastBrowsedFolderOnClose()
        fileBuffer = FileBuffer()
        query = ""
        requestedIndex = 0
        pinnedItemID = nil
        mode = .results
        actionMenuStack = []
        pendingCard = nil
        cardBehindActions = nil
        historyIndex = nil
        heldTrigger = .plain
        clearError()
        coordinator.clear()
    }

    // MARK: - 하이라이트

    /// 제목에서 굵게 보일 글자 범위 (Character 오프셋). 매칭된 키가 제목 위에 그대로 겹쳐질 때만 돌려준다:
    /// 제목 자체, 제목의 앞부분(확장자 뺀 파일 이름), 제목의 초성 문자열(글자 수가 같다). 별칭(영문 이름 등)으로 찾았으면 빈 배열.
    static func highlightRanges(for ranked: RankedSearchItem) -> [Range<Int>] {
        let item = ranked.item
        let match = ranked.match
        guard !match.ranges.isEmpty, item.matchKeys.indices.contains(match.keyIndex) else { return [] }
        let key = item.matchKeys[match.keyIndex]
        let title = item.title
        guard key == title || title.hasPrefix(key) || key == Hangul.chosungString(of: title) else { return [] }
        let count = title.count
        return match.ranges.compactMap { range in
            let lower = max(0, range.lowerBound)
            let upper = min(count, range.upperBound)
            return lower < upper ? lower..<upper : nil
        }
    }

    // MARK: - 내부

    /// 액션 실행 효과. 연락처 카드 액션(↩ 기본)은 실행하지 않고 카드를 요청한다 — 액션 목록 뒤에 그 카드가 있으면 바로 돌아간다.
    private func effect(performing action: any ItemAction, on ranked: RankedSearchItem) -> LauncherEffect {
        // 안내 줄('불러오는 중…')은 실행하지 않고, 지금 할 수 없는 액션(변환 도구 없음)은 실행 대신 이유(설치 안내)를 보인다
        if action is ActionListNotice { return .handled }
        if let reason = Self.unavailableReason(of: action, for: ranked.item) {
            showError(reason)
            return .handled
        }
        guard action.id == ShowContactCardAction.actionID else { return .perform(action, item: ranked.item) }
        if let behind = cardBehindActions, behind.item.id == ranked.id {
            actionMenuStack = []
            cardBehindActions = nil
            mode = .contactCard(item: behind.item, state: behind.state)
            return .handled
        }
        pendingCard = ranked
        return .openContactCard(item: ranked.item)
    }

    /// 카드의 ↩: 선택 항목의 기본 액션(이메일·전화/복사·지도·열기·복사). ⌥↩ 는 복사, ⌘↩ 는 연락처 앱에서 보기 (카드 이전의 기본 동작).
    private func submitContactCard(_ ranked: RankedSearchItem, _ state: ContactCardState, trigger: ActionTrigger) -> LauncherEffect {
        if trigger == .command_ {
            guard let action = registry.actions.first(where: { $0.id == ShowInContactsAction.actionID }), action.canHandle(ranked.item) else {
                showError("연락처 앱을 열 수 없습니다.")
                return .handled
            }
            return .perform(action, item: ranked.item)
        }
        guard let field = state.selectedField else {
            showError("맞는 항목이 없습니다. ⌫ 로 글자를 지우세요.")
            return .handled
        }
        let action: ContactFieldChoice = trigger == .option_ ? .copy : integrations.contactFieldPreferences.choice(for: field)
        let hint = trigger == .plain ? "↩" : trigger.keyCapLabel + "↩"
        return .perform(ContactFieldAction(field: field, action: action, shortcutHint: hint), item: ranked.item)
    }

    /// 카드에서 → 로 열 액션 목록과 그 대상. 결과 줄은 번호마다 하나라 payload 의 번호가 카드를 연 줄로 고정돼 있으므로,
    /// 전화 항목을 골랐으면 결과 항목 사본의 phone/dial 을 그 번호로 바꿔 전화·문자·번호 복사가 고른 번호에 실행되게 한다.
    /// 다른 종류(이메일·주소·URL·생일·소셜)는 그 항목의 기본 동작과 복사를 목록 맨 앞에 둔다. 머리의 부제도 고른 항목으로 맞춘다.
    private func contactActionList(for ranked: RankedSearchItem, state: ContactCardState) -> (RankedSearchItem, [any ItemAction]) {
        var target = ranked
        var leading: [any ItemAction] = []
        if let field = state.selectedField {
            target.item.subtitle = field.label.isEmpty ? field.value : "\(field.label) \(field.value)"
            if field.kind == .phone {
                target.item.payload[ContactPayload.phone] = field.value
                target.item.payload[ContactPayload.dial] = field.actionValue
            } else {
                let primary = integrations.contactFieldPreferences.choice(for: field)
                leading.append(ContactFieldAction(field: field, action: primary, shortcutHint: "↩"))
                if primary != .copy { leading.append(ContactFieldAction(field: field, action: .copy, shortcutHint: nil)) }
            }
        }
        return (target, leading + registry.actions(for: target.item))
    }

    /// Esc·빈 ⌫: 카드를 닫고 결과 목록으로 (검색어와 결과는 그대로)
    private func closeContactCard() {
        cardBehindActions = nil
        pendingCard = nil
        mode = .results
    }

    /// ⌃↩ 로 열 웹 검색 항목 (설정 `controlReturnWebSearch`): 접두·키워드를 뺀 검색어(`coordinator.query.text`)로 만든 첫 번째 Fallback.
    /// nil 이면 평소 ⌃↩ 매핑을 쓴다: 설정 꺼짐, 키워드 모드(clip·터미널·워크플로·caf 같은 로컬 명령은 웹으로 보내지 않는다), 웹 검색 항목(그 엔진을 연다),
    /// 항목 고유의 ⌃ 동작이 있을 때(워크플로 ⌃ 연결·mods.ctrl; 파일의 '터미널에서 열기'는 고유 동작으로 보지 않는다), 글자나 Fallback 엔진이 없을 때.
    private func controlReturnItem(for item: SearchItem?) -> SearchItem? {
        guard settings.controlReturnWebSearch else { return nil }
        let parsed = coordinator.query
        if case .keyword = parsed.mode { return nil }
        let text = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let item {
            if item.kind == .webSearch { return nil }
            if let own = registry.triggeredAction(for: item, trigger: .control_), own.id != Self.terminalActionID { return nil }
        }
        return coordinator.fallbackItems(forText: text).first
    }

    /// 파일의 '터미널에서 열기' (⌃↩ 기본 매핑). 웹 검색이 켜져 있으면 ⌃↩ 가 이것 대신 웹 검색을 한다 (→ 액션 목록·휠에는 그대로).
    private static let terminalActionID = "terminal"

    /// ⌃↩: 입력한 글자를 첫 번째 Fallback 웹 검색으로 연다 (항목과 상관없이). 학습은 그 웹 검색 항목으로 남는다.
    private func controlReturnSearch(_ item: SearchItem) -> LauncherEffect {
        guard let action = registry.defaultAction(for: item) else {
            showError("웹 검색 항목을 열 동작이 없습니다.")
            return .handled
        }
        return .perform(action, item: item)
    }

    /// ⌘C: 항목의 복사 문자열을 클립보드로. 클립보드 기록 항목은 그 내용을 복사하는 액션(⌘↩ 와 같다, 패널이 닫힌다).
    private func copyEffect(for item: SearchItem) -> LauncherEffect {
        if item.kind == .clipboard, let copy = registry.actions.first(where: { $0.id == "clipboardCopy" }), copy.canHandle(item) {
            return .perform(copy, item: item)
        }
        guard let text = Self.copyText(for: item) else {
            showError("복사할 내용이 없습니다.")
            return .handled
        }
        return .copyText(text)
    }

    /// 빈 검색창에서 ↑ 는 입력 기록을 하나씩 꺼낸다 (↑ 오래된 쪽, ↓ 최근 쪽, 맨 최근 다음은 빈 검색창). 꺼낸 글자를 고치면 끝난다.
    /// 처리했으면 true (↑↓ 가 결과 선택을 옮기지 않는다).
    private func browseHistory(older: Bool) -> Bool {
        guard case .results = mode, settings.storeQueryHistory else { return false }
        let entries = settings.queryHistory.entries
        if older {
            guard historyIndex != nil || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let next = (historyIndex ?? -1) + 1
            // 가장 오래된 기록에서는 멈춘다. 기록이 없으면 평소대로 (빈 검색창이라 어차피 할 일이 없다)
            guard entries.indices.contains(next) else { return historyIndex != nil }
            setQuery(entries[next])
            historyIndex = next
            return true
        }
        guard let index = historyIndex else { return false }
        let previous = index - 1
        if entries.indices.contains(previous) {
            setQuery(entries[previous])
            historyIndex = previous
        } else {
            setQuery("")
        }
        return true
    }

    private func clearNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        noticeMessage = nil
    }

    /// 맨 윗 단계의 Universal Actions 목록이라 ←·Esc 가 패널을 닫는지
    private var closesPanelOnLeave: Bool {
        actionListClosesPanel && actionMenuStack.isEmpty
    }

    /// 액션 목록 머리 오른쪽의 돌아가기 안내: 결과 목록으로 / 패널 닫기 (Universal Actions 첫 단계)
    var actionListDismissLabel: String {
        closesPanelOnLeave ? "⎋ 닫기" : "← 결과"
    }

    /// 액션 목록 줄이 지금 실행할 수 없는 이유 (외부 변환 도구 없음 등, `FileAction.unavailableReason`). 휠처럼 흐리게 그리고 이유를 보인다.
    /// 파일 버퍼 액션은 버퍼의 모든 파일로 판단한다. 파일 액션이 아니거나 실행할 수 있으면 nil.
    static func unavailableReason(of action: any ItemAction, for item: SearchItem) -> String? {
        if let buffered = action as? BufferedFileAction { return buffered.base.unavailableReason(for: buffered.urls) }
        guard let file = action as? any FileAction, let url = item.url else { return nil }
        return file.unavailableReason(for: [url])
    }

    /// 지금 액션 목록에서 실행할 수 없는 줄의 이유 (액션 ID → 이유). 목록이나 대상이 바뀔 때만 다시 계산한다.
    var actionUnavailableReasons: [String: String] {
        guard case .actions(let ranked, let list, _) = mode else { return [:] }
        if let cache = unavailableReasonCache, cache.itemID == ranked.id { return cache.reasons }
        var reasons: [String: String] = [:]
        for action in list {
            if let reason = Self.unavailableReason(of: action, for: ranked.item) { reasons[action.id] = reason }
        }
        unavailableReasonCache = (ranked.id, reasons)
        return reasons
    }

    /// 액션 목록이 새로 정해질 때: 실행할 수 없는 이유를 다음에 읽을 때 다시 계산한다
    private func invalidateUnavailableReasons() {
        unavailableReasonCache = nil
    }

    /// 액션 목록을 처음부터 연다 (결과 줄의 →, 파일 버퍼의 ⌥→)
    func showActionList(for ranked: RankedSearchItem, list: [any ItemAction]) {
        actionMenuStack = []
        cardBehindActions = nil
        invalidateUnavailableReasons()
        mode = .actions(item: ranked, list: list, selected: 0)
    }

    /// 선택한 액션이 묶음(ItemActionMenu)이면 하위 목록으로 들어간다. 들어갔으면 true.
    /// 비동기 묶음(AsyncItemActionMenu, 최근 문서)은 '불러오는 중…' 줄을 먼저 보이고 결과가 오면 바꾼다 (비면 안내 줄).
    private func enterActionMenu(at index: Int) -> Bool {
        guard case .actions(let ranked, let list, _) = mode, list.indices.contains(index) else { return false }
        if let asyncMenu = list[index] as? any AsyncItemActionMenu {
            let notice = ActionListNotice.loading()
            loadingNotice = notice
            actionMenuStack.append((list, index))
            invalidateUnavailableReasons()
            mode = .actions(item: ranked, list: [notice], selected: 0)
            Task { [weak self] in
                let children = await asyncMenu.loadChildActions(for: ranked.item)
                guard let self, self.loadingNotice === notice, case .actions(_, let shown, _) = self.mode,
                      shown.count == 1, shown[0] === notice else { return }
                self.loadingNotice = nil
                self.invalidateUnavailableReasons()
                self.mode = .actions(item: ranked, list: children.isEmpty ? [ActionListNotice.empty(asyncMenu.emptyChildrenMessage)] : children, selected: 0)
            }
            return true
        }
        guard let menu = list[index] as? any ItemActionMenu else { return false }
        let children = menu.childActions(for: ranked.item)
        guard !children.isEmpty else { return false }
        actionMenuStack.append((list, index))
        invalidateUnavailableReasons()
        mode = .actions(item: ranked, list: children, selected: 0)
        return true
    }

    /// ←·Esc: 묶음 안이면 한 단 위로, 아니면 결과 목록으로 (카드에서 열었으면 그 카드로)
    private func leaveActionMenu() {
        guard case .actions(let ranked, _, _) = mode, let previous = actionMenuStack.popLast() else {
            actionMenuStack = []
            if let behind = cardBehindActions {
                cardBehindActions = nil
                mode = .contactCard(item: behind.item, state: behind.state)
            } else {
                mode = .results
            }
            return
        }
        invalidateUnavailableReasons()
        mode = .actions(item: ranked, list: previous.list, selected: previous.selected)
    }

    /// 지금 모드의 목록에 줄이 하나라도 있는지 (Page/Home/End 명령을 받을지)
    private var hasList: Bool {
        switch mode {
        case .results: return !results.isEmpty
        case .actions(_, let list, _): return !list.isEmpty
        case .contactCard(_, let state): return !state.visibleFields.isEmpty
        }
    }

    private func select(_ index: Int) {
        let results = self.results
        guard !results.isEmpty else {
            requestedIndex = 0
            pinnedItemID = nil
            return
        }
        let clamped = min(max(index, 0), results.count - 1)
        requestedIndex = clamped
        pinnedItemID = clamped > 0 || leadingHeaderCount > 0 ? results[clamped].id : nil
    }

    /// delta 만큼 옮기되 목록 범위 안에서 멈춘다 (넘치는 delta 는 끝으로).
    func moveSelection(by delta: Int) {
        switch mode {
        case .results:
            select(selectedIndex.addingClamped(delta))
        case .actions(let ranked, let list, let selected):
            guard !list.isEmpty else { return }
            let next = min(max(selected.addingClamped(delta), 0), list.count - 1)
            mode = .actions(item: ranked, list: list, selected: next)
        case .contactCard(let ranked, var state):
            state.moveSelection(by: delta)
            mode = .contactCard(item: ranked, state: state)
        }
    }

    private func clearError() {
        errorTask?.cancel()
        errorTask = nil
        errorMessage = nil
        clearNotice()
    }
}

private extension Int {
    /// 넘침 없이 더한다 (Home/End 는 큰 delta 를 쓴다)
    func addingClamped(_ delta: Int) -> Int {
        let (sum, overflow) = addingReportingOverflow(delta)
        if overflow { return delta > 0 ? .max : .min }
        return sum
    }
}

extension ItemKind {
    /// 결과 줄 오른쪽의 종류 표시. 앱은 아이콘만으로 알아볼 수 있어 표시하지 않는다.
    var launcherBadge: String? {
        switch self {
        case .application: return nil
        case .preferencePane: return "설정"
        case .folder: return "폴더"
        case .image: return "이미지"
        case .textFile: return "텍스트"
        case .document: return "문서"
        case .file: return "파일"
        case .contact: return "연락처"
        case .command: return "명령"
        case .webSearch: return "웹 검색"
        case .calculation: return "계산"
        case .clipboard: return nil
        case .other: return nil
        }
    }
}
