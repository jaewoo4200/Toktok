import Foundation
import Observation
import ToktokCore

/// 스니펫과 스니펫 모음 저장소. `~/Library/Application Support/Toktok/` 의 두 파일에 따로 저장한다.
/// - `snippets.json`: 스니펫 JSON 배열 (예전 형식 그대로. /Applications 의 예전 Release 도 같은 파일을 읽으므로 최상위 형식을 바꾸지 않는다.
///   새 필드 autoExpand·collectionID·richText 는 예전 앱이 모르는 키라 무시한다).
/// - `snippet-collections.json`: 모음(`SnippetCollection`) JSON 배열 (목록 순서 = 설정 창 순서).
/// 설정 창(SnippetSettingsView)이 고치면 0.5초 뒤 바뀐 파일만 한 번에 쓴다. 테스트는 임시 파일 경로를 넘긴다.
///
/// 원본 보존 규칙 (다음 저장이 사용자의 파일을 덮어쓰지 않게, 두 파일이 따로 적용한다):
/// - 읽었는데 해석할 수 없으면 `<이름>.bak` (이미 있으면 `<이름>.<yyyyMMdd-HHmmss>.bak`) 으로 옮기고 빈 목록으로 시작한다.
///   `lastError` 에 백업 경로를 넣는다. 옮기지 못하면 그 파일의 저장을 막는다.
/// - 읽기 자체가 실패하면(권한 등) 옮기지 않고 그 파일의 저장을 막는다. 읽지 못한 파일은 절대 덮어쓰지 않는다.
///
/// 모음과 스니펫의 관계: 스니펫의 `collectionID` 가 모음을 가리킨다. 모음을 지우면 그 안 스니펫은 모음 없음(nil)이 된다.
/// 없는 모음을 가리키는 스니펫은 모음 없음으로 다룬다 (`collection(for:)`).
@MainActor
@Observable
final class SnippetStore {
    static let shared = SnippetStore()

    var snippets: [Snippet] {
        didSet {
            snippetsChanged = true
            scheduleSave()
        }
    }

    var collections: [SnippetCollection] {
        didSet {
            collectionsChanged = true
            scheduleSave()
        }
    }

    /// 설정 창 스니펫 목록에서 골라 보일 스니펫 (클립보드 뷰어 ⌘S "스니펫으로 저장" 등 바깥에서 새 스니펫을 열 때).
    /// `SnippetSettingsView` 가 보이면 이 스니펫을 고르고 nil 로 비운다. 저장하지 않는다.
    var requestedSelectionID: String?

    @ObservationIgnored private var snippetsFile: GuardedJSONFile
    @ObservationIgnored private var collectionsFile: GuardedJSONFile
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var snippetsChanged = false
    @ObservationIgnored private var collectionsChanged = false
    /// 마지막으로 읽기/쓰기에 실패한 이유 (설정 창 표시용). 두 파일의 안내를 줄바꿈으로 잇는다.
    private(set) var lastError: String?

    /// snippets.json 저장을 막았는지 (읽지 못한 파일을 덮어쓰지 않도록)
    var isWriteBlocked: Bool { snippetsFile.isWriteBlocked }
    /// snippet-collections.json 저장을 막았는지
    var isCollectionsWriteBlocked: Bool { collectionsFile.isWriteBlocked }
    /// 두 파일 모두 저장할 수 있는지. 아니면 새로 더한 스니펫·모음이 메모리에만 남다가 앱을 끄면 사라지므로,
    /// 바깥에서 더하는 경로(모음 가져오기, 클립 ⌘S '스니펫으로 저장')는 이 값이 false 면 더하지 않고 실패를 알린다.
    var canSave: Bool { !isWriteBlocked && !isCollectionsWriteBlocked }

    nonisolated static var defaultFileURL: URL {
        AppDataLocation.applicationSupport.appending(path: "snippets.json", directoryHint: .notDirectory)
    }

    /// 모음 파일 이름. 스니펫 파일과 같은 폴더에 둔다.
    nonisolated static let collectionsFileName = "snippet-collections.json"

    /// `collectionsFileURL` 을 비우면 `fileURL` 과 같은 폴더의 `snippet-collections.json`
    init(fileURL: URL = SnippetStore.defaultFileURL, collectionsFileURL: URL? = nil) {
        let collectionsURL = collectionsFileURL
            ?? fileURL.deletingLastPathComponent().appending(path: Self.collectionsFileName, directoryHint: .notDirectory)
        var snippetsFile = GuardedJSONFile(url: fileURL, label: "스니펫")
        var collectionsFile = GuardedJSONFile(url: collectionsURL, label: "스니펫 모음")
        let loadedSnippets: [Snippet] = snippetsFile.load()
        let loadedCollections: [SnippetCollection] = collectionsFile.load()
        self.snippetsFile = snippetsFile
        self.collectionsFile = collectionsFile
        snippets = loadedSnippets
        collections = loadedCollections
        // 읽은 내용을 다시 쓰지 않는다 (처음 대입이 저장을 예약했어도 버린다)
        saveTask?.cancel()
        saveTask = nil
        snippetsChanged = false
        collectionsChanged = false
        lastError = Self.combinedNotice(snippetsFile.notice, collectionsFile.notice)
    }

