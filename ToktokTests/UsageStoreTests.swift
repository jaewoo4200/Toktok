import Foundation
import Testing
import ToktokCore
@testable import Toktok

@Suite("UsageStore")
@MainActor
struct UsageStoreTests {
    private static let day: TimeInterval = 24 * 60 * 60
    /// UsageStore 의 저장 지연 (원본은 private 이라 같은 값을 적는다)
    private static let saveDelay: Duration = .seconds(2)

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func decodeLedger(at url: URL) throws -> UsageLedger {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(UsageLedger.self, from: Data(contentsOf: url))
    }

    private func writeLedger(_ ledger: UsageLedger, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(ledger).write(to: url)
    }

    @Test func missingFileStartsEmptyWithoutCreatingIt() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let store = UsageStore(fileURL: file)
        #expect(store.ledger.entries.isEmpty)
        #expect(!exists(file))
    }

    @Test func flushRoundTripsThroughJSON() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let store = UsageStore(fileURL: file)
        store.record(itemID: "app:/Applications/Safari.app", query: "saf")
        store.record(itemID: "app:/Applications/Safari.app", query: "saf")
        store.record(itemID: "file:/Users/me/메모.txt", query: "메모")
        store.flush()

        let reloaded = UsageStore(fileURL: file)
        let safari = try #require(reloaded.stats(for: "app:/Applications/Safari.app"))
        #expect(safari.count == 2)
        #expect(safari.queryHits == ["saf": 2])
        #expect(reloaded.stats(for: "file:/Users/me/메모.txt")?.count == 1)
        #expect(Set(reloaded.ledger.entries.keys) == Set(store.ledger.entries.keys))
        // 날짜는 ISO 8601 문자열(초 단위)로 저장하므로 1초 미만은 버려진다
        let original = try #require(store.stats(for: "app:/Applications/Safari.app"))
        #expect(abs(safari.lastUsed.timeIntervalSince(original.lastUsed)) < 1)
        #expect(try decodeLedger(at: file).entries.count == 2)
    }

    /// 바뀐 것이 없으면 flush 는 쓰지 않는다 (다른 인스턴스가 저장한 학습을 시작 시점 값으로 덮어쓰지 않게)
    @Test func flushWithoutChangesDoesNotWrite() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let store = UsageStore(fileURL: file)
        store.flush()
        #expect(!exists(file), "기록이 없으면 파일을 만들지 않는다")

        store.record(itemID: "a", query: "a")
        store.flush()
        #expect(exists(file))
        // 저장한 뒤 바뀐 것이 없으면 다시 쓰지 않는다
        store.flush()
        #expect(try decodeLedger(at: file).stats(for: "a")?.count == 1)
    }

    /// 다른 인스턴스가 나중에 저장한 학습을 이쪽 종료(flush)가 지우지 않는다
    @Test func idleInstanceDoesNotOverwriteOtherInstanceOnFlush() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let idle = UsageStore(fileURL: file)
        let active = UsageStore(fileURL: file)
        active.record(itemID: "learned", query: "l")
        active.flush()
        let written = try Data(contentsOf: file)

        idle.flush()
        #expect(try Data(contentsOf: file) == written)
        #expect(try decodeLedger(at: file).stats(for: "learned")?.count == 1)
    }

    @Test func flushCreatesMissingParentFolders() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a/b/usage.json")

        let store = UsageStore(fileURL: file)
        store.record(itemID: "x", query: "x")
        store.flush()
        #expect(exists(file))
    }

    @Test func corruptFileIsMovedToBakAndStartsEmpty() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")
        let backup = dir.appending(path: "usage.json.bak")
        try Data("{ 망가진 json".utf8).write(to: file)
        // 이전 백업이 있어도 새 손상 파일로 교체된다
        try Data("old backup".utf8).write(to: backup)

        let store = UsageStore(fileURL: file)
        #expect(store.ledger.entries.isEmpty)
        #expect(!exists(file))
        #expect(try Data(contentsOf: backup) == Data("{ 망가진 json".utf8))

        // 이후 저장은 정상 위치에 새 파일로
        store.record(itemID: "x", query: "x")
        store.flush()
        #expect(try decodeLedger(at: file).stats(for: "x")?.count == 1)
    }

    /// 보존 기간은 UsageLedger.retention (RE-02: 31일)
    @Test func loadDropsEntriesOlderThanRetention() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")
        let now = Date()
        var ledger = UsageLedger()
        ledger.record(itemID: "old", query: "o", at: now.addingTimeInterval(-UsageLedger.retention - 2 * Self.day))
        ledger.record(itemID: "recent", query: "r", at: now.addingTimeInterval(-UsageLedger.retention + 2 * Self.day))
        ledger.record(itemID: "today", query: "t", at: now)
        try writeLedger(ledger, to: file)

        let store = UsageStore(fileURL: file)
        #expect(store.stats(for: "old") == nil)
        #expect(store.stats(for: "recent") != nil)
        #expect(store.stats(for: "today") != nil)
    }

    @Test func recordWritesAfterDebounceAndRestartsTheTimer() async throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let store = UsageStore(fileURL: file)
        store.record(itemID: "a", query: "a")
        #expect(!exists(file), "기록 직후에는 쓰지 않는다")

        // 2초가 지나기 전에 다시 기록하면 예약이 뒤로 밀린다. 두 기록 사이의 멈춤(1초)은 시나리오의 일부(입력 간격)라 그대로 둔다.
        try await Task.sleep(for: .seconds(1))
        #expect(!exists(file), "첫 기록 1초 뒤에는 아직 쓰지 않았다")
        let secondRecord = ContinuousClock.now
        store.record(itemID: "b", query: "b")

        // 파일이 생긴 시각으로 본다: 예약이 밀렸으면 두 번째 기록 2초 뒤, 밀리지 않았으면 첫 기록 2초 뒤(두 번째 기록 약 1초 뒤)에 생긴다.
        // 기계가 느려도 늦게 생길 뿐 일찍 생기지는 않으므로, 고정 시간 뒤 '아직 없음' 을 보는 것보다 흔들리지 않는다.
        await TestSupport.waitUntil(timeout: .seconds(10), "디바운스 저장") { exists(file) }
        let elapsed = ContinuousClock.now - secondRecord
        #expect(elapsed >= Self.saveDelay - .milliseconds(100), "두 번째 기록 \(elapsed) 뒤에 썼다 (2초 뒤여야 한다)")
        let saved = try decodeLedger(at: file)
        #expect(saved.stats(for: "a") != nil)
        #expect(saved.stats(for: "b") != nil)
    }

    @Test func flushWritesImmediatelyAndCancelsPendingSave() async throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let store = UsageStore(fileURL: file)
        store.record(itemID: "a", query: "a")
        store.flush()
        #expect(exists(file))

        // 예약됐던 저장이 남아 있으면 2초 뒤 파일이 다시 생긴다. 지금 기록한 대조 저장소의 같은 지연 저장이 끝날 때까지 기다린 뒤 본다
        // (남은 예약이 있었다면 그보다 먼저 돌았다).
        try FileManager.default.removeItem(at: file)
        let control = dir.appending(path: "control.json")
        let pacer = UsageStore(fileURL: control)
        pacer.record(itemID: "c", query: "c")
        await TestSupport.waitUntil(timeout: .seconds(10), "대조 저장소의 지연 저장") { exists(control) }
        #expect(!exists(file))
        // 두 저장소 모두 끝까지 살아 있어야 남은 예약이 (있다면) 실제로 돈다 (약한 참조)
        withExtendedLifetime((store, pacer)) {}
    }

    @Test func resetClearsAndSavesImmediately() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "usage.json")

        let store = UsageStore(fileURL: file)
        store.record(itemID: "a", query: "a")
        store.flush()
        store.reset()

        #expect(store.stats(for: "a") == nil)
        #expect(try decodeLedger(at: file).entries.isEmpty)
    }
}
