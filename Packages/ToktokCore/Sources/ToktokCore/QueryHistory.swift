import Foundation

/// 런처 입력 기록 (Alfred 의 "Store typed query history" 대응). 최근 입력이 앞, 같은 글자는 하나만, 최대 `limit` 개.
///
/// - `record` 는 글자를 **원문 그대로** 맨 앞에 넣는다 (이미 있으면 앞으로 옮긴다). 앞 공백은 파일 모드 표식이라 지우지 않는다.
///   공백만인 글자는 기록하지 않는다.
/// - `latest(within:)` 은 마지막 기록이 그 시간 안이면 그 글자를 돌려준다 ("5분 안에 다시 열면 마지막 입력 보이기").
/// - `shouldRecord` 가 런처가 닫힐 때 기록할지 정한다 (순수 판단, 앱이 모드·복원값을 넘긴다).
public struct QueryHistory: Sendable, Equatable {
    public static let defaultLimit = 20
    /// 다시 열었을 때 마지막 입력을 보여주는 시간 (5분)
    public static let restoreWindow: TimeInterval = 5 * 60
    /// 이보다 긴 입력은 기록하지 않는다 (붙여 넣은 긴 글·비밀값이 평문으로 남지 않게)
    public static let maxRecordedLength = 200

    /// 최근 입력 순 (원문)
    public private(set) var entries: [String]
    /// 마지막으로 기록한 시각
    public private(set) var lastRecordedAt: Date?
    public var limit: Int

    public init(entries: [String] = [], lastRecordedAt: Date? = nil, limit: Int = QueryHistory.defaultLimit) {
        self.limit = max(1, limit)
        self.entries = Array(entries.prefix(self.limit))
        self.lastRecordedAt = lastRecordedAt
    }

    public var isEmpty: Bool { entries.isEmpty }

    public mutating func record(_ query: String, at date: Date = Date()) {
        guard !Self.isBlank(query) else { return }
        entries.removeAll { $0 == query }
        entries.insert(query, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        lastRecordedAt = date
    }

    /// 마지막 기록이 `interval` 안이면 그 글자, 아니면 nil
    public func latest(within interval: TimeInterval = QueryHistory.restoreWindow, now: Date = Date()) -> String? {
        guard let first = entries.first, let at = lastRecordedAt, now.timeIntervalSince(at) <= interval, now >= at else { return nil }
        return first
    }

    public mutating func clear() {
        entries = []
        lastRecordedAt = nil
    }

    /// 런처가 닫힐 때 입력을 기록할지.
    /// - 공백만인 입력은 아니오.
    /// - 되살린 글자(`restored`)를 손대지 않고 닫았으면 아니오 — 다시 기록하면 5분 창이 끝없이 늘어난다.
    /// - `maxLength` 보다 길면 아니오.
    /// - 비공개 키워드 모드(클립보드 기록·터미널 명령·워크플로 인자)면 아니오.
    public static func shouldRecord(_ query: String, restored: String?, isPrivateKeywordMode: Bool, maxLength: Int = maxRecordedLength) -> Bool {
        guard !isBlank(query) else { return false }
        if let restored, restored == query { return false }
        guard query.count <= maxLength else { return false }
        return !isPrivateKeywordMode
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
