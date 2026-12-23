import Foundation
import Observation

/// 워크플로 디버그 로그 (Alfred 의 워크플로 디버거 대응, workflows-22). Alfred 편집기 UI 는 재현하지 않는다.
///
/// 계약:
/// - 설정 창 워크플로 상세에서 워크플로마다 켠다 (`setEnabled`). 켜진 워크플로의 실행만 기록하고, 켜져 있는 동안 스크립트 환경의
///   `alfred_debug` 는 "1" 이다 (`WorkflowEnvironment.make`). 앱을 다시 띄우면 꺼진다 (저장하지 않는다).
/// - 기록은 메모리 링 버퍼(`capacity` 줄)에만 남는다. 파일(`DebugLog`)에는 지금처럼 요약만 쓴다.
/// - 엔진·프로바이더는 `record` 로 객체별 입력·출력·stdout/stderr·변수·오류를 남긴다. 클립보드·선택 텍스트에서 온 값은 원문 대신
///   길이만 넘긴다 (`WorkflowDebugLog.redacted`). 한 줄은 `maxMessageLength` 자에서 자른다.
/// - 수준: `.interesting` 은 입력·출력·오류 같은 요점, `.all` 은 거기에 stdout/stderr 전문·변수·시간까지. 보기는 고른 수준 이하만 보여준다.
@MainActor
@Observable
final class WorkflowDebugLog {
    static let shared = WorkflowDebugLog()

    enum Level: Int, Comparable, CaseIterable, Sendable {
        /// 입력·출력·오류 (Alfred 의 "Interesting")
        case interesting = 0
        /// 전부: stdout/stderr 전문, 변수, 실행 시간 (Alfred 의 "All")
        case all = 1

        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }

        var title: String {
            switch self {
            case .interesting: return "요점"
            case .all: return "전부"
            }
        }
    }

    enum Kind: String, Sendable {
        /// 객체가 받은 인자
        case input
        /// 객체가 다음으로 넘긴 인자 (또는 스크립트 필터가 낸 항목 수)
        case output
        case stdout
        case stderr
        /// 세션·객체 변수
        case variables
        case error
        /// 그 밖의 진행 (가지 선택, 건너뜀, 대기열)
        case info
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let id: Int
        let date: Date
        let workflowID: String
        /// 객체 uid (워크플로 전체에 대한 줄이면 nil)
        let objectUID: String?
        /// "Script Filter", "Run Script" 같은 객체 이름
        let objectName: String
        let kind: Kind
        let level: Level
        let message: String
    }

    /// 링 버퍼 크기 (모든 워크플로 합계)
    static let capacity = 600
    /// 한 줄 최대 길이 (넘으면 잘라 "…(n자 더)" 를 붙인다)
    static let maxMessageLength = 4000

    private(set) var entries: [Entry] = []
    private(set) var enabledWorkflowIDs: Set<String> = []
    @ObservationIgnored private var nextID = 1

    init() {}

    func isEnabled(_ workflowID: String) -> Bool {
        enabledWorkflowIDs.contains(workflowID)
    }

    func setEnabled(_ enabled: Bool, for workflowID: String) {
        if enabled { enabledWorkflowIDs.insert(workflowID) } else { enabledWorkflowIDs.remove(workflowID) }
    }

    /// 켜진 워크플로면 한 줄 남긴다 (꺼져 있으면 아무 일도 하지 않는다)
    func record(workflowID: String, objectUID: String? = nil, objectName: String, kind: Kind, level: Level = .interesting, _ message: String) {
        guard isEnabled(workflowID) else { return }
        let entry = Entry(
            id: nextID, date: Date(), workflowID: workflowID, objectUID: objectUID, objectName: objectName,
            kind: kind, level: level, message: Self.truncated(message)
        )
        nextID += 1
        entries.append(entry)
        if entries.count > Self.capacity { entries.removeFirst(entries.count - Self.capacity) }
    }

    /// 워크플로 하나의 줄들 (수준 `level` 이하, 오래된 것부터)
    func entries(for workflowID: String, level: Level) -> [Entry] {
        entries.filter { $0.workflowID == workflowID && $0.level <= level }
    }

    func clear(workflowID: String) {
        entries.removeAll { $0.workflowID == workflowID }
    }

    /// 클립보드·선택 텍스트처럼 원문을 남기면 안 되는 값: 길이만
    nonisolated static func redacted(_ value: String) -> String {
        "(\(value.count)자, 내용 숨김)"
    }

    nonisolated static func truncated(_ message: String) -> String {
        guard message.count > maxMessageLength else { return message }
        return String(message.prefix(maxMessageLength)) + "…(\(message.count - maxMessageLength)자 더)"
    }
}
