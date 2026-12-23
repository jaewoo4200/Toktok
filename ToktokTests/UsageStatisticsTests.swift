import Foundation
import Observation
import Testing
import ToktokCore
@testable import Toktok

/// 사용 통계 어댑터 (F-54). 임시 폴더의 stats.json 만 쓴다 (실제 ~/Library 의 파일은 건드리지 않는다).
@Suite("UsageStatistics")
@MainActor
struct UsageStatisticsTests {
    /// UsageStatistics 의 저장 지연 (원본은 private 이라 같은 값을 적는다)
    private static let saveDelay: Duration = .seconds(2)

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func decodeLedger(at url: URL) throws -> UsageStatisticsLedger {
        try JSONDecoder().decode(UsageStatisticsLedger.self, from: Data(contentsOf: url))
    }

    @Test func missingFileStartsEmptyWithoutCreatingIt() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")

        let statistics = UsageStatistics(fileURL: file)
        #expect(statistics.ledger == UsageStatisticsLedger())
        #expect(!exists(file))

        // 바뀐 것이 없으면 flush 해도 파일을 만들지 않는다 (앱 종료 때마다 쓰지 않게)
        statistics.flush()
        #expect(!exists(file))
    }

    @Test func flushRoundTripsThroughJSON() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")

        let statistics = UsageStatistics(fileURL: file)
        statistics.record(.panelDoubleTap)
        statistics.record(.panelDoubleTap)
        statistics.record(.search)
        statistics.record(.openApp)
        statistics.flush()
        #expect(exists(file))

        let reloaded = UsageStatistics(fileURL: file)
        #expect(reloaded.ledger == statistics.ledger)
        #expect(reloaded.ledger.totals() == [.panelDoubleTap: 2, .search: 1, .openApp: 1])
        #expect(reloaded.ledger.days.keys.sorted() == [UsageStatisticsLedger.dayKey(Date())])
        #expect(try decodeLedger(at: file).totalCount == 4)
    }

    @Test func flushCreatesMissingParentFolders() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a/b/stats.json")

        let statistics = UsageStatistics(fileURL: file)
        statistics.record(.search)
        statistics.flush()
        #expect(exists(file))
    }

    @Test func corruptFileIsMovedToBakAndStartsEmpty() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")
        let backup = dir.appending(path: "stats.json.bak")
        try Data("{ 망가진 json".utf8).write(to: file)
        // 이전 백업이 있어도 새 손상 파일로 교체된다
        try Data("old backup".utf8).write(to: backup)

        let statistics = UsageStatistics(fileURL: file)
        #expect(statistics.ledger == UsageStatisticsLedger())
        #expect(!exists(file))
        #expect(try Data(contentsOf: backup) == Data("{ 망가진 json".utf8))

        // 이후 저장은 정상 위치에 새 파일로
        statistics.record(.contact)
        statistics.flush()
        #expect(try decodeLedger(at: file).total(for: .contact) == 1)
    }

    @Test func loadPrunesDaysOlderThanRetentionAndKeepsUnknownCategories() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")
        let now = Date()
        let calendar = Calendar.current
        let oldDay = UsageStatisticsLedger.dayKey(try #require(calendar.date(byAdding: .day, value: -(UsageStatistics.retentionDays + 5), to: now)))
        let recentDay = UsageStatisticsLedger.dayKey(try #require(calendar.date(byAdding: .day, value: -30, to: now)))
        let today = UsageStatisticsLedger.dayKey(now)
        let saved = UsageStatisticsLedger(days: [
            oldDay: ["search": 3],
            recentDay: ["search": 1, "future.feature": 2],
        ])
        try JSONEncoder().encode(saved).write(to: file)

        let statistics = UsageStatistics(fileURL: file)
        #expect(Set(statistics.ledger.days.keys) == [recentDay])

        // 모르는 카테고리 키는 저장을 거쳐도 남는다
        statistics.record(.search)
        statistics.flush()
        let written = try decodeLedger(at: file)
        #expect(written.days[recentDay] == ["search": 1, "future.feature": 2])
        #expect(written.days[today]?["search"] == 1)
        #expect(written.days[oldDay] == nil)
    }

    @Test func recordWritesAfterDebounceAndRestartsTheTimer() async throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")

        let statistics = UsageStatistics(fileURL: file)
        statistics.record(.panelDoubleTap)
        #expect(!exists(file), "기록 직후에는 쓰지 않는다")

        // 2초가 지나기 전에 다시 기록하면 예약이 뒤로 밀린다. 두 기록 사이의 멈춤(1초)은 시나리오의 일부(입력 간격)라 그대로 둔다.
        try await Task.sleep(for: .seconds(1))
        #expect(!exists(file), "첫 기록 1초 뒤에는 아직 쓰지 않았다")
        let secondRecord = ContinuousClock.now
        statistics.record(.search)

        // 파일이 생긴 시각으로 본다: 예약이 밀렸으면 두 번째 기록 2초 뒤(분리된 작업이 쓰므로 그보다 조금 더), 밀리지 않았으면 두 번째 기록 약 1초 뒤.
        // 기계가 느려도 늦게 생길 뿐 일찍 생기지는 않으므로, 고정 시간 뒤 '아직 없음' 을 보는 것보다 흔들리지 않는다.
        await TestSupport.waitUntil(timeout: .seconds(10), "디바운스 저장") { exists(file) }
        let elapsed = ContinuousClock.now - secondRecord
        #expect(elapsed >= Self.saveDelay - .milliseconds(100), "두 번째 기록 \(elapsed) 뒤에 썼다 (2초 뒤여야 한다)")
        let saved = try decodeLedger(at: file)
        #expect(saved.totals() == [.panelDoubleTap: 1, .search: 1])
    }

    @Test func recordDuringBackgroundSaveGoesIntoNextSave() async throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")

        let statistics = UsageStatistics(fileURL: file)
        statistics.record(.openApp)
        await TestSupport.waitUntil(timeout: .seconds(5), "첫 저장") { exists(file) }
        #expect(try decodeLedger(at: file).totalCount == 1)

        statistics.record(.openFile)
        #expect(try decodeLedger(at: file).totalCount == 1, "새 기록은 다음 저장 전까지 파일에 없다")
        await TestSupport.waitUntil(timeout: .seconds(5), "다음 저장") {
            (try? decodeLedger(at: file).totalCount) == 2
        }
    }

    @Test func flushWritesImmediatelyAndCancelsPendingSave() async throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")

        let statistics = UsageStatistics(fileURL: file)
        statistics.record(.webSearch)
        statistics.flush()
        #expect(exists(file))
        #expect(try decodeLedger(at: file).total(for: .webSearch) == 1)

        // 예약됐던 저장이 남아 있으면 2초 뒤 파일이 다시 생긴다. 지금 기록한 대조 통계의 같은 지연 저장이 끝날 때까지 기다린 뒤 본다
        // (남은 예약이 있었다면 그보다 먼저 돌았다).
        try FileManager.default.removeItem(at: file)
        let control = dir.appending(path: "control.json")
        let pacer = UsageStatistics(fileURL: control)
        pacer.record(.search)
        await TestSupport.waitUntil(timeout: .seconds(10), "대조 통계의 지연 저장") { exists(control) }
        #expect(!exists(file))
        // 둘 다 끝까지 살아 있어야 남은 예약이 (있다면) 실제로 돈다 (약한 참조)
        withExtendedLifetime((statistics, pacer)) {}
    }

    @Test func resetClearsAndSavesImmediately() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "stats.json")

        let statistics = UsageStatistics(fileURL: file)
        statistics.record(.command)
        statistics.flush()
        statistics.reset()

        #expect(statistics.ledger == UsageStatisticsLedger())
        #expect(try decodeLedger(at: file) == UsageStatisticsLedger())

        // 기록 직후(디바운스 전)에 초기화해도 즉시 빈 기록이 저장된다
        statistics.record(.command)
        statistics.reset()
        #expect(try decodeLedger(at: file) == UsageStatisticsLedger())
    }

    @Test func recordNotifiesObservers() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let statistics = UsageStatistics(fileURL: dir.appending(path: "stats.json"))

        let changed = ChangeFlag()
        withObservationTracking {
            _ = statistics.ledger
        } onChange: {
            changed.value = true
        }
        #expect(!changed.value)
        statistics.record(.search)
        #expect(changed.value, "통계 창이 기록 증가를 바로 따라가야 한다")
        statistics.flush()
    }
}

/// withObservationTracking 의 onChange(Sendable 클로저) 에서 바꾸는 플래그
private final class ChangeFlag: @unchecked Sendable {
    var value = false
}