    // MARK: - 스니펫

    /// 새 스니펫을 끝에 붙이고 돌려준다
    @discardableResult
    func add(keyword: String = "", name: String = "새 스니펫", text: String = "", collectionID: String? = nil) -> Snippet {
        let snippet = Snippet(keyword: keyword, name: name, text: text, collectionID: collectionID)
        snippets.append(snippet)
        return snippet
    }

    func remove(ids: Set<String>) {
        snippets.removeAll { ids.contains($0.id) }
    }

    func snippet(id: String) -> Snippet? {
        snippets.first { $0.id == id }
    }

    /// 스니펫 하나를 고친다 (설정 창 편집기). 바뀐 것이 없으면 저장하지 않는다.
    func update(id: String, _ change: (inout Snippet) -> Void) {
        guard let index = snippets.firstIndex(where: { $0.id == id }) else { return }
        var copy = snippets[index]
        change(&copy)
        guard copy != snippets[index] else { return }
        snippets[index] = copy
    }

    /// 키워드(앞뒤 공백 제거, 대소문자 무시)가 같은 첫 스니펫 (`{snippet:키워드}` 자리 표시자)
    func snippet(keyword: String) -> Snippet? {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return snippets.first { $0.normalizedKeyword == key }
    }

    /// 여러 스니펫의 자동 확장 허용을 한꺼번에 켜거나 끈다 (목록 우클릭)
    func setAutoExpand(_ enabled: Bool, ids: Set<String>) {
        snippets = snippets.map { snippet in
            guard ids.contains(snippet.id), snippet.autoExpand != enabled else { return snippet }
            var copy = snippet
            copy.autoExpand = enabled
            return copy
        }
    }

    /// 여러 스니펫을 모음으로 옮긴다 (nil = 모음 없음). 없는 모음 ID 면 아무것도 하지 않는다.
    func move(ids: Set<String>, toCollection collectionID: String?) {
        if let collectionID, collection(id: collectionID) == nil { return }
        snippets = snippets.map { snippet in
            guard ids.contains(snippet.id), snippet.collectionID != collectionID else { return snippet }
            var copy = snippet
            copy.collectionID = collectionID
            return copy
        }
    }

    // MARK: - 모음

    func collection(id: String) -> SnippetCollection? {
        collections.first { $0.id == id }
    }

    /// 스니펫이 든 모음 (모음 없음이거나 없는 모음을 가리키면 nil)
    func collection(for snippet: Snippet) -> SnippetCollection? {
        snippet.collectionID.flatMap(collection(id:))
    }

    /// 모음 하나를 고친다 (이름·아이콘·affix). 바뀐 것이 없으면 저장하지 않는다. ID 는 바꾸지 않는다.
    func updateCollection(id: String, _ change: (inout SnippetCollection) -> Void) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        var copy = collections[index]
        change(&copy)
        copy.id = id
        guard copy != collections[index] else { return }
        collections[index] = copy
    }

    /// 새 모음을 끝에 붙이고 돌려준다
    @discardableResult
    func addCollection(name: String = "새 모음", icon: String = "", prefix: String = "", suffix: String = "") -> SnippetCollection {
        let collection = SnippetCollection(name: name, icon: icon, prefix: prefix, suffix: suffix)
        collections.append(collection)
        return collection
    }

    /// 모음을 지운다. 그 안 스니펫은 지우지 않고 모음 없음으로 옮긴다.
    func removeCollection(id: String) {
        guard collection(id: id) != nil else { return }
        collections.removeAll { $0.id == id }
        if snippets.contains(where: { $0.collectionID == id }) {
            snippets = snippets.map { snippet in
                guard snippet.collectionID == id else { return snippet }
                var copy = snippet
                copy.collectionID = nil
                return copy
            }
        }
    }

    /// 내보낼 모음 파일 내용 (모음과 그 안 스니펫, 목록 순서). 없는 모음이면 nil.
    func archive(collectionID: String) -> SnippetCollectionArchive? {
        guard let collection = collection(id: collectionID) else { return nil }
        return SnippetCollectionArchive(collection: collection, snippets: snippets.filter { $0.collectionID == collectionID })
    }

    /// 가져온 모음 파일을 새 모음으로 더한다 (ID 가 겹치면 새로 만든다). 더한 모음을 돌려준다.
    /// 가져온 스니펫은 파일 값과 관계없이 자동 확장 허용을 끈 채로 들어온다: 남이 만든 모음의 키워드·affix 가
    /// 확인 없이 모든 앱에서 입력을 바꾸지 않게, 사용자가 스니펫별로 켠다. 저장 가능 여부(`canSave`)는 부르는 쪽이 본다.
    @discardableResult
    func importArchive(_ archive: SnippetCollectionArchive, makeID: () -> String = { UUID().uuidString }) -> SnippetCollection {
        let imported = archive.imported(
            existingCollectionIDs: Set(collections.map(\.id)),
            existingSnippetIDs: Set(snippets.map(\.id)),
            makeID: makeID
        )
        let disabled = imported.snippets.map { snippet in
            var copy = snippet
            copy.autoExpand = false
            return copy
        }
        collections.append(imported.collection)
        snippets.append(contentsOf: disabled)
        return imported.collection
    }

    // MARK: - 저장

    /// 기다리는 저장을 바로 쓴다 (앱 종료, 테스트)
    func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        write()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.saveTask = nil
            self.write()
        }
    }

    /// 바뀐 파일만 쓴다 (바꾸지 않은 모음 파일은 만들지 않는다)
    private func write() {
        if snippetsChanged {
            snippetsChanged = false
            snippetsFile.write(snippets)
        }
        if collectionsChanged {
            collectionsChanged = false
            collectionsFile.write(collections)
        }
        // 같은 값이면 다시 넣지 않는다 (설정 창이 저장마다 다시 그려지지 않게)
        let notice = Self.combinedNotice(snippetsFile.notice, collectionsFile.notice)
        if notice != lastError { lastError = notice }
    }

    private static func combinedNotice(_ notices: String?...) -> String? {
        let present = notices.compactMap { $0 }
        return present.isEmpty ? nil : present.joined(separator: "\n")
    }
}

