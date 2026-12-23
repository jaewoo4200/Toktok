import AppKit
import Observation
import os
import ToktokCore

/// URL 기록(Core `URLHistory`)을 JSON 으로 저장·복원하는 얇은 어댑터 (SPEC F-09 URL 기록, Alfred URL 기록 대응).
/// 저장 위치: ~/Library/Application Support/Toktok/url-history.json (테스트는 임시 폴더를 넘긴다).
///
/// - 기록은 설정 `urlHistoryEnabled` 가 켜져 있을 때만 한다. 끄면 설정 창이 `removeAll()` 로 쌓인 기록을 지운다.
/// - 보관 기간(`urlHistoryRetention`)은 읽을 때(시작), 기록할 때, 찾을 때, 설정을 바꿀 때(`applyRetention`) 적용해 디스크에도 남기지 않는다.
/// - 주소의 사용자 이름·비밀번호는 기록하지 않는다 (Core `URLHistory.record`).
/// - 기록에서 지운 주소(하나·모두·만료)는 학습 장부(usage.json)에서도 그 항목 ID(`itemID(for:)`)를 지운다 (`forgetUsage`).
/// - 바뀔 때마다 바로 쓴다 (주소를 열 때 한 번이라 드물다). 읽었는데 해석할 수 없으면 `.bak` 으로 옮기고 빈 기록으로 시작한다.
/// - @Observable: 설정 창의 '저장된 주소 N개' 가 런처에서 열거나 지운 것을 바로 따라간다.
@MainActor
@Observable
final class URLHistoryStore {
    static let shared = URLHistoryStore()

    private(set) var history: URLHistory
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let forgetUsage: @MainActor (Set<String>) -> Void
    /// 테스트를 돌리는 호스트 앱이 실제 기록 파일을 열었을 때: 읽기만 하고 쓰지 않는다 (테스트가 실제 기록·학습에 닿지 않게)
    @ObservationIgnored private let isReadOnly: Bool
    private static let log = Logger(subsystem: "com.jaewoolee.toktok", category: "URLHistoryStore")

    /// 기본 저장 위치 (테스트 host 에서는 임시 폴더 아래, `AppDataLocation`)
    nonisolated static var defaultFileURL: URL {
        AppDataLocation.applicationSupport.appending(path: "url-history.json", directoryHint: .notDirectory)
    }

    /// 테스트는 임시 파일, 테스트용 설정, 가짜 시계, 가짜 학습 지우기를 넘긴다
    init(
        fileURL: URL? = nil,
        settings: SettingsStore = .shared,
        now: @escaping @MainActor () -> Date = { Date() },
        forgetUsage: @escaping @MainActor (Set<String>) -> Void = URLHistoryStore.forgetInAppUsage
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.settings = settings
        self.now = now
        self.forgetUsage = forgetUsage
        isReadOnly = fileURL == nil && ClipboardHistory.isHostingTests
        history = Self.load(from: self.fileURL)
        applyRetention()
    }

    /// URL 기록 항목의 결과·학습 ID
    nonisolated static func itemID(for url: String) -> String {
        "urlHistory:\(url)"
    }

    /// 앱의 학습 장부에서 항목을 지운다 (앱 위임자가 없으면 할 일 없음)
    static func forgetInAppUsage(_ itemIDs: Set<String>) {
        (NSApp.delegate as? AppDelegate)?.usageStore?.forget(itemIDs: itemIDs)
    }

    /// 연 주소를 기록한다 (설정이 꺼져 있으면 아무것도 하지 않는다)
    func record(_ url: URL) {
        guard settings.urlHistoryEnabled else { return }
        history.record(url.absoluteString, at: now())
        applyRetention()
        save()
    }

    /// 보관 기간 안의 기록 가운데 검색어로 시작하는 것 (최근 순)
    func matches(_ text: String, limit: Int) -> [URLHistoryEntry] {
        guard settings.urlHistoryEnabled else { return [] }
        applyRetention()
        return history.matches(text, limit: limit)
    }

    func remove(_ url: String) {
        guard history.remove(url) else { return }
        save()
        if !isReadOnly { forgetUsage([Self.itemID(for: url)]) }
    }

    func removeAll() {
        let urls = history.entries.map(\.url)
        guard !urls.isEmpty else { return }
        history.removeAll()
        save()
        if !isReadOnly { forgetUsage(Set(urls.map(Self.itemID))) }
    }

    /// 보관 기간이 지난 기록을 지운다 (설정 창이 기간을 바꿀 때도 부른다)
    func applyRetention() {
        let cutoff = now().addingTimeInterval(-settings.urlHistoryRetention.interval)
        // 지울 것이 없으면 관찰되는 `history` 를 건드리지 않는다 (검색할 때마다 설정 창이 다시 그려지지 않게)
        guard history.entries.contains(where: { $0.lastOpened < cutoff }) else { return }
        let expired = history.prune(olderThan: cutoff)
        guard !expired.isEmpty else { return }
        save()
        if !isReadOnly { forgetUsage(Set(expired.map(Self.itemID))) }
    }

    // MARK: - 저장

    private func save() {
        guard !isReadOnly else { return }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(history)
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("URL 기록 저장 실패: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func load(from url: URL) -> URLHistory {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return URLHistory()
        } catch {
            log.error("URL 기록 읽기 실패: \(error.localizedDescription, privacy: .public)")
            return URLHistory()
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(URLHistory.self, from: data)
        } catch {
            log.error("URL 기록이 손상되어 백업 후 새로 시작합니다: \(error.localizedDescription, privacy: .public)")
            let backup = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: url, to: backup)
            return URLHistory()
        }
    }
}
