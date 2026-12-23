import Foundation
import Testing
@testable import ToktokCore

@Suite("UsageLedger")
struct UsageLedgerTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 24 * 3600

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    // MARK: - queryKey

    @Test func queryKeyNormalizesTrimsAndCollapsesWhitespace() {
        #expect(UsageLedger.queryKey("SAF") == "saf")
        #expect(UsageLedger.queryKey("  Saf  ") == "saf")
        #expect(UsageLedger.queryKey("Café") == "cafe")
        #expect(UsageLedger.queryKey(" Visual   Studio \t\n Code ") == "visual studio code")
        #expect(UsageLedger.queryKey("사파리  열기") == "사파리 열기")
        #expect(UsageLedger.queryKey("") == "")
        #expect(UsageLedger.queryKey(" \t\n ") == "")
    }

    // MARK: - record

    @Test func recordCreatesEntry() throws {
        var ledger = UsageLedger()
        ledger.record(itemID: "app:Safari", query: "saf", at: start)
        let stats = try #require(ledger.stats(for: "app:Safari"))
        #expect(stats.count == 1)
        #expect(stats.lastUsed == start)
        #expect(stats.queryHits == ["saf": 1])
        #expect(stats.recentUses == [start])
        #expect(ledger.stats(for: "app:Notes") == nil)
    }

    @Test func recordNormalizesQueries() throws {
        var ledger = UsageLedger()
        for query in ["SAF", "saf ", "  Saf", "Café", "Sys   Set", "sys\tset"] {
            ledger.record(itemID: "x", query: query, at: start)
        }
        let stats = try #require(ledger.stats(for: "x"))
        #expect(stats.count == 6)
        #expect(stats.queryHits == ["saf": 3, "cafe": 1, "sys set": 2])
        #expect(Set(ledger.latches.keys) == ["saf", "cafe", "sys set"])
    }

    @Test func emptyQueryCountsSelectionWithoutQueryHitOrLatch() throws {
        var ledger = UsageLedger()
        ledger.record(itemID: "x", query: "", at: start)
        ledger.record(itemID: "x", query: "   ", at: at(1))
        let stats = try #require(ledger.stats(for: "x"))
        #expect(stats.count == 2)
        #expect(stats.queryHits.isEmpty)
        #expect(stats.recentUses == [start, at(1)])
        #expect(stats.lastUsed == at(1))
        #expect(ledger.latches.isEmpty)
    }

    @Test func repeatedRecordsAccumulate() throws {
        var ledger = UsageLedger()
        ledger.record(itemID: "x", query: "a", at: start)
        ledger.record(itemID: "x", query: "b", at: at(60))
        ledger.record(itemID: "x", query: "a", at: at(120))
        let stats = try #require(ledger.stats(for: "x"))
        #expect(stats.count == 3)
        #expect(stats.queryHits == ["a": 2, "b": 1])
        #expect(stats.recentUses == [start, at(60), at(120)])
        #expect(stats.lastUsed == at(120))
    }

    @Test func lastUsedNeverGoesBackwards() throws {
        var ledger = UsageLedger()
        ledger.record(itemID: "x", query: "a", at: at(100))
        ledger.record(itemID: "x", query: "a", at: start)
        let stats = try #require(ledger.stats(for: "x"))
        #expect(stats.count == 2)
        #expect(stats.lastUsed == at(100))
        // recentUses 는 시계가 뒤로 가도 오래된 것부터 유지된다
        #expect(stats.recentUses == [start, at(100)])
    }

    // MARK: - 래치

    @Test func latchTransitions() throws {
        var ledger = UsageLedger()

        // 없음 → 약 (새 항목)
        ledger.record(itemID: "charlie", query: "zqx", at: at(1))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "charlie", isStrong: false, updatedAt: at(1)))

        // 같은 항목 다시 선택: 약 → 강
        ledger.record(itemID: "charlie", query: "zqx", at: at(2))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "charlie", isStrong: true, updatedAt: at(2)))

        // 이미 강이면 시각만 갱신
        ledger.record(itemID: "charlie", query: "zqx", at: at(3))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "charlie", isStrong: true, updatedAt: at(3)))

        // 다른 항목 선택: 강 → 약으로 낮추되 항목 유지
        ledger.record(itemID: "alpha", query: "zqx", at: at(4))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "charlie", isStrong: false, updatedAt: at(4)))

        // 다른 항목 다시 선택: 약 → 항목 교체 (약)
        ledger.record(itemID: "alpha", query: "zqx", at: at(5))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "alpha", isStrong: false, updatedAt: at(5)))

        // 교체된 항목을 다시 고르면 강
        ledger.record(itemID: "alpha", query: "zqx", at: at(6))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "alpha", isStrong: true, updatedAt: at(6)))

        // 래치는 sameQueryCount 와 별개다 (charlie 3 대 alpha 3)
        #expect(try #require(ledger.stats(for: "charlie")).queryHits["zqx"] == 3)
        #expect(try #require(ledger.stats(for: "alpha")).queryHits["zqx"] == 3)
    }

    @Test func weakLatchIsReplacedByDifferentItem() {
        var ledger = UsageLedger()
        ledger.record(itemID: "a", query: "q", at: at(1))
        ledger.record(itemID: "b", query: "q", at: at(2))
        #expect(ledger.latch(for: "q") == Latch(itemID: "b", isStrong: false, updatedAt: at(2)))
    }

    @Test func latchesArePerQuery() {
        var ledger = UsageLedger()
        ledger.record(itemID: "a", query: "zqx", at: at(1))
        ledger.record(itemID: "a", query: "zqx", at: at(2))
        ledger.record(itemID: "b", query: "zq", at: at(3))
        #expect(ledger.latch(for: "zqx") == Latch(itemID: "a", isStrong: true, updatedAt: at(2)))
        #expect(ledger.latch(for: "zq") == Latch(itemID: "b", isStrong: false, updatedAt: at(3)))
        #expect(ledger.latches.count == 2)
    }

    @Test func latchLookupNormalizesAndIgnoresEmptyQuery() {
        var ledger = UsageLedger()
        ledger.record(itemID: "x", query: "Visual  Studio", at: start)
        #expect(ledger.latch(for: "visual studio")?.itemID == "x")
        #expect(ledger.latch(for: "  VISUAL \t STUDIO ")?.itemID == "x")
        #expect(ledger.latch(for: "visual") == nil)
        #expect(ledger.latch(for: "") == nil)
        #expect(ledger.latch(for: "   ") == nil)
        // 빈 키로 래치가 저장돼 있어도 빈 질의는 nil
        let manual = UsageLedger(latches: ["": Latch(itemID: "x", isStrong: true, updatedAt: start)])
        #expect(manual.latch(for: "") == nil)
    }

    // MARK: - 상한

    @Test func queryHitsCapDropsLeastUsedQuery() throws {
        var ledger = UsageLedger()
        let busy = (0..<(UsageLedger.maxQueriesPerItem - 1)).map { "q\($0)" }
        for query in busy {
            ledger.record(itemID: "x", query: query, at: start)
            ledger.record(itemID: "x", query: query, at: start)
        }
        ledger.record(itemID: "x", query: "rare", at: start)
        #expect(try #require(ledger.stats(for: "x")).queryHits.count == UsageLedger.maxQueriesPerItem)

        ledger.record(itemID: "x", query: "zz new", at: at(1))
        let hits = try #require(ledger.stats(for: "x")).queryHits
        #expect(hits.count == UsageLedger.maxQueriesPerItem)
        #expect(hits["rare"] == nil)
        #expect(hits["zz new"] == 1)
        #expect(busy.allSatisfy { hits[$0] == 2 })
    }

    @Test func queryHitsCapNeverDropsJustRecordedQuery() throws {
        var ledger = UsageLedger()
        let busy = (0..<UsageLedger.maxQueriesPerItem).map { "q\($0)" }
        for query in busy {
            ledger.record(itemID: "x", query: query, at: start)
            ledger.record(itemID: "x", query: query, at: start)
        }
        // 새 질의는 1회로 가장 적게 쓰였지만 버리지 않는다 (사전순으로도 맨 앞)
        ledger.record(itemID: "x", query: "a new", at: at(1))
        let hits = try #require(ledger.stats(for: "x")).queryHits
        #expect(hits.count == UsageLedger.maxQueriesPerItem)
        #expect(hits["a new"] == 1)
        #expect(busy.filter { hits[$0] == nil }.count == 1)
    }

    @Test func recentUsesCapKeepsNewest() throws {
        var ledger = UsageLedger()
        let total = UsageLedger.maxRecentUses + 5
        for i in 0..<total {
            ledger.record(itemID: "x", query: "", at: at(Double(i)))
        }
        let stats = try #require(ledger.stats(for: "x"))
        #expect(stats.count == total)
        #expect(stats.recentUses.count == UsageLedger.maxRecentUses)
        #expect(stats.recentUses.first == at(5))
        #expect(stats.recentUses.last == at(Double(total - 1)))
        #expect(stats.recentUses == stats.recentUses.sorted())
    }

    @Test func itemCapDropsOldestLastUsed() {
        var entries: [String: UsageStats] = [:]
        for i in 0..<UsageLedger.maxItems {
            entries["item\(i)"] = UsageStats(count: 1, lastUsed: at(Double(i)))
        }
        var ledger = UsageLedger(entries: entries)
        ledger.record(itemID: "newest", query: "n", at: at(10_000))
        #expect(ledger.entries.count == UsageLedger.maxItems)
        #expect(ledger.stats(for: "item0") == nil)
        #expect(ledger.stats(for: "item1") != nil)
        #expect(ledger.stats(for: "newest") != nil)

        // 기존 항목을 다시 기록하면 늘어나지 않으므로 버리지 않는다
        ledger.record(itemID: "item1", query: "n", at: at(10_001))
        #expect(ledger.entries.count == UsageLedger.maxItems)
        #expect(ledger.stats(for: "item2") != nil)
    }

    @Test func itemCapNeverDropsJustRecordedItem() {
        var entries: [String: UsageStats] = [:]
        for i in 0..<UsageLedger.maxItems {
            entries["item\(i)"] = UsageStats(count: 1, lastUsed: at(Double(i)))
        }
        var ledger = UsageLedger(entries: entries)
        // 시계가 뒤로 가서 방금 기록한 항목의 lastUsed 가 가장 오래돼도 남는다
        ledger.record(itemID: "backdated", query: "b", at: at(-1_000))
        #expect(ledger.entries.count == UsageLedger.maxItems)
        #expect(ledger.stats(for: "backdated")?.lastUsed == at(-1_000))
        #expect(ledger.stats(for: "item0") == nil)
    }

    // MARK: - prune

    @Test func pruneRemovesOldEntriesLatchesAndRecentUses() throws {
        var ledger = UsageLedger()
        let cutoff = start.addingTimeInterval(-UsageLedger.retention)
        // 오래된 항목 + 그 래치
        ledger.record(itemID: "old", query: "o", at: start.addingTimeInterval(-40 * day))
        // 최근에도 쓴 항목: 오래된 선택 시각과 오래된 질의의 래치만 사라진다
        ledger.record(itemID: "fresh", query: "stale", at: start.addingTimeInterval(-40 * day))
        ledger.record(itemID: "fresh", query: "f", at: start.addingTimeInterval(-10 * day))
        ledger.record(itemID: "fresh", query: "f", at: start.addingTimeInterval(-1 * day))
        // 경계(정확히 cutoff)는 남는다
        ledger.record(itemID: "edge", query: "e", at: cutoff)

        ledger.prune(olderThan: cutoff)

        #expect(ledger.stats(for: "old") == nil)
        #expect(ledger.latch(for: "o") == nil)
        #expect(ledger.latch(for: "stale") == nil)

        let fresh = try #require(ledger.stats(for: "fresh"))
        #expect(fresh.recentUses == [start.addingTimeInterval(-10 * day), start.addingTimeInterval(-1 * day)])
        #expect(fresh.lastUsed == start.addingTimeInterval(-1 * day))
        #expect(ledger.latch(for: "f") == Latch(itemID: "fresh", isStrong: true, updatedAt: start.addingTimeInterval(-1 * day)))

        let edge = try #require(ledger.stats(for: "edge"))
        #expect(edge.recentUses == [cutoff])
        #expect(ledger.latch(for: "e")?.itemID == "edge")

        #expect(Set(ledger.entries.keys) == ["fresh", "edge"])
        #expect(Set(ledger.latches.keys) == ["f", "e"])
    }

    @Test func pruneKeepsEverythingFresh() {
        var ledger = UsageLedger()
        ledger.record(itemID: "a", query: "a", at: start)
        ledger.record(itemID: "b", query: "b", at: at(10))
        let before = ledger
        ledger.prune(olderThan: start.addingTimeInterval(-UsageLedger.retention))
        #expect(ledger == before)
    }

    @Test func removeAllClearsEntriesAndLatches() {
        var ledger = UsageLedger()
        ledger.record(itemID: "a", query: "a", at: start)
        ledger.removeAll()
        #expect(ledger.entries.isEmpty)
        #expect(ledger.latches.isEmpty)
        #expect(ledger == UsageLedger())
    }

    // MARK: - useCount

    @Test func useCountSinceIsInclusive() {
        let stats = UsageStats(count: 4, lastUsed: at(1), recentUses: [at(-2), at(-1), start, at(1)])
        #expect(stats.useCount(since: start) == 2)
        #expect(stats.useCount(since: at(-1)) == 3)
        #expect(stats.useCount(since: at(0.5)) == 1)
        #expect(stats.useCount(since: at(2)) == 0)
        #expect(stats.useCount(since: .distantPast) == 4)
        #expect(UsageStats(lastUsed: start).useCount(since: .distantPast) == 0)
        // 순서가 어긋난 배열도 센다
        let unordered = UsageStats(count: 3, lastUsed: at(5), recentUses: [at(5), at(-5), at(3)])
        #expect(unordered.useCount(since: start) == 2)
    }

    // MARK: - Codable

    @Test func jsonRoundTrip() throws {
        var ledger = UsageLedger()
        ledger.record(itemID: "app:Safari", query: "saf", at: start)
        ledger.record(itemID: "app:Safari", query: "saf", at: at(30))
        ledger.record(itemID: "file:/tmp/a.txt", query: "a txt", at: at(60))
        ledger.record(itemID: "file:/tmp/a.txt", query: "", at: at(90))
        let data = try JSONEncoder().encode(ledger)
        let decoded = try JSONDecoder().decode(UsageLedger.self, from: data)
        #expect(decoded == ledger)
        #expect(decoded.latch(for: "saf") == Latch(itemID: "app:Safari", isStrong: true, updatedAt: at(30)))
        #expect(decoded.stats(for: "file:/tmp/a.txt")?.recentUses == [at(60), at(90)])
    }

    @Test func decodesOldJSONWithoutRecentUsesAndLatches() throws {
        let json = """
        {"entries":{
          "app:Safari":{"count":3,"lastUsed":800000000,"queryHits":{"saf":2}},
          "app:Notes":{"count":1,"lastUsed":800000100}
        }}
        """
        let ledger = try JSONDecoder().decode(UsageLedger.self, from: Data(json.utf8))
        #expect(ledger.latches.isEmpty)
        #expect(ledger.stats(for: "app:Safari") == UsageStats(count: 3, lastUsed: start, queryHits: ["saf": 2], recentUses: []))
        #expect(ledger.stats(for: "app:Notes") == UsageStats(count: 1, lastUsed: at(100)))

        // 예전 데이터에 이어서 기록해도 동작한다
        var updated = ledger
        updated.record(itemID: "app:Safari", query: "saf", at: at(200))
        #expect(updated.stats(for: "app:Safari")?.queryHits == ["saf": 3])
        #expect(updated.stats(for: "app:Safari")?.recentUses == [at(200)])
        #expect(updated.latch(for: "saf") == Latch(itemID: "app:Safari", isStrong: false, updatedAt: at(200)))

        let empty = try JSONDecoder().decode(UsageLedger.self, from: Data("{}".utf8))
        #expect(empty == UsageLedger())
    }

    @Test func removingItemIDsForgetsStatsAndLatchesPointingAtThem() {
        var ledger = UsageLedger()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        ledger.record(itemID: "urlHistory:https://a.example.com", query: "a", at: date)
        ledger.record(itemID: "app:Safari", query: "sa", at: date)
        ledger.record(itemID: "urlHistory:https://a.example.com", query: "ex", at: date)
        let removed = ledger.remove(itemIDs: ["urlHistory:https://a.example.com"])
        #expect(removed)
        #expect(ledger.stats(for: "urlHistory:https://a.example.com") == nil)
        #expect(ledger.latch(for: "a") == nil)
        #expect(ledger.latch(for: "ex") == nil)
        #expect(ledger.latch(for: "sa")?.itemID == "app:Safari")
        let again = ledger.remove(itemIDs: ["urlHistory:https://a.example.com"])
        let empty = ledger.remove(itemIDs: [])
        #expect(!again)
        #expect(!empty)
    }

}
