import Foundation
import os
import SQLite3
import ToktokCore

/// 복사한 앱 (기록 당시 맨 앞 앱)
struct ClipboardSource: Equatable, Sendable {
    var bundleID: String?
    var name: String?
    /// 번들 경로 (아이콘용)
    var path: String?
}

/// 클립보드 기록의 디스크 저장소 (F-13).
///
/// 위치: `<directory>/history.sqlite` (항목 표) + `<directory>/images/<id>.png` (이미지 원본).
/// 텍스트(평문·RTF)와 이미지 미리보기는 표 안에 인라인으로, 이미지 원본은 파일로 둔다. 폴더 권한은 0700.
///
/// 계약:
/// - `entries` 는 최신순 요약이다 (텍스트는 앞 `ClipboardSearch.textLimit` 글자만). 전체 텍스트·서식·이미지는 `text(for:)` 등으로 읽는다.
/// - `add` 는 같은 지문의 항목이 있으면 새로 넣지 않고 그 항목의 시각과 복사한 앱만 갱신해 맨 앞으로 올린다 (`ClipboardRules.duplicate`).
///   메모리에 없으면 DB 에서 한 번 더 찾는다 (같은 DB 를 쓰는 다른 톡톡 인스턴스가 넣은 행).
/// - 쓰기는 바로 SQLite 에 반영된다 (따로 저장할 필요 없음). 실패는 로그만 남기고 메모리 상태는 디스크와 맞춘다.
@MainActor
final class ClipboardStore {
    /// 새로 기록할 내용
    struct NewEntry {
        var kind: ClipboardContentKind
        var fingerprint: String
        var source: ClipboardSource?
        var text: String?
        var rtf: Data?
        var imagePNG: Data?
        var imageWidth = 0
        var imageHeight = 0
        var thumbnail: Data?
        var filePaths: [String] = []
    }

    private(set) var entries: [ClipboardEntry] = []
    let directory: URL
    let imagesDirectory: URL

    private let database: SQLiteDatabase
    /// 마지막으로 `entries` 를 읽었을 때의 `PRAGMA data_version`. 다른 연결(다른 톡톡 인스턴스)이 커밋하면 값이 바뀐다.
    private var loadedDataVersion: Int?
    private static let log = Logger(subsystem: "com.jaewoolee.toktok", category: "ClipboardStore")

