import Foundation

/// 랭킹 파라미터. 학습 정렬은 Alfred 의 동작을 참고한 모델(사전식 정렬, 감쇠 없음. RE-02)을 따른다.
public struct RankingConfig: Sendable, Equatable {
    /// 종류 우선순위(kindPriority 0...100) 가중치. 0.25 면 같은 매칭 종류에서 앱(100)이 폴더(60)보다 0.1 앞선다 — Alfred 처럼 앱을 먼저 보여주기 위함.
    public var kindWeight: Double
    /// recentUseCount(질의와 무관한 최근 선택 횟수)를 세는 창. 기본 7일 (RE-02).
    public var recentWindow: TimeInterval
    /// `recencyAdjustedScore` 의 시간 척도. 파일 프로바이더가 후보를 미리 자를 때(SpotlightProvider.preRank) 이름 매칭 점수를 띠 안에서
    /// 날짜로 다시 매기는 데 쓴다: 이만큼 지난 항목이 띠의 한가운데(q = 0.5)에 놓인다. 기본 7일 `[가정]` (톡톡이 정한 값).
    /// `rank` 의 정렬 자체에는 쓰지 않는다 (정렬 뒤 날짜 재배치는 날짜의 순서만 본다).
    public var recencyScale: TimeInterval

    public init(
        kindWeight: Double = 0.25,
        recentWindow: TimeInterval = UsageLedger.recentWindow,
        recencyScale: TimeInterval = RankingConfig.defaultRecencyScale
    ) {
        self.kindWeight = kindWeight
        self.recentWindow = recentWindow
        self.recencyScale = recencyScale
    }

    /// `recencyScale` 기본값 (7일)
    public static let defaultRecencyScale: TimeInterval = 7 * 24 * 3600
}

public struct RankCandidate<ID: Hashable & Sendable>: Sendable {
    public var id: ID
    public var match: MatchResult
    public var kindPriority: Int
    public var usage: UsageStats?
    /// 동점 시 사전순 정렬용
    public var title: String
    /// 현재 질의에 래치된 항목이면 true (호출자가 `UsageLedger.latch(for:)` 로 판단). 빈 질의면 false.
    public var isLatched: Bool
    /// 파일·폴더의 최근 사용·수정 시각 (`SearchItem.recency`). 정렬 뒤 **날짜 재배치**에 쓴다: 학습 키와 매칭 종류가 같은, 날짜 있는 후보들이
    /// 연속으로 이어진 구간의 자리를 최근 것부터 다시 채운다 (`Ranker` 설명). 다른 무리의 후보·날짜 없는 후보(앱 등)와의 상대 순서는 바뀌지 않는다.
    /// 점수를 할인한 매칭(자판 오타 보정 변형)에는 넣지 않는다: 할인한 항목이 제대로 맞은 파일의 자리를 차지하면 안 된다.
    public var recency: Date?
    /// `match` 가 이름(matchKeys)으로 맞은 것인지. 호출자가 이름 외 필드로 찾은 항목에 바닥 매칭을 줄 때 false 로 넘긴다
    /// (SearchCoordinator.nonNameMatch). 날짜 재배치는 이름 매칭과 바닥 매칭을 다른 무리로 둔다. `match.ranges` 로 짐작하지 않는다:
    /// 정규화로 글자 수가 바뀐 이름 매칭은 ranges 가 비어도 이름 매칭이다.
    public var matchedByName: Bool

    public init(
        id: ID,
        match: MatchResult,
        kindPriority: Int,
        usage: UsageStats?,
        title: String,
        isLatched: Bool = false,
        recency: Date? = nil,
        matchedByName: Bool = true
    ) {
        self.id = id
        self.match = match
        self.kindPriority = kindPriority
        self.usage = usage
        self.title = title
        self.isLatched = isLatched
        self.recency = recency
        self.matchedByName = matchedByName
    }
}

public struct RankedItem<ID: Hashable & Sendable>: Sendable, Equatable {
    public var id: ID
    /// 이 항목이 놓인 **자리**의 점수 (디버깅·표시용). 목록을 따라 내려가며 오르지 않는다. 아래 `Ranker` 설명 참고.
    public var score: Double
    public var match: MatchResult

    public init(id: ID, score: Double, match: MatchResult) {
        self.id = id
        self.score = score
        self.match = match
    }
}

