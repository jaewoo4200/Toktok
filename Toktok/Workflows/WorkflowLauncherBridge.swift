import Foundation
import ToktokCore

/// 워크플로가 런처를 여닫는 데 쓰는 쪽. LauncherController 가 채택한다 (`ClipboardViewerPresenting` 과 같은 멤버).
@MainActor
protocol WorkflowLauncherPresenting: AnyObject {
    var isVisible: Bool { get }
    /// 지금 검색창의 글자
    var currentQuery: String { get }
    /// 런처를 `query` 로 연다 (이미 보이면 질의만 바꾼다)
    func show(source: LauncherController.Invocation, query: String?)
    func hide()
    /// 검색창 캐럿을 맨 앞으로 ('Show Alfred' 핫키의 왼쪽 커서)
    func placeCaretAtStart()
    /// 이 세션의 질의가 클립보드·선택 텍스트에서 왔다: 입력 기록에 남기지 않는다
    func markSensitiveSession()
}

extension LauncherController: WorkflowLauncherPresenting {}

/// 엔진이 입력 객체(키워드 없는 Script/List/File Filter 등)를 만나 런처에서 이어 가려는 요청 (workflows-17, 핫키 'Show Alfred' workflows-8)
struct WorkflowChainRequest: Equatable {
    let workflowID: String
    /// 이어서 열 입력 객체
    let objectUID: String
    /// 앞 객체가 넘긴 인자 (검색창에 채울 글자)
    let arg: String
    /// 앞 객체까지의 세션 변수 (그 입력 객체의 스크립트 환경과 결과 항목에 이어 준다)
    let variables: [String: String]
    /// 클립보드·선택 텍스트에서 시작한 흐름인지 (그 객체의 결과를 실행할 때 민감 표식을 잇는다)
    var isSensitive: Bool = false
}

/// 워크플로 ↔ 런처 통로. 엔진·프로바이더·핫키가 LauncherController 를 직접 알지 않게 한다. AppDelegate 가 `attach` 로 붙인다.
///
/// 계약:
/// - `open(query:)`: 런처를 그 글자로 연다 ('Show Alfred' 핫키, 이어지는 입력 객체).
/// - `requestKeepOpen()` / `consumeKeepOpenRequest()`: 연결의 "Don't close"(vitoclose, workflows-15). 워크플로 액션이 실행 중에 요청하면
///   LauncherController 가 그 액션을 끝낼 때 한 번 꺼내 보고 런처를 닫지 않는다.
/// - `continueInLauncher(_:)`: 엔진이 입력 객체를 만나면 부른다. `chainHandler`(WorkflowProvider 가 붙인다)가 그 객체를 임시로 받을 질의 글자를
///   돌려주면 런처를 그 글자로 연다. 처리할 쪽이 없으면 false.
/// - `refreshIfShowing(raw:)`: 스크립트 필터 rerun(workflows-11). 런처가 보이고 질의가 `raw` 그대로일 때만 같은 질의로 다시 검색한다
///   (선택은 항목 ID 로 따라간다).
@MainActor
final class WorkflowLauncherBridge {
    static let shared = WorkflowLauncherBridge()

    private(set) weak var presenter: WorkflowLauncherPresenting?
    private(set) weak var coordinator: SearchCoordinator?
    /// 이어지는 입력 객체를 받을 쪽 (WorkflowProvider). 그 객체를 띄울 검색창 글자를 돌려준다. 못 받으면 nil.
    var chainHandler: (@MainActor (WorkflowChainRequest) -> String?)?
    private var keepOpenRequested = false

    init() {}

    func attach(presenter: WorkflowLauncherPresenting, coordinator: SearchCoordinator?) {
        self.presenter = presenter
        self.coordinator = coordinator
    }

    var isLauncherVisible: Bool { presenter?.isVisible ?? false }

    /// 지금 검색창 글자 (런처가 없으면 nil)
    var currentQuery: String? { presenter?.currentQuery }

    /// 런처를 `query` 로 연다. `caretAtStart` 면 캐럿을 맨 앞에 둔다 (기본은 끝).
    /// - Parameter sensitive: 질의가 클립보드·선택 텍스트에서 왔다 (입력 기록에 남기지 않는다)
    func open(query: String, caretAtStart: Bool = false, sensitive: Bool = false) {
        presenter?.show(source: .workflow, query: query)
        if sensitive { presenter?.markSensitiveSession() }
        if caretAtStart { presenter?.placeCaretAtStart() }
    }

    func hide() {
        presenter?.hide()
    }

    func requestKeepOpen() {
        keepOpenRequested = true
    }

    /// 요청이 있었으면 true 를 돌려주고 지운다
    func consumeKeepOpenRequest() -> Bool {
        defer { keepOpenRequested = false }
        return keepOpenRequested
    }

    @discardableResult
    func continueInLauncher(_ request: WorkflowChainRequest, caretAtStart: Bool = false, sensitive: Bool = false) -> Bool {
        guard let chainHandler, let query = chainHandler(request) else { return false }
        open(query: query, caretAtStart: caretAtStart, sensitive: sensitive)
        return true
    }

    func refreshIfShowing(raw: String) {
        guard let presenter, presenter.isVisible, presenter.currentQuery == raw, let coordinator else { return }
        coordinator.search(raw)
    }
}