/// JSON 파일 하나의 원본 보존 읽기·쓰기 (SnippetStore 의 두 파일이 같이 쓴다). 내용은 로그에 쓰지 않는다.
private struct GuardedJSONFile {
    let url: URL
    /// 안내 문구의 파일 이름 ("스니펫", "스니펫 모음")
    let label: String
    /// 읽지 못한 파일을 덮어쓰지 않도록 저장을 막는다
    private(set) var isWriteBlocked = false
    /// 손상된 파일을 백업으로 옮겼다는 안내. 저장에 성공해도 지우지 않는다 (사용자가 백업 위치를 알아야 한다).
    private var recoveryNotice: String?
    /// 지금 보일 안내 (마지막 실패 또는 백업 안내)
    private(set) var notice: String?

    init(url: URL, label: String) {
        self.url = url
        self.label = label
    }

    /// 없으면 빈 배열. 해석 실패면 백업으로 옮기고 빈 배열, 읽기 실패면 저장을 막고 빈 배열.
    mutating func load<Element: Decodable>() -> [Element] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            // 권한 등으로 읽지 못했다. 내용을 모르므로 옮기지도 덮어쓰지도 않는다.
            isWriteBlocked = true
            notice = "\(label) 파일을 읽지 못해 저장을 멈췄습니다: \(error.localizedDescription)"
            DebugLog.log("\(url.lastPathComponent) read failed, writes blocked: \(error)")
            return []
        }
        do {
            return try JSONDecoder().decode([Element].self, from: data)
        } catch {
            DebugLog.log("\(url.lastPathComponent) decode failed: \(error)")
            do {
                let backup = try moveCorruptFileAside()
                recoveryNotice = "\(label) 파일을 해석하지 못해 \(backup.path(percentEncoded: false)) 로 옮기고 빈 목록으로 시작했습니다."
                notice = recoveryNotice
                DebugLog.log("\(url.lastPathComponent) backed up to \(backup.path(percentEncoded: false))")
            } catch {
                isWriteBlocked = true
                notice = "\(label) 파일을 해석하지 못했고 백업도 실패해 저장을 멈췄습니다: \(error.localizedDescription)"
                DebugLog.log("\(url.lastPathComponent) backup failed, writes blocked: \(error)")
            }
            return []
        }
    }

    mutating func write<Element: Encodable>(_ elements: [Element]) {
        guard !isWriteBlocked else {
            DebugLog.log("\(url.lastPathComponent) save skipped: unreadable file is protected")
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(elements).write(to: url, options: .atomic)
            notice = recoveryNotice
        } catch {
            notice = "\(label) 파일을 저장하지 못했습니다: \(error.localizedDescription)"
            DebugLog.log("\(url.lastPathComponent) save failed: \(error)")
        }
    }

    /// 손상된 파일을 `<이름>.bak` 으로, 이미 있으면 `<이름>.<yyyyMMdd-HHmmss>.bak` 으로 옮긴다. 기존 백업은 지우지 않는다.
    private func moveCorruptFileAside() throws -> URL {
        let fileManager = FileManager.default
        let folder = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        var candidates = ["\(name).bak"]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        candidates.append("\(name).\(stamp).bak")
        // 같은 초에 여러 번 손상되는 경우 (테스트, 빠른 재시작)
        candidates += (2...99).map { "\(name).\(stamp)-\($0).bak" }
        for candidate in candidates {
            let backup = folder.appending(path: candidate, directoryHint: .notDirectory)
            guard !fileManager.fileExists(atPath: backup.path(percentEncoded: false)) else { continue }
            try fileManager.moveItem(at: url, to: backup)
            return backup
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