    init(directory: URL) throws {
        self.directory = directory
        imagesDirectory = directory.appending(path: "images", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
        // 복사한 내용에는 민감한 것이 섞일 수 있다. 다른 사용자가 읽지 못하게 한다.
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        database = try SQLiteDatabase(path: directory.appending(path: "history.sqlite").path)
        try database.execute("PRAGMA journal_mode = WAL")
        try database.execute("""
            CREATE TABLE IF NOT EXISTS entries (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                fingerprint TEXT NOT NULL,
                copied_at REAL NOT NULL,
                first_copied_at REAL NOT NULL,
                source_bundle_id TEXT,
                source_name TEXT,
                source_path TEXT,
                text TEXT,
                char_count INTEGER NOT NULL DEFAULT 0,
                rtf BLOB,
                image_width INTEGER NOT NULL DEFAULT 0,
                image_height INTEGER NOT NULL DEFAULT 0,
                image_bytes INTEGER NOT NULL DEFAULT 0,
                thumbnail BLOB,
                files TEXT
            )
            """)
        try database.execute("CREATE INDEX IF NOT EXISTS entries_copied_at ON entries (copied_at)")
        try database.execute("CREATE INDEX IF NOT EXISTS entries_fingerprint ON entries (fingerprint)")
        entries = try loadEntries()
        loadedDataVersion = dataVersion()
    }

    /// 다른 프로세스(전역 입력·기록을 맡은 다른 톡톡 인스턴스)가 DB 를 바꿨으면 `entries` 를 다시 읽는다. 바뀐 것이 없으면 아무 일도 하지 않는다 (PRAGMA 하나).
    /// 같은 연결의 자기 쓰기는 data_version 을 바꾸지 않으므로 메모리 목록과 어긋나지 않는다.
    @discardableResult
    func reloadIfChangedElsewhere() -> Bool {
        let version = dataVersion()
        guard version != loadedDataVersion else { return false }
        loadedDataVersion = version
        do {
            entries = try loadEntries()
        } catch {
            Self.log.error("reload after external change failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        return true
    }

    private func dataVersion() -> Int? {
        try? database.queryFirst("PRAGMA data_version") { $0.int(0) }
    }

    func entry(id: String) -> ClipboardEntry? {
        entries.first { $0.id == id }
    }

    // MARK: - 쓰기

    /// 새 내용을 기록한다. 같은 내용이 이미 있으면 그 항목을 갱신해 돌려준다. 실패하면 nil.
    @discardableResult
    func add(_ new: NewEntry, at date: Date) -> ClipboardEntry? {
        if let existing = ClipboardRules.duplicate(of: new.fingerprint, in: entries) {
            return touch(id: existing.id, at: date, source: new.source)
        }
        if let stored = storedEntry(fingerprint: new.fingerprint) {
            return adopt(stored, at: date, source: new.source)
        }
        let id = UUID().uuidString
        var imageBytes = 0
        if let png = new.imagePNG {
            do {
                try png.write(to: imageURL(id: id), options: .atomic)
                imageBytes = png.count
            } catch {
                Self.log.error("image write failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        let text = new.text
        let characterCount = text?.count ?? 0
        let filesJSON = new.filePaths.isEmpty ? nil : (try? JSONEncoder().encode(new.filePaths)).flatMap { String(data: $0, encoding: .utf8) }
        do {
            try database.execute(
                """
                INSERT INTO entries (id, kind, fingerprint, copied_at, first_copied_at, source_bundle_id, source_name, source_path,
                                     text, char_count, rtf, image_width, image_height, image_bytes, thumbnail, files)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    .text(id), .text(new.kind.rawValue), .text(new.fingerprint),
                    .double(date.timeIntervalSince1970), .double(date.timeIntervalSince1970),
                    .optionalText(new.source?.bundleID), .optionalText(new.source?.name), .optionalText(new.source?.path),
                    .optionalText(text), .int(characterCount), .optionalBlob(new.rtf),
                    .int(new.imageWidth), .int(new.imageHeight), .int(imageBytes),
                    .optionalBlob(new.thumbnail), .optionalText(filesJSON),
                ]
            )
        } catch {
            Self.log.error("insert failed: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(at: imageURL(id: id))
            return nil
        }
        let entry = ClipboardEntry(
            id: id,
            kind: new.kind,
            copiedAt: date,
            fingerprint: new.fingerprint,
            sourceBundleID: new.source?.bundleID,
            sourceName: new.source?.name,
            sourcePath: new.source?.path,
            textPreview: text.map { String($0.prefix(ClipboardSearch.textLimit)) } ?? "",
            characterCount: characterCount,
            imageWidth: new.imageWidth,
            imageHeight: new.imageHeight,
            imageByteCount: imageBytes,
            filePaths: new.filePaths,
            hasRichText: new.rtf != nil,
            thumbnail: new.thumbnail
        )
        insertSorted(entry)
        return entry
    }

    /// 항목의 시각을 갱신해 맨 앞으로 올린다 (다시 복사했거나 톡톡에서 붙여넣었을 때). `source` 가 있으면 복사한 앱도 바꾼다.
    @discardableResult
    func touch(id: String, at date: Date, source: ClipboardSource? = nil) -> ClipboardEntry? {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              let entry = persistTouch(entries[index], at: date, source: source) else { return nil }
        entries.remove(at: index)
        insertSorted(entry)
        return entry
    }

    /// DB 에 있지만 메모리에 없는 같은 지문의 행 (다른 인스턴스가 넣었다). 가장 최근 것 하나.
    private func storedEntry(fingerprint: String) -> ClipboardEntry? {
        do {
            return try database.queryFirst(
                "SELECT \(Self.summaryColumns) FROM entries WHERE fingerprint = ? ORDER BY copied_at DESC LIMIT 1",
                [.text(fingerprint)]
            ) { Self.summary(from: $0) } ?? nil
        } catch {
            Self.log.error("fingerprint lookup failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// DB 에서 찾은 행의 시각(과 `source` 가 있으면 복사한 앱)을 갱신하고 메모리에 넣는다
    private func adopt(_ stored: ClipboardEntry, at date: Date, source: ClipboardSource?) -> ClipboardEntry? {
        guard let entry = persistTouch(stored, at: date, source: source) else { return nil }
        insertSorted(entry)
        return entry
    }

    /// 시각과 (`source` 가 있으면) 복사한 앱을 DB 에 쓰고 바뀐 항목을 돌려준다. 실패하면 nil (메모리는 그대로).
    private func persistTouch(_ original: ClipboardEntry, at date: Date, source: ClipboardSource?) -> ClipboardEntry? {
        var entry = original
        entry.copiedAt = date
        if let source {
            entry.sourceBundleID = source.bundleID
            entry.sourceName = source.name
            entry.sourcePath = source.path
        }
        do {
            try database.execute(
                "UPDATE entries SET copied_at = ?, source_bundle_id = ?, source_name = ?, source_path = ? WHERE id = ?",
                [.double(date.timeIntervalSince1970), .optionalText(entry.sourceBundleID), .optionalText(entry.sourceName),
                 .optionalText(entry.sourcePath), .text(entry.id)]
            )
        } catch {
            Self.log.error("touch failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        return entry
    }

    func delete(ids: [String]) {
        guard !ids.isEmpty else { return }
        let removing = Set(ids)
        do {
            try database.transaction {
                for id in ids {
                    try database.execute("DELETE FROM entries WHERE id = ?", [.text(id)])
                }
            }
        } catch {
            Self.log.error("delete failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        for entry in entries where removing.contains(entry.id) && entry.kind == .image {
            try? FileManager.default.removeItem(at: imageURL(id: entry.id))
        }
        entries.removeAll { removing.contains($0.id) }
    }

    func deleteAll() {
        do {
            try database.execute("DELETE FROM entries")
        } catch {
            Self.log.error("delete all failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        entries = []
        let fileManager = FileManager.default
        if let files = try? fileManager.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: nil) {
            for file in files { try? fileManager.removeItem(at: file) }
        }
        try? database.execute("VACUUM")
    }

    /// `since` 이후(그 시각 포함)에 복사한 항목을 지운다 (런처 `clear` 의 최근 N분). 지운 ID 를 돌려준다.
    /// 다른 인스턴스가 쓴 행도 지우도록 먼저 DB 변경을 확인한다.
    @discardableResult
    func delete(copiedSince date: Date) -> [String] {
        reloadIfChangedElsewhere()
        let ids = ClipboardRules.idsCopied(since: date, in: entries)
        delete(ids: ids)
        return ids
    }

    /// 보관 개수·기간을 넘긴 항목을 지운다. 지운 개수를 돌려준다.
    @discardableResult
    func prune(maxCount: Int, maxAge: TimeInterval, now: Date) -> Int {
        prune(maxCount: maxCount, maxAge: { _ in maxAge }, now: now)
    }

    /// 종류마다 보관 기간이 다른 정리 (설정의 텍스트·이미지·파일 기간)
    @discardableResult
    func prune(maxCount: Int, maxAge: (ClipboardContentKind) -> TimeInterval, now: Date) -> Int {
        let expired = ClipboardRules.expiredIDs(in: entries, maxCount: maxCount, maxAge: maxAge, now: now)
        delete(ids: expired)
        return expired.count
    }

    // MARK: - 내용 읽기

    /// 전체 평문 (텍스트 항목)
    func text(for id: String) -> String? {
        try? database.queryFirst("SELECT text FROM entries WHERE id = ?", [.text(id)]) { $0.text(0) } ?? nil
    }

    /// 서식 있는 텍스트 (RTF). 없으면 nil.
    func richText(for id: String) -> Data? {
        try? database.queryFirst("SELECT rtf FROM entries WHERE id = ?", [.text(id)]) { $0.blob(0) } ?? nil
    }

    /// 이미지 원본 PNG 경로 (이미지 항목)
    func imageURL(id: String) -> URL {
        imagesDirectory.appending(path: "\(id).png", directoryHint: .notDirectory)
    }

    /// 표와 이미지 파일이 차지하는 디스크 크기 (바이트)
    func diskUsage() -> Int64 {
        let fileManager = FileManager.default
        var total: Int64 = 0
        let urls = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let images = (try? fileManager.contentsOfDirectory(at: imagesDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        for url in urls + images {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    // MARK: - 내부

    private func insertSorted(_ entry: ClipboardEntry) {
        let index = entries.firstIndex { $0.copiedAt <= entry.copiedAt } ?? entries.endIndex
        entries.insert(entry, at: index)
    }

    private func loadEntries() throws -> [ClipboardEntry] {
        var loaded: [ClipboardEntry] = []
        try database.query("SELECT \(Self.summaryColumns) FROM entries ORDER BY copied_at DESC") { row in
            if let entry = Self.summary(from: row) { loaded.append(entry) }
        }
        return loaded
    }

    /// `entries` 요약을 만드는 열 (순서는 `summary(from:)` 와 맞춘다)
    private static let summaryColumns = """
        id, kind, fingerprint, copied_at, source_bundle_id, source_name, source_path,
        substr(text, 1, \(ClipboardSearch.textLimit)), char_count, rtf IS NOT NULL,
        image_width, image_height, image_bytes, thumbnail, files
        """

    private static func summary(from row: SQLiteDatabase.Row) -> ClipboardEntry? {
        guard let id = row.text(0), let kind = row.text(1).flatMap(ClipboardContentKind.init(rawValue:)) else { return nil }
        let files = row.text(14)
            .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) } ?? []
        return ClipboardEntry(
            id: id,
            kind: kind,
            copiedAt: Date(timeIntervalSince1970: row.double(3)),
            fingerprint: row.text(2) ?? "",
            sourceBundleID: row.text(4),
            sourceName: row.text(5),
            sourcePath: row.text(6),
            textPreview: row.text(7) ?? "",
            characterCount: row.int(8),
            imageWidth: row.int(10),
            imageHeight: row.int(11),
            imageByteCount: row.int(12),
            filePaths: files,
            hasRichText: row.int(9) != 0,
            thumbnail: row.blob(13)
        )
    }
}

// MARK: - SQLite

/// libsqlite3 의 얇은 감싸개. 한 연결, 메인 액터에서만 쓴다.
final class SQLiteDatabase {
    enum Value {
        case text(String)
        case int(Int)
        case double(Double)
        case blob(Data)
        case null

        static func optionalText(_ value: String?) -> Value { value.map(Value.text) ?? .null }
        static func optionalBlob(_ value: Data?) -> Value { value.map(Value.blob) ?? .null }
    }

    struct Error: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// 결과 한 줄 (열 번호는 0부터)
    struct Row {
        fileprivate let statement: OpaquePointer

        func text(_ column: Int32) -> String? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL,
                  let pointer = sqlite3_column_text(statement, column) else { return nil }
            return String(cString: pointer)
        }

        func int(_ column: Int32) -> Int {
            Int(sqlite3_column_int64(statement, column))
        }

        func double(_ column: Int32) -> Double {
            sqlite3_column_double(statement, column)
        }

        func blob(_ column: Int32) -> Data? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let pointer = sqlite3_column_blob(statement, column) else { return Data() }
            return Data(bytes: pointer, count: count)
        }
    }

    private var handle: OpaquePointer?

    init(path: String) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "열 수 없음"
            sqlite3_close(handle)
            handle = nil
            throw Error(message: "SQLite 열기 실패 (\(path)): \(message)")
        }
        sqlite3_busy_timeout(handle, 2000)
    }

    deinit {
        sqlite3_close(handle)
    }

    func execute(_ sql: String, _ values: [Value] = []) throws {
        try withStatement(sql, values) { statement in
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW { result = sqlite3_step(statement) }
            guard result == SQLITE_DONE else { throw lastError() }
        }
    }

    func query(_ sql: String, _ values: [Value] = [], row: (Row) throws -> Void) throws {
        try withStatement(sql, values) { statement in
            while true {
                let result = sqlite3_step(statement)
                if result == SQLITE_DONE { return }
                guard result == SQLITE_ROW else { throw lastError() }
                try row(Row(statement: statement))
            }
        }
    }

    func queryFirst<T>(_ sql: String, _ values: [Value] = [], map: (Row) -> T) throws -> T? {
        var first: T?
        try query(sql, values) { row in
            if first == nil { first = map(row) }
        }
        return first
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    // MARK: - 내부

    /// SQLITE_TRANSIENT: 바인딩한 값을 SQLite 가 복사한다
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func withStatement(_ sql: String, _ values: [Value], _ body: (OpaquePointer) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw lastError()
        }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .text(let string):
                result = sqlite3_bind_text(statement, index, string, -1, Self.transient)
            case .int(let int):
                result = sqlite3_bind_int64(statement, index, sqlite3_int64(int))
            case .double(let double):
                result = sqlite3_bind_double(statement, index, double)
            case .blob(let data):
                result = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), Self.transient)
                }
            case .null:
                result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw lastError() }
        }
        try body(statement)
    }

    private func lastError() -> Error {
        Error(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite 오류")
    }
}
