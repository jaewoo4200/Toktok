import Foundation

// File Filter 의 'Limit and Sort' 탭 (workflows-24). 도움말: 날짜 범위(오늘, 최근 3·7·30일, 30일보다 오래)를 생성일 또는 수정일로,
// 결과 수 10…200, 정렬은 Alfred's Knowledge(사용 기록) 또는 생성일·수정일.
// 공개 표본으로 확인한 값: `daterange` 1 = "modified today", 2 = "modified last 3 days", `limit` 0(기본), `sortmode` 0·2.
// 그 밖의 숫자 배치는 도움말 순서에서 유추한 `[가정]` (plist 에 날짜 필드 키가 따로 없어 `daterange` 한 값에 들어 있다고 본다).

/// 날짜 범위의 기간
public enum AlfredFileDatePeriod: Int, Sendable, Equatable, CaseIterable {
    case today = 0
    case last3Days = 1
    case last7Days = 2
    case last30Days = 3
    case olderThan30Days = 4

    /// Spotlight `$time.today(-n)` 의 n. 오늘은 0.
    var dayOffset: Int {
        switch self {
        case .today: 0
        case .last3Days: 3
        case .last7Days: 7
        case .last30Days, .olderThan30Days: 30
        }
    }
}

/// 날짜 범위·정렬에 쓰는 날짜
public enum AlfredFileDateField: Sendable, Equatable {
    case modified
    case created

    public var spotlightAttribute: String {
        switch self {
        case .modified: "kMDItemContentModificationDate"
        case .created: "kMDItemContentCreationDate"
        }
    }
}

/// `daterange` 값 하나 = 기간 + 날짜 필드. `[가정]` 1…5 수정일, 6…10 생성일 (각각 오늘, 3일, 7일, 30일, 30일보다 오래).
public struct AlfredFileDateRange: Sendable, Equatable {
    public var period: AlfredFileDatePeriod
    public var field: AlfredFileDateField

    public init(period: AlfredFileDatePeriod, field: AlfredFileDateField) {
        self.period = period
        self.field = field
    }

    private static let periodCount = AlfredFileDatePeriod.allCases.count

    /// 0(없음)이나 모르는 값은 nil
    public init?(plistValue: Int) {
        guard (1...(2 * Self.periodCount)).contains(plistValue) else { return nil }
        let index = (plistValue - 1) % Self.periodCount
        guard let period = AlfredFileDatePeriod(rawValue: index) else { return nil }
        self.period = period
        self.field = plistValue <= Self.periodCount ? .modified : .created
    }

    public var plistValue: Int {
        period.rawValue + 1 + (field == .created ? Self.periodCount : 0)
    }

    /// mdfind 질의에 `&&` 로 붙일 조건. 예: `kMDItemContentModificationDate >= $time.today(-7)`.
    /// `[가정]` "최근 N일" 은 N일 전 0시부터 (도움말에 경계가 없다), "30일보다 오래" 는 30일 전 0시 이전.
    public var spotlightClause: String {
        let attribute = field.spotlightAttribute
        let offset = period.dayOffset
        let time = offset == 0 ? "$time.today" : "$time.today(-\(offset))"
        return period == .olderThan30Days ? "\(attribute) < \(time)" : "\(attribute) >= \(time)"
    }
}

/// 결과 정렬 (`sortmode`). `[가정]` 1 생성일, 2 수정일 (도움말 순서 "Creation or Last Modified").
public enum AlfredFileFilterSort: Int, Sendable, Equatable {
    /// 사용 기록을 반영한 순위 (톡톡은 자체 순위)
    case alfredKnowledge = 0
    case created = 1
    case modified = 2

    /// 날짜 정렬이면 그 날짜 필드
    public var dateField: AlfredFileDateField? {
        switch self {
        case .alfredKnowledge: nil
        case .created: .created
        case .modified: .modified
        }
    }

    /// 날짜 정렬이면 새것부터(`[가정]` 내림차순), 날짜가 없는 것은 뒤로. 같은 날짜는 원래 순서. Alfred Knowledge 는 그대로 돌려준다.
    public func ordered<Item>(_ items: [Item], date: (Item) -> Date?) -> [Item] {
        guard dateField != nil else { return items }
        return items.enumerated()
            .map { (offset: $0.offset, item: $0.element, date: date($0.element)) }
            .sorted { lhs, rhs in
                switch (lhs.date, rhs.date) {
                case let (l?, r?) where l != r: return l > r
                case (.some, nil): return true
                case (nil, .some): return false
                default: return lhs.offset < rhs.offset
                }
            }
            .map(\.item)
    }
}

extension AlfredFileFilterInput {
    /// 키가 없거나 0 이하일 때 결과 수
    public static let defaultLimit = 40
    /// 도움말의 결과 수 범위
    public static let limitRange = 10...200

    /// plist `limit` → 결과 수. 0 이하(Alfred 가 쓰는 기본값 0 포함)는 40, 그 밖은 10…200 으로 자른다.
    public static func resultLimit(plistValue: Int) -> Int {
        guard plistValue > 0 else { return defaultLimit }
        return min(max(plistValue, limitRange.lowerBound), limitRange.upperBound)
    }

    /// 날짜 범위 (없으면 nil)
    public var dateRangeFilter: AlfredFileDateRange? { AlfredFileDateRange(plistValue: dateRange) }

    /// 정렬 (모르는 값은 Alfred Knowledge)
    public var sort: AlfredFileFilterSort { AlfredFileFilterSort(rawValue: sortMode) ?? .alfredKnowledge }
}
