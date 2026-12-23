import AppKit
import ToktokCore

/// 런처의 클립보드 기록 지우기 (F-13, Alfred 의 메인 검색창 `clear` 대응): 키워드(기본 `clear`, 설정 `ClipboardSettings.clearKeywords`)를 치면
/// '최근 5분'·'최근 15분'·'전체' 세 줄.
///
/// 계약:
/// - 키워드 모드에서만 답한다. 기록이 비어 있으면 안내 한 줄(실행할 것 없음).
/// - 키워드 뒤 글자로 줄을 거른다 (`clear 15` → 최근 15분, `clear 전체`).
/// - 부제에 지울 개수와 "되돌릴 수 없습니다". 최근 N분은 ↩ 로 바로 지우고, 전체는 확인 대화상자를 거친다 (`ClipboardClearRangeAction`).
/// - 항목 kind 는 `.command` 라 클립 항목 액션(붙여넣기·삭제 등)이 붙지 않는다.
@MainActor
final class ClipboardClearProvider: KeywordSearchProvider {
    /// 프로바이더 id (키워드 소유자 표시 이름 `AppDelegate.keywordFeatureName` 과 설정의 겹침 경고가 함께 쓴다)
    static let providerID = "clipboardClear"
    let id = ClipboardClearProvider.providerID
    private let history: ClipboardHistory
    private let now: @MainActor () -> Date

    var keywords: Set<String> { Set(history.settings.clearKeywords) }

    /// 테스트는 임시 기록과 고정 시각을 넘긴다
    init(history: ClipboardHistory = .shared, now: @escaping @MainActor () -> Date = { Date() }) {
        self.history = history
        self.now = now
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    /// `clear cache.sh` 같은 이름 검색을 삼키지 않게 원문 전체로 보통 검색도 함께 돌린다 (낱말 키워드)
    func sharesQueryWithPlainSearch(keyword: String) -> Bool {
        WordKeyword.matches(keyword)
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword, keywords.contains(keyword) else { return [] }
        guard !history.entries.isEmpty else {
            return [SystemCommandProvider.hintItem(id: "clipboardClear:empty", title: "클립보드 기록이 비어 있습니다",
                                                   subtitle: "지울 항목이 없습니다", symbol: "clipboard")]
        }
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ranges = ClipboardClearRange.allCases.filter { range in
            text.isEmpty || FuzzyMatcher.bestMatch(text.lowercased(), keys: range.matchKeys) != nil
        }
        let current = now()
        return ranges.prefix(limit).map { item(for: $0, now: current) }
    }

    private func item(for range: ClipboardClearRange, now: Date) -> SearchItem {
        SearchItem(
            id: "clipboardClear:\(range.rawValue)",
            title: range.title,
            subtitle: subtitle(for: range, now: now),
            kind: .command,
            matchKeys: range.matchKeys,
            icon: .systemSymbol(range == .all ? "trash.slash" : "trash"),
            payload: [
                ClipboardClearRange.payloadKey: range.rawValue,
                ActionRegistry.defaultActionPayloadKey: ClipboardClearRangeAction.actionID,
            ],
            kindPriority: 85
        )
    }

    private func subtitle(for range: ClipboardClearRange, now: Date) -> String {
        guard let window = range.window else {
            return "기록 \(history.entries.count)개와 저장된 이미지 · ↩ 확인 후 지우기 · 되돌릴 수 없습니다"
        }
        let count = history.entryCount(copiedSince: now.addingTimeInterval(-window))
        guard count > 0 else { return "\(range.spanText) 동안 복사한 것이 없습니다" }
        return "\(range.spanText) 동안 복사한 \(count)개 · ↩ 바로 지우기 · 되돌릴 수 없습니다"
    }
}

/// `clear` 줄의 범위
enum ClipboardClearRange: String, CaseIterable, Sendable {
    case fiveMinutes = "5m"
    case fifteenMinutes = "15m"
    case all

    /// 항목 payload 키 (값은 rawValue)
    static let payloadKey = "clipboardClearRange"

    /// 지울 시간 폭 (초). 전체는 nil.
    var window: TimeInterval? {
        switch self {
        case .fiveMinutes: return 5 * 60
        case .fifteenMinutes: return 15 * 60
        case .all: return nil
        }
    }

    var title: String {
        switch self {
        case .fiveMinutes: return "최근 5분 클립보드 기록 지우기"
        case .fifteenMinutes: return "최근 15분 클립보드 기록 지우기"
        case .all: return "클립보드 기록 전체 지우기…"
        }
    }

    var spanText: String {
        switch self {
        case .fiveMinutes: return "지난 5분"
        case .fifteenMinutes: return "지난 15분"
        case .all: return "전체"
        }
    }

    /// `clear 글자` 로 거를 때 맞춰 볼 말
    var matchKeys: [String] {
        switch self {
        case .fiveMinutes: return ["5분", "최근 5분", "5 minutes", "5m"]
        case .fifteenMinutes: return ["15분", "최근 15분", "15 minutes", "15m"]
        case .all: return ["전체", "모두", "all", "everything"]
        }
    }

    static func of(_ item: SearchItem) -> ClipboardClearRange? {
        item.payload[payloadKey].flatMap(ClipboardClearRange.init(rawValue:))
    }
}

/// `clear` 줄의 ↩: 최근 N분은 바로 지우고(지울 것이 없으면 안내), 전체는 확인 대화상자를 거쳐 지운다 (취소하면 아무것도 지우지 않는다).
@MainActor
final class ClipboardClearRangeAction: ItemAction {
    static let actionID = "clipboardClearRange"
    let id = ClipboardClearRangeAction.actionID
    let title = "기록 지우기"
    let symbol = "trash"
    let shortcutHint: String? = "↩"

    private let history: ClipboardHistory
    private let now: @MainActor () -> Date
    private let confirmAll: @MainActor (ClipboardHistory) -> Bool

    /// 테스트는 고정 시각과 대화상자 대신 정해 둔 답을 넘긴다
    init(
        history: ClipboardHistory,
        now: @escaping @MainActor () -> Date = { Date() },
        confirmAll: @escaping @MainActor (ClipboardHistory) -> Bool = ClipboardClearConfirmation.confirmFromLauncher
    ) {
        self.history = history
        self.now = now
        self.confirmAll = confirmAll
    }

    func canHandle(_ item: SearchItem) -> Bool {
        ClipboardClearRange.of(item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let range = ClipboardClearRange.of(item) else { return }
        guard let window = range.window else {
            guard confirmAll(history) else { throw CancellationError() }
            history.deleteAll()
            return
        }
        let deleted = history.deleteEntries(copiedSince: now().addingTimeInterval(-window))
        guard deleted > 0 else { throw ActionError.failed("\(range.spanText) 동안 복사한 것이 없습니다") }
        DebugLog.log("clipboard clear: deleted \(deleted) entries copied in the last \(Int(window))s")
    }
}
