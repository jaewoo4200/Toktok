import Foundation
import Testing
@testable import ToktokCore

/// 기본 RankingConfig 의 종류 가중치. 기본값이 바뀌어도 테스트가 공식을 검증하도록 상수 대신 참조한다.
private let defaultKindWeight = RankingConfig().kindWeight

@Suite("Ranker")
struct RankerTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 24 * 3600

    private func candidate(
        _ id: String,
        kind: MatchKind = .prefix,
        score: Double,
        priority: Int = 100,
        usage: UsageStats? = nil,
        title: String? = nil,
        latched: Bool = false
    ) -> RankCandidate<String> {
        RankCandidate(
            id: id,
            match: MatchResult(kind: kind, score: score, ranges: []),
            kindPriority: priority,
            usage: usage,
            title: title ?? id,
            isLatched: latched
        )
    }

    /// queryHits 와 최근 선택 시각으로 사용 통계를 만든다. lastUsed 는 가장 최근 선택(없으면 30일 전).
    private func usage(hits: [String: Int] = [:], uses: [Date] = []) -> UsageStats {
        UsageStats(
            count: max(uses.count, hits.values.reduce(0, +)),
            lastUsed: uses.max() ?? now.addingTimeInterval(-30 * day),
            queryHits: hits,
            recentUses: uses.sorted()
        )
    }

    private func isClose(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) < 1e-9
    }

    // MARK: - 매처 순서

    @Test func emptyCandidatesRankToEmpty() {
        let ranked: [RankedItem<String>] = Ranker.rank([], query: "a", now: now)
        #expect(ranked.isEmpty)
    }

    @Test func matcherOrderWinsWithoutUsage() {
        let ranked = Ranker.rank(
            [
                candidate("fuzzy", kind: .fuzzy, score: 0.3),
                candidate("exact", kind: .exact, score: 1.0),
                candidate("prefix", kind: .prefix, score: 0.9),
            ],
            query: "safari",
            now: now
        )
        #expect(ranked.map(\.id) == ["exact", "prefix", "fuzzy"])
        #expect(ranked.map(\.match.kind) == [.exact, .prefix, .fuzzy])
        // 사용 기록이 없으면 점수는 base 그대로
        #expect(isClose(ranked[0].score, 1.0 + defaultKindWeight))
    }

    @Test func kindPriorityOrdersEqualMatches() {
        let app = candidate("app", score: 0.9, priority: 100)
        let folder = candidate("folder", score: 0.9, priority: 60)
        #expect(Ranker.rank([folder, app], query: "x", now: now).map(\.id) == ["app", "folder"])
        let difference = Ranker.score(app, query: "x", now: now) - Ranker.score(folder, query: "x", now: now)
        #expect(isClose(difference, defaultKindWeight * 0.4))
        #expect(isClose(difference, 0.1))
        // 범위를 벗어난 우선순위는 0...100 으로 자른다
        let big = candidate("big", score: 0.9, priority: 150)
        let negative = candidate("negative", score: 0.9, priority: -20)
        let zero = candidate("zero", score: 0.9, priority: 0)
        #expect(isClose(Ranker.score(big, query: "x", now: now), Ranker.score(app, query: "x", now: now)))
        #expect(isClose(Ranker.score(negative, query: "x", now: now), Ranker.score(zero, query: "x", now: now)))
    }

    @Test func kindWeightIsConfigurable() {
        let app = candidate("app", score: 0.80, priority: 100)
        let folder = candidate("folder", score: 0.85, priority: 0)
        // 기본 가중치(0.25)면 종류가 0.05 매칭 차이를 넘는다
        #expect(Ranker.rank([folder, app], query: "x", now: now).map(\.id) == ["app", "folder"])
        // 종류 가중치를 끄면 매칭 점수만 본다
        let flat = RankingConfig(kindWeight: 0)
        #expect(Ranker.rank([app, folder], query: "x", now: now, config: flat).map(\.id) == ["folder", "app"])
    }

    // MARK: - sameQueryCount

    @Test func oneSelectionWithExactQueryPutsItemFirst() throws {
        var ledger = UsageLedger()
        // 7일 창 밖에서 1회 선택 → recentUseCount 는 0 이고 sameQueryCount 만 1
        ledger.record(itemID: "weak", query: "SAF", at: now.addingTimeInterval(-10 * day))
        let stats = try #require(ledger.stats(for: "weak"))
        let candidates = [
            candidate("strong", kind: .exact, score: 1.0),
            candidate("weak", kind: .fuzzy, score: 0.25, priority: 0, usage: stats),
        ]
        // 같은 질의(정규화 후)면 1위
        #expect(Ranker.rank(candidates, query: "saf", now: now).map(\.id) == ["weak", "strong"])
        #expect(Ranker.rank(candidates, query: "  Saf ", now: now).map(\.id) == ["weak", "strong"])
        // 다른 질의에는 sameQueryCount 가 없다
        #expect(Ranker.rank(candidates, query: "sa", now: now).map(\.id) == ["strong", "weak"])
    }

    @Test func higherSameQueryCountWins() {
        let once = candidate("once", kind: .exact, score: 1.0, usage: usage(hits: ["q": 1]))
        let twice = candidate("twice", kind: .fuzzy, score: 0.3, usage: usage(hits: ["q": 2]))
        #expect(Ranker.rank([once, twice], query: "q", now: now).map(\.id) == ["twice", "once"])
    }

    // MARK: - recentUseCount

    @Test func recentUsesLiftItemForDifferentQuery() {
        // 'zqx' 로 고른 항목이 처음 입력하는 'zq' 에서도 올라온다 (RE-02 의 '다른 질의에서도 올라오는지')
        let recent = usage(hits: ["zqx": 3], uses: [-3, -2, -1].map { now.addingTimeInterval($0 * day) })
        let charlie = candidate("charlie", kind: .prefix, score: 0.86, usage: recent)
        let alpha = candidate("alpha", kind: .prefix, score: 0.95)
        #expect(Ranker.rank([alpha, charlie], query: "zq", now: now).map(\.id) == ["charlie", "alpha"])
    }

    @Test func usesOlderThanWindowDoNotLift() {
        let old = usage(hits: ["zqx": 3], uses: [-9, -8, -7.5].map { now.addingTimeInterval($0 * day) })
        let charlie = candidate("charlie", kind: .prefix, score: 0.86, usage: old)
        let alpha = candidate("alpha", kind: .prefix, score: 0.95)
        #expect(Ranker.rank([alpha, charlie], query: "zq", now: now).map(\.id) == ["alpha", "charlie"])
        // 창의 시작 시각(정확히 7일 전)은 창 안이다
        let edge = usage(uses: [now.addingTimeInterval(-UsageLedger.recentWindow)])
        let edgeCandidate = candidate("edge", kind: .prefix, score: 0.86, usage: edge)
        #expect(Ranker.rank([alpha, edgeCandidate], query: "zq", now: now).map(\.id) == ["edge", "alpha"])
    }

    @Test func recentWindowIsConfigurable() {
        let twoDaysAgo = usage(uses: [now.addingTimeInterval(-2 * day)])
        let used = candidate("used", score: 0.5, usage: twoDaysAgo)
        let better = candidate("better", score: 0.9)
        #expect(Ranker.rank([better, used], query: "x", now: now).map(\.id) == ["used", "better"])
        let oneDay = RankingConfig(recentWindow: day)
        #expect(Ranker.rank([better, used], query: "x", now: now, config: oneDay).map(\.id) == ["better", "used"])
    }

    @Test func moreRecentUsesWin() {
        let uses = (1...3).map { now.addingTimeInterval(-Double($0) * day) }
        let one = candidate("one", kind: .exact, score: 1.0, usage: usage(uses: Array(uses.prefix(1))))
        let three = candidate("three", kind: .fuzzy, score: 0.3, usage: usage(uses: uses))
        #expect(Ranker.rank([one, three], query: "x", now: now).map(\.id) == ["three", "one"])
    }

    @Test func sameQueryCountBeatsRecentUseCount() {
        // sameQueryCount 1 (7일 창 밖에서 1회) 대 recentUseCount 5 (질의 없이 최근 5회)
        let keyed = candidate("keyed", kind: .fuzzy, score: 0.3, usage: usage(hits: ["q": 1]))
        let busy = candidate(
            "busy", kind: .exact, score: 1.0,
            usage: usage(hits: ["other": 5], uses: (1...5).map { now.addingTimeInterval(-Double($0) * 3600) })
        )
        #expect(Ranker.rank([busy, keyed], query: "q", now: now).map(\.id) == ["keyed", "busy"])
    }

    // MARK: - 래치

    @Test func latchedItemBeatsHigherSameQueryCount() {
        // RE-02 의 '같은 질의에서 다른 항목 선택': sameQueryCount 2 인 래치 항목이 sameQueryCount 3 항목보다 위
        let recent = (1...3).map { now.addingTimeInterval(-Double($0) * day) }
        let charlie = candidate("charlie", kind: .exact, score: 1.0, usage: usage(hits: ["zqx": 3], uses: recent))
        let alpha = candidate(
            "alpha", kind: .fuzzy, score: 0.3,
            usage: usage(hits: ["zqx": 2], uses: Array(recent.prefix(2))),
            latched: true
        )
        #expect(Ranker.rank([charlie, alpha], query: "zqx", now: now).map(\.id) == ["alpha", "charlie"])
        // 사용 기록이 전혀 없어도 래치가 이긴다
        let bare = candidate("bare", kind: .fuzzy, score: 0.2, latched: true)
        #expect(Ranker.rank([charlie, bare], query: "zqx", now: now).map(\.id) == ["bare", "charlie"])
    }

    // MARK: - 빈 질의

    @Test func emptyQueryIgnoresSameQueryCount() {
        // 호출자는 빈 질의에서 isLatched 를 false 로 넘긴다
        let hits = candidate("hits", kind: .fuzzy, score: 0.3, usage: usage(hits: ["": 9, "saf": 9]))
        let match = candidate("match", kind: .exact, score: 1.0)
        for query in ["", "   ", "\t"] {
            #expect(Ranker.rank([hits, match], query: query, now: now).map(\.id) == ["match", "hits"])
            #expect(isClose(Ranker.score(hits, query: query, now: now), 0.3 + defaultKindWeight))
        }
        // 빈 질의에서도 recentUseCount 는 쓴다
        let recent = candidate("recent", kind: .fuzzy, score: 0.3, usage: usage(uses: [now.addingTimeInterval(-day)]))
        #expect(Ranker.rank([match, recent], query: "", now: now).map(\.id) == ["recent", "match"])
    }

    // MARK: - 동점 처리

    @Test func lastUsedThenTitleBreakTies() {
        // 같은 base, sameQueryCount·recentUseCount 0 (마지막 사용은 7일 창 밖)
        let older = candidate("older", score: 0.9, usage: UsageStats(count: 1, lastUsed: now.addingTimeInterval(-20 * day)))
        let newer = candidate("newer", score: 0.9, usage: UsageStats(count: 1, lastUsed: now.addingTimeInterval(-10 * day)))
        let never = candidate("never", score: 0.9)
        #expect(Ranker.rank([never, older, newer], query: "x", now: now).map(\.id) == ["newer", "older", "never"])

        // lastUsed 도 같으면 제목 사전순, 대소문자 무시 ("alpha" < "Beta" < "charlie")
        let beta = candidate("b", score: 0.9, title: "Beta")
        let alpha = candidate("a", score: 0.9, title: "alpha")
        let charlie = candidate("c", score: 0.9, title: "charlie")
        #expect(Ranker.rank([charlie, beta, alpha], query: "x", now: now).map(\.id) == ["a", "b", "c"])
    }

    @Test func fullTiesKeepInputOrder() {
        let first = candidate("first", score: 0.9, title: "Same")
        let second = candidate("second", score: 0.9, title: "same")
        let third = candidate("third", score: 0.9, title: "SAME")
        #expect(Ranker.rank([first, second, third], query: "x", now: now).map(\.id) == ["first", "second", "third"])
        #expect(Ranker.rank([third, first, second], query: "x", now: now).map(\.id) == ["third", "first", "second"])
    }

    // MARK: - 점수

    @Test func scoreFormulaMatchesDocumentation() {
        let uses = (1...3).map { now.addingTimeInterval(-Double($0) * day) }
        let item = candidate("item", kind: .prefix, score: 0.9, priority: 60, usage: usage(hits: ["q": 2], uses: uses), latched: true)
        let base = 0.9 + defaultKindWeight * 0.6
        #expect(isClose(Ranker.score(item, query: "q", now: now), 1e6 + 2 * 1e4 + 3 * 2 + base))
        var unlatched = item
        unlatched.isLatched = false
        #expect(isClose(Ranker.score(unlatched, query: "Q ", now: now), 2 * 1e4 + 3 * 2 + base))
    }

    @Test func scoreIsMonotonicWithRankOrder() {
        let hoursAgo = { (h: Double) in self.now.addingTimeInterval(-h * 3600) }
        let candidates = [
            candidate("plainFolder", kind: .prefix, score: 0.9, priority: 60),
            candidate("used2", kind: .fuzzy, score: 0.3, usage: usage(uses: [hoursAgo(1), hoursAgo(2)])),
            candidate("key1used1", kind: .wordStart, score: 0.7, usage: usage(hits: ["q": 1], uses: [hoursAgo(3)])),
            candidate("latched", kind: .fuzzy, score: 0.2, priority: 0, latched: true),
            candidate("plainExact", kind: .exact, score: 1.0),
            candidate("key2", kind: .fuzzy, score: 0.25, usage: usage(hits: ["q": 2])),
            candidate("key1used3", kind: .fuzzy, score: 0.3, usage: usage(hits: ["q": 1], uses: [hoursAgo(1), hoursAgo(5), hoursAgo(9)])),
            candidate("used1", kind: .exact, score: 1.0, usage: usage(uses: [hoursAgo(30)])),
            candidate("plainApp", kind: .prefix, score: 0.9, priority: 100),
            candidate("oldUse", kind: .exact, score: 1.0, priority: 0, usage: usage(hits: ["other": 4], uses: [now.addingTimeInterval(-8 * day)])),
        ]
        let ranked = Ranker.rank(candidates, query: "q", now: now)
        #expect(ranked.map(\.id) == [
            "latched", "key2", "key1used3", "key1used1", "used2", "used1",
            "plainExact", "plainApp", "plainFolder", "oldUse",
        ])
        for (upper, lower) in zip(ranked, ranked.dropFirst()) {
            #expect(upper.score > lower.score, "\(upper.id) \(upper.score) should outscore \(lower.id) \(lower.score)")
        }
        // rank 의 점수는 score(_:) 와 같고 match 도 그대로 넘긴다
        for item in ranked {
            let source = candidates.first { $0.id == item.id }!
            #expect(item.score == Ranker.score(source, query: "q", now: now))
            #expect(item.match == source.match)
        }
    }
}
