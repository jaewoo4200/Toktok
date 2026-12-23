import Foundation

/// 한 항목의 사용 통계 (학습 데이터). RE-02 모델을 따른다: 횟수는 그대로 세고, 감쇠 대신 보존 기간으로 자른다.
public struct UsageStats: Codable, Sendable, Equatable, Hashable {
    /// 총 선택 횟수 (항목이 남아 있는 동안 누적)
    public var count: Int
    /// 마지막 선택 시각
    public var lastUsed: Date
    /// 정규화한 질의 → 그 질의로 이 항목을 선택한 횟수 (sameQueryCount). 최대 `UsageLedger.maxQueriesPerItem` 개.
    public var queryHits: [String: Int]
    /// 최근 선택 시각들 (오래된 것부터). recentUseCount(최근 7일 선택 횟수) 계산용. 최대 `UsageLedger.maxRecentUses` 개.
    public var recentUses: [Date]

    public init(count: Int = 0, lastUsed: Date, queryHits: [String: Int] = [:], recentUses: [Date] = []) {
        self.count = count
        self.lastUsed = lastUsed
        self.queryHits = queryHits
        self.recentUses = recentUses
    }

    /// `since` 이후(포함)의 선택 횟수. RE-02 recentUseCount.
    public func useCount(since: Date) -> Int {
        // 시계가 뒤로 간 적이 있으면 순서가 어긋날 수 있으므로 정렬을 가정하지 않고 센다 (최대 maxRecentUses 개).
        var n = 0
        for use in recentUses where use >= since { n += 1 }
        return n
    }

    // 예전 JSON(recentUses 없음)도 읽을 수 있게 한다.
    private enum CodingKeys: String, CodingKey { case count, lastUsed, queryHits, recentUses }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        count = try c.decode(Int.self, forKey: .count)
        lastUsed = try c.decode(Date.self, forKey: .lastUsed)
        queryHits = try c.decodeIfPresent([String: Int].self, forKey: .queryHits) ?? [:]
        recentUses = try c.decodeIfPresent([Date].self, forKey: .recentUses) ?? []
    }
}

/// 질의 → 항목 고정 (래치, RE-02). 같은 질의로 선택한 항목 하나를 횟수와 무관하게 맨 위에 둔다.
public struct Latch: Codable, Sendable, Equatable, Hashable {
    public var itemID: String
    /// 같은 질의로 같은 항목을 두 번 이상 고르면 강한 래치. 강한 래치는 다른 항목을 한 번 골라도 항목이 바뀌지 않고 약해지기만 한다.
    public var isStrong: Bool
    public var updatedAt: Date

    public init(itemID: String, isStrong: Bool, updatedAt: Date) {
        self.itemID = itemID
        self.isStrong = isStrong
        self.updatedAt = updatedAt
    }
}

/// 항목 ID → 사용 통계 + 질의 → 래치. 순수 값 타입, Codable 로 JSON 저장은 앱 쪽(UsageStore)이 담당.
///
/// RE-02 모델:
/// - 선택 1회 = count +1, queryHits[질의] +1, recentUses 에 시각 추가, 래치 갱신.
/// - 래치 전이: 없음 → 약(새 항목) / 같은 항목 다시 선택 → 강 (이미 강이면 시각만 갱신) / 다른 항목 선택: 강 → 약으로 낮추되 **항목 유지**, 약 → **항목 교체**(약).
/// - 시간 감쇠 없음. `retention`(31일) 보다 오래된 항목·래치·recentUses 는 `prune` 으로 삭제. 랭킹의 recentUseCount 는 `recentWindow`(7일) 창을 쓴다.
public struct UsageLedger: Codable, Sendable, Equatable {
    public static let maxQueriesPerItem = 20
    public static let maxItems = 2000
    public static let maxRecentUses = 100
    /// 학습 보존 기간 (RE-02: 31일)
    public static let retention: TimeInterval = 31 * 24 * 3600
    /// recentUseCount 창 (RE-02: 7일)
    public static let recentWindow: TimeInterval = 7 * 24 * 3600

    public private(set) var entries: [String: UsageStats]
    /// 정규화한 질의 → 래치
    public private(set) var latches: [String: Latch]

    public init(entries: [String: UsageStats] = [:], latches: [String: Latch] = [:]) {
        self.entries = entries
        self.latches = latches
    }