/// 순수 랭커. 점수 합산이 아니라 **사전식 정렬**이다 (Alfred 의 동작을 참고한 규칙, RE-02).
///
/// 정렬 키 (앞 키가 같을 때만 다음 키로):
/// 1. `isLatched` 가 true 인 항목이 맨 위 (래치는 횟수보다 우선)
/// 2. sameQueryCount = `usage.queryHits[UsageLedger.queryKey(query)]` 내림차순 (빈 질의면 0)
/// 3. recentUseCount = `usage.useCount(since: now - recentWindow)` 내림차순
/// 4. base = `match.score + kindWeight * (clamp(kindPriority, 0...100) / 100)` 내림차순 (매처 순서)
/// 5. `recency` 최근 우선 (nil 은 뒤) → 6. `usage.lastUsed` 최근 우선 (nil 은 뒤) → 7. title 사전순(대소문자 무시) → 8. 입력 순서(안정 정렬)
///
/// **날짜 재배치** (정렬 뒤. 백로그 results-nav-1, SPEC F-05): `recency` 가 있는 후보 중 키 1~3 과 매칭 종류(`match.kind`)·이름 매칭 여부
/// (`matchedByName`)가 같은 것들을 한 무리로 본다. 정렬 목록에서 같은 무리의 후보가 **연속으로 이어진 구간**마다, 그 구간의 자리를
/// 구간 안에서 최근 것부터(같으면 정렬 순서대로) 다시 채운다. 다른 무리의 후보나 날짜 없는 후보가 사이에 있으면 구간이 끊긴다. 그래서
/// 서로 다른 무리의 두 후보(앱·연락처·키워드 항목 대 파일, 다른 매칭 종류, 내용 일치 바닥 매칭 대 이름 매칭)는 상대 순서가 절대 바뀌지 않고,
/// 학습 기록이 없는 파일·폴더는 같은 매칭 종류끼리 이어진 구간 안에서 이름 길이·깊이 대신 최근에 쓰거나 고친 것이 위로 온다.
/// (목록 전체에서 무리를 묶으면 아래쪽 파일이 사이에 낀 앱을 뛰어넘게 되므로 그렇게 하지 않는다.)
///
/// `RankedItem.score` 는 자리의 점수다: `isLatched ? 1e6 : 0` + min(sameQueryCount, 99) × 1e4 + min(recentUseCount, 4999) × 2 + base 를
/// 정렬된 자리마다 매긴다 (base ≤ 1.3 이라 자리가 겹치지 않는다). 재배치로 자리를 옮긴 항목은 자기 base 가 아니라 옮겨 간 자리의 점수를
/// 받으므로 목록을 따라 내려가며 점수가 오르지 않는다 (학습 횟수 상한 99·4999 안에서, 그리고 base 폭이 2 미만이 되는 kindWeight < 1 에서).
/// `score(_:query:now:config:)` 는 후보 하나의 자기 점수(재배치 전)다.
public enum Ranker {
    public static func rank<ID>(
        _ candidates: [RankCandidate<ID>],
        query: String,
        now: Date,
        config: RankingConfig = RankingConfig()
    ) -> [RankedItem<ID>] {
        let context = Context(query: query, now: now, config: config)
        let sorted = candidates.enumerated()
            .map { index, candidate in (keys: SortKeys(candidate, index: index, context: context), candidate: candidate) }
            .sorted { $0.keys.precedes($1.keys) }
        let occupant = recencyReorder(sorted)
        return sorted.indices.map { slot in
            let entry = sorted[occupant[slot]]
            return RankedItem(id: entry.candidate.id, score: sorted[slot].keys.score, match: entry.candidate.match)
        }
    }

    /// 단일 후보의 자기 점수 (재배치 전. 테스트와 디버깅용으로 공개)
    public static func score<ID>(_ candidate: RankCandidate<ID>, query: String, now: Date, config: RankingConfig = RankingConfig()) -> Double {
        SortKeys(candidate, index: 0, context: Context(query: query, now: now, config: config)).score
    }

    /// SpotlightProvider.preRank 용: `recency` 가 있고 이름 매칭(ranges 가 비어 있지 않음)이면 같은 매칭 종류의 띠(`MatchKind.scoreFloor...scoreCeiling`)
    /// 안에서 날짜로 다시 매긴 점수. 지금(또는 미래) 시각은 띠 천장, `recencyScale` 만큼 지난 것은 한가운데, 오래될수록 바닥에 가까워진다.
    /// 그 밖에는 `match.score`. 파일 프로바이더가 후보를 미리 자를 때 이 값을 써야 이름이 긴 최근 파일이 잘리지 않고 `rank` 의 날짜 재배치까지 간다.
    /// `rank` 자체는 이 값을 쓰지 않는다 (띠 폭이 종류 가중치 차이보다 넓은 매칭 종류에서 앱 대 파일 순서를 바꾸기 때문).
    public static func recencyAdjustedScore(_ match: MatchResult, recency: Date?, now: Date, config: RankingConfig = RankingConfig()) -> Double {
        guard let recency, !match.ranges.isEmpty else { return match.score }
        let floor = match.kind.scoreFloor
        let ceiling = match.kind.scoreCeiling
        return floor + (ceiling - floor) * recencyQuality(age: now.timeIntervalSince(recency), scale: config.recencyScale)
    }

    /// q = 1 / (1 + age / scale), 0 < q ≤ 1. age ≤ 0(미래 시각 포함)이면 1. scale ≤ 0 이면 age ≤ 0 만 1, 나머지 0.
    static func recencyQuality(age: TimeInterval, scale: TimeInterval) -> Double {
        let age = max(0, age)
        guard scale > 0 else { return age == 0 ? 1 : 0 }
        return 1 / (1 + age / scale)
    }

