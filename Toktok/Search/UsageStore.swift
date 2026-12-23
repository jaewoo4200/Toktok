import Foundation
import os
import ToktokCore

/// UsageLedger(Core, 순수 값) 를 JSON 으로 저장/복원하는 얇은 어댑터.
/// 저장 위치: ~/Library/Application Support/Toktok/usage.json
/// 쓰기는 디바운스(약 2초)하고, 앱 종료 시 `flush()` 로 즉시 저장한다.
/// 바뀐 것(record/reset)이 없으면 쓰지 않는다. 같은 파일을 쓰는 다른 인스턴스의 학습을 시작 시점 값으로 덮어쓰지 않게.
@MainActor
final class UsageStore {
    private(set) var ledger: UsageLedger

    /// 이보다 오래 쓰지 않은 항목은 불러올 때 버린다.
    /// 학습 보존 기간 (RE-02: 31일)
    private static let retention: TimeInterval = UsageLedger.retention
    private static let saveDelay: Duration = .seconds(2)
    private static let log = Logger(subsystem: "com.jaewoolee.toktok", category: "UsageStore")

    private let fileURL: URL
    /// 예약된 저장 작업 (항상 하나만 유지)
    private var pendingSave: Task<Void, Never>?
    /// 마지막 저장 뒤 기록이 바뀌었는지. 불러올 때의 보존 기간 정리는 변경으로 치지 않는다.
    private var isDirty = false

    /// 기본 저장 위치 (테스트 host 에서는 임시 폴더 아래, `AppDataLocation`)
    nonisolated static var defaultFileURL: URL {
        AppDataLocation.applicationSupport.appending(path: "usage.json", directoryHint: .notDirectory)
    }

    init(fileURL: URL? = nil) {
        let url = fileURL ?? Self.defaultFileURL
        self.fileURL = url
        var ledger = Self.load(from: url)
        ledger.prune(olderThan: Date().addingTimeInterval(-Self.retention))
        self.ledger = ledger
    }

    func stats(for itemID: String) -> UsageStats? {
        ledger.stats(for: itemID)
    }

    func record(itemID: String, query: String) {
        ledger.record(itemID: itemID, query: query, at: Date())
        isDirty = true
        scheduleSave()
    }

    /// 바뀐 것이 있으면 즉시 저장 (예약된 저장은 취소한다)
    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        guard isDirty else { return }
        write()
    }

    func reset() {
        ledger.removeAll()
        isDirty = true
        flush()
    }

    /// 항목들을 학습에서 잊는다 (그 항목의 통계와 그 항목을 가리키는 래치). 지운 것이 있으면 바로 저장한다.
    /// URL 기록에서 주소를 지우면 그 주소가 든 항목 ID 도 usage.json 에 남지 않게 한다.
    func forget(itemIDs: Set<String>) {
        guard ledger.remove(itemIDs: itemIDs) else { return }
        isDirty = true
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
            self.write()
        }
    }

    private func write() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(ledger)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            isDirty = false
        } catch {
            Self.log.error("사용 기록 저장 실패: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - 불러오기

    /// 파일이 없으면 빈 기록. 읽었는데 해석할 수 없으면 `.bak` 으로 옮겨 두고 빈 기록으로 시작한다.
    private static func load(from url: URL) -> UsageLedger {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return UsageLedger()
        } catch {
            log.error("사용 기록 읽기 실패: \(error.localizedDescription, privacy: .public)")
            return UsageLedger()
        }

        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(UsageLedger.self, from: data)
        } catch {
            log.error("사용 기록이 손상되어 백업 후 새로 시작합니다: \(error.localizedDescription, privacy: .public)")
            backUpCorruptFile(at: url)
            return UsageLedger()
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
            log.error("손상된 사용 기록 백업 실패: \(error.localizedDescription, privacy: .public)")
        }
    }
}