    // 예전 JSON(latches 없음)도 읽을 수 있게 한다.
    private enum CodingKeys: String, CodingKey { case entries, latches }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decodeIfPresent([String: UsageStats].self, forKey: .entries) ?? [:]
        latches = try c.decodeIfPresent([String: Latch].self, forKey: .latches) ?? [:]
    }

    /// 선택 기록. query 는 `queryKey` 로 정규화해 저장하고, 빈 질의는 queryHits·래치에 넣지 않는다.
    /// queryHits 가 maxQueriesPerItem 을 넘으면 가장 적게 쓰인 질의부터(방금 기록한 질의는 제외) 버린다.
    /// recentUses 가 maxRecentUses 를 넘으면 오래된 것부터 버린다. entries 가 maxItems 를 넘으면 lastUsed 가 가장 오래된 항목부터(방금 기록한 항목 제외) 버린다.
    /// lastUsed 는 줄어들지 않는다 (시계가 뒤로 가도).
    public mutating func record(itemID: String, query: String, at date: Date) {
        let key = Self.queryKey(query)

        var stats = entries[itemID] ?? UsageStats(count: 0, lastUsed: date)
        stats.count += 1
        stats.lastUsed = max(stats.lastUsed, date)

        if !key.isEmpty {
            stats.queryHits[key, default: 0] += 1
            if stats.queryHits.count > Self.maxQueriesPerItem {
                // 가장 적게 쓰인 질의부터 버린다. 같은 횟수면 키 사전순으로 골라 결과를 결정적으로 만든다.
                let victims = stats.queryHits
                    .filter { $0.key != key }
                    .sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }
                    .prefix(stats.queryHits.count - Self.maxQueriesPerItem)
                for victim in victims { stats.queryHits.removeValue(forKey: victim.key) }
            }
        }

        // 오래된 것부터 유지: 새 시각을 제자리에 끼워 넣는다 (보통은 맨 뒤).
        let insertAt = stats.recentUses.lastIndex(where: { $0 <= date }).map { $0 + 1 } ?? 0
        stats.recentUses.insert(date, at: insertAt)
        if stats.recentUses.count > Self.maxRecentUses {
            stats.recentUses.removeFirst(stats.recentUses.count - Self.maxRecentUses)
        }

        entries[itemID] = stats

        if entries.count > Self.maxItems {
            // lastUsed 가 가장 오래된 항목부터 버린다. 같은 시각이면 ID 사전순. 방금 기록한 항목은 제외.
            let victims = entries
                .filter { $0.key != itemID }
                .sorted { $0.value.lastUsed != $1.value.lastUsed ? $0.value.lastUsed < $1.value.lastUsed : $0.key < $1.key }
                .prefix(entries.count - Self.maxItems)
            for victim in victims { entries.removeValue(forKey: victim.key) }
        }

        guard !key.isEmpty else { return }
        if let current = latches[key] {
            // 래치 시각은 같은 질의를 쓸 때마다 갱신한다 (보존 기간은 "마지막 사용 후"). 시계가 뒤로 가도 줄이지 않는다.
            let touched = max(current.updatedAt, date)
            if current.itemID == itemID {
                latches[key] = Latch(itemID: itemID, isStrong: true, updatedAt: touched)
            } else if current.isStrong {
                latches[key] = Latch(itemID: current.itemID, isStrong: false, updatedAt: touched)
            } else {
                latches[key] = Latch(itemID: itemID, isStrong: false, updatedAt: touched)
            }
        } else {
            latches[key] = Latch(itemID: itemID, isStrong: false, updatedAt: date)
        }
    }

    public func stats(for itemID: String) -> UsageStats? {
        entries[itemID]
    }

    /// 질의에 래치된 항목 (질의는 내부에서 정규화). 빈 질의는 nil.
    public func latch(for query: String) -> Latch? {
        let key = Self.queryKey(query)
        guard !key.isEmpty else { return nil }
        return latches[key]
    }

    /// `date` 보다 오래된 것 제거: lastUsed < date 인 항목, updatedAt < date 인 래치, 각 항목의 recentUses 중 date 이전 시각.
    public mutating func prune(olderThan date: Date) {
        entries = entries
            .filter { $0.value.lastUsed >= date }
            .mapValues { stats in
                var stats = stats
                stats.recentUses.removeAll { $0 < date }
                return stats
            }
        latches = latches.filter { $0.value.updatedAt >= date }
    }

    public mutating func removeAll() {
        entries.removeAll()
        latches.removeAll()
    }

    /// 항목들을 잊는다: 그 항목의 통계(질의별 횟수 포함)와 그 항목을 가리키는 래치. 지운 것이 있으면 true.
    /// (예: URL 기록에서 주소를 지우면 그 주소가 든 항목 ID 도 학습 장부에서 지운다)
    @discardableResult
    public mutating func remove(itemIDs: Set<String>) -> Bool {
        guard !itemIDs.isEmpty else { return false }
        let before = (entries.count, latches.count)
        entries = entries.filter { !itemIDs.contains($0.key) }
        latches = latches.filter { !itemIDs.contains($0.value.itemID) }
        return before != (entries.count, latches.count)
    }

    /// 질의 정규화: `FuzzyMatcher.normalize` + 앞뒤 공백 제거 + 연속 공백 하나로. 기록과 조회가 같은 키를 쓰도록 공개한다.
    public static func queryKey(_ query: String) -> String {
        // 공백 문자로 나눠(빈 조각 제외) 공백 하나로 이으면 앞뒤 제거와 연속 공백 축약이 한 번에 된다.
        FuzzyMatcher.normalize(query)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }
}