    /// 날짜 재배치: 자리 → 그 자리를 차지할 후보의 `sorted` 색인. 정렬 목록을 앞에서부터 훑으며 같은 무리(`RecencyGroup`)의 날짜 있는 후보가
    /// 연속으로 이어진 구간마다, 그 구간의 자리를 날짜 내림차순(같으면 정렬 순서)으로 다시 채운다. 다른 무리의 후보나 날짜 없는 후보가 나오면
    /// 구간이 끊기므로, 서로 다른 무리의 두 후보는 상대 순서가 바뀌지 않는다.
    private static func recencyReorder<ID>(_ sorted: [(keys: SortKeys, candidate: RankCandidate<ID>)]) -> [Int] {
        var occupant = Array(sorted.indices)
        var run: [Int] = []
        var runGroup: RecencyGroup?

        func flush() {
            if run.count > 1 {
                let members = run.sorted { a, b in
                    let dateA = sorted[a].candidate.recency!, dateB = sorted[b].candidate.recency!
                    return dateA != dateB ? dateA > dateB : a < b
                }
                for (slot, member) in zip(run, members) { occupant[slot] = member }
            }
            run.removeAll(keepingCapacity: true)
            runGroup = nil
        }

        for (slot, entry) in sorted.enumerated() {
            guard entry.candidate.recency != nil else {
                flush()
                continue
            }
            let group = RecencyGroup(entry.keys, entry.candidate)
            if group != runGroup { flush(); runGroup = group }
            run.append(slot)
        }
        flush()
        return occupant
    }

    /// 날짜 재배치 무리: 학습 키 1~3 + 매칭 종류 + 이름 매칭 여부
    private struct RecencyGroup: Hashable {
        var isLatched: Bool
        var sameQueryCount: Int
        var recentUseCount: Int
        var kind: MatchKind
        var matchedByName: Bool

        init<ID>(_ keys: SortKeys, _ candidate: RankCandidate<ID>) {
            isLatched = keys.isLatched
            sameQueryCount = keys.sameQueryCount
            recentUseCount = keys.recentUseCount
            kind = candidate.match.kind
            matchedByName = candidate.matchedByName
        }
    }

    /// 후보마다 반복하지 않도록 질의 정규화와 창 시작 시각을 한 번만 계산한다.
    private struct Context {
        var queryKey: String
        var windowStart: Date
        var kindWeight: Double

        init(query: String, now: Date, config: RankingConfig) {
            queryKey = UsageLedger.queryKey(query)
            windowStart = now.addingTimeInterval(-config.recentWindow)
            kindWeight = config.kindWeight
        }
    }

    /// 사전식 정렬 키 (위 설명의 1~8 순서)
    private struct SortKeys {
        var isLatched: Bool
        var sameQueryCount: Int
        var recentUseCount: Int
        var base: Double
        var recency: Date?
        var lastUsed: Date?
        var title: String
        var index: Int

        init<ID>(_ candidate: RankCandidate<ID>, index: Int, context: Context) {
            let usage = candidate.usage
            isLatched = candidate.isLatched
            sameQueryCount = context.queryKey.isEmpty ? 0 : (usage?.queryHits[context.queryKey] ?? 0)
            recentUseCount = usage?.useCount(since: context.windowStart) ?? 0
            let priority = Double(min(max(candidate.kindPriority, 0), 100)) / 100
            base = candidate.match.score + context.kindWeight * priority
            recency = candidate.recency
            lastUsed = usage?.lastUsed
            title = candidate.title
            self.index = index
        }

        var score: Double {
            (isLatched ? 1e6 : 0) + Double(min(sameQueryCount, 99)) * 1e4 + Double(min(recentUseCount, 4999)) * 2 + base
        }

        /// self 가 other 보다 앞이면 true
        func precedes(_ other: SortKeys) -> Bool {
            if isLatched != other.isLatched { return isLatched }
            if sameQueryCount != other.sameQueryCount { return sameQueryCount > other.sameQueryCount }
            if recentUseCount != other.recentUseCount { return recentUseCount > other.recentUseCount }
            if base != other.base { return base > other.base }
            if let order = Self.newerFirst(recency, other.recency) { return order }
            if let order = Self.newerFirst(lastUsed, other.lastUsed) { return order }
            switch title.compare(other.title, options: .caseInsensitive) {
            case .orderedAscending: return true
            case .orderedDescending: return false
            case .orderedSame: return index < other.index
            }
        }

        /// 최근 것이 앞 (nil 은 뒤). 둘이 같으면 nil (다음 키로).
        private static func newerFirst(_ lhs: Date?, _ rhs: Date?) -> Bool? {
            switch (lhs, rhs) {
            case let (lhs?, rhs?) where lhs != rhs: return lhs > rhs
            case (.some, nil): return true
            case (nil, .some): return false
            default: return nil
            }
        }
    }
}
