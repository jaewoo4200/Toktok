import Foundation
import Observation
import os
import ToktokCore

/// 사용 통계(F-54) 로그. 저장은 메인 액터 밖(분리된 작업)에서도 하므로 액터에 묶이지 않는 전역으로 둔다.
private let statisticsLog = Logger(subsystem: "com.jaewoolee.toktok", category: "UsageStatistics")

/// UsageStatisticsLedger(Core, 순수 값) 를 JSON 으로 저장/복원하는 얇은 어댑터 (SPEC F-54).
/// 저장 위치: ~/Library/Application Support/Toktok/stats.json
///
/// - 기록은 메인 액터에서 ledger 만 고치고, 쓰기는 마지막 기록 후 약 2초 디바운스한다.
/// - 쓰기(인코딩 + atomic write)는 ledger 의 값 복사본을 들고 분리된 작업에서 해 메인 스레드를 막지 않는다.
///   쓰는 동안 들어온 기록은 새 예약 저장(다음 저장)에 들어간다.
/// - 앱 종료 시 `flush()` 로 즉시(동기) 저장한다.
/// - @Observable 이라 통계 창이 기록이 늘 때마다 바로 따라간다.
@MainActor
@Observable
final class UsageStatistics {
    static let shared = UsageStatistics()

    private(set) var ledger: UsageStatisticsLedger

    /// 불러올 때 이보다 오래된 날은 버린다 (일 단위)
    static let retentionDays = UsageStatisticsLedger.defaultRetentionDays
    private static let saveDelay: Duration = .seconds(2)

    private let writer: StatisticsFileWriter
    /// ledger 를 바꿀 때마다 1씩 는다. 늦게 끝난 오래된 저장이 새 저장을 덮지 않도록 쓰기 쪽에서 비교한다.
    @ObservationIgnored private var generation: UInt64 = 0
    /// 예약된 저장 작업 (항상 하나만 유지)
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    /// 기본 저장 위치 (테스트 host 에서는 임시 폴더 아래, `AppDataLocation`)
    nonisolated static var defaultFileURL: URL {
        AppDataLocation.applicationSupport.appending(path: "stats.json", directoryHint: .notDirectory)
    }

    init(fileURL: URL? = nil) {
        let url = fileURL ?? Self.defaultFileURL
        writer = StatisticsFileWriter(fileURL: url)
        var ledger = Self.load(from: url)
        ledger.prune(keepingDays: Self.retentionDays, now: Date())
        self.ledger = ledger
    }

    func record(_ category: UsageCategory) {
        ledger.record(category, at: Date())
        generation &+= 1
        scheduleSave()
    }

    /// 즉시 동기 저장 (앱 종료용). 예약된 저장은 취소한다. 분리된 작업이 쓰는 중이면 끝나기를 기다렸다가 최신 값을 쓴다.
    /// 마지막 저장 뒤로 바뀐 것이 없으면 쓰지 않는다 (기록이 한 번도 없으면 파일을 만들지 않는다).
    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        writer.write(ledger, generation: generation)
    }

    /// 모두 지우고 즉시 저장
    func reset() {
        ledger = UsageStatisticsLedger()
        generation &+= 1
        flush()
    }

    // MARK: - 저장

    /// 마지막 기록 후 2초 뒤에 저장한다. 그 사이 다시 기록되면 예약을 미룬다.
    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled, let self else { return }
            self.pendingSave = nil
            self.saveInBackground()
        }
    }

    /// 지금 ledger 의 값 복사본을 분리된 작업에서 쓴다.
    private func saveInBackground() {
        let snapshot = ledger
        let generation = self.generation
        let writer = self.writer
        Task.detached(priority: .utility) {
            writer.write(snapshot, generation: generation)
        }
    }

    // MARK: - 불러오기

    /// 파일이 없으면 빈 기록. 읽었는데 해석할 수 없으면 `.bak` 으로 옮겨 두고 빈 기록으로 시작한다.
    private static func load(from url: URL) -> UsageStatisticsLedger {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return UsageStatisticsLedger()
        } catch {
            statisticsLog.error("사용 통계 읽기 실패: \(error.localizedDescription, privacy: .public)")
            return UsageStatisticsLedger()
        }

        do {
            return try JSONDecoder().decode(UsageStatisticsLedger.self, from: data)
        } catch {
            statisticsLog.error("사용 통계가 손상되어 백업 후 새로 시작합니다: \(error.localizedDescription, privacy: .public)")
            backUpCorruptFile(at: url)
            return UsageStatisticsLedger()
        }
    }

    private static func backUpCorruptFile(at url: URL) {
        let backup = url.appendingPathExtension("bak")
        do {
            if FileManager.default.fileExists(atPath: backup.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: backup)
            }
            try FileManager.default.moveItem(at: url, to: backup)
        } catch {
            statisticsLog.error("손상된 사용 통계 백업 실패: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// stats.json 쓰기. 메인 액터의 `flush()` 와 분리된 작업의 저장이 겹쳐도 한 번에 하나씩 쓰고,
/// 이미 쓴 것보다 오래된(작거나 같은) 세대는 건너뛴다. 그래서 늦게 끝난 예전 저장이 새 저장을 덮지 않는다.
private final class StatisticsFileWriter: @unchecked Sendable {
    let fileURL: URL
    /// `writtenGeneration` 과 파일 쓰기를 함께 보호한다
    private let lock = NSLock()
    /// 마지막으로 파일에 쓴 세대. 불러온 직후는 0 (아직 바뀐 것이 없음).
    private var writtenGeneration: UInt64 = 0

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func write(_ ledger: UsageStatisticsLedger, generation: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        guard generation > writtenGeneration else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(ledger)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            writtenGeneration = generation
        } catch {
            // 실패하면 세대를 올리지 않으므로 다음 저장이나 flush 가 다시 쓴다.
            statisticsLog.error("사용 통계 저장 실패: \(error.localizedDescription, privacy: .public)")
        }
    }
}
