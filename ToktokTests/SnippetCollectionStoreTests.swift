import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// SnippetStore 의 모음 파일(snippet-collections.json): 읽기·쓰기, 손상 백업, 예전 snippets.json 호환, 모음 지우기·옮기기·가져오기.
/// 임시 폴더만 쓴다.
@Suite("SnippetCollectionStore")
@MainActor
struct SnippetCollectionStoreTests {
    let directory: URL
    let snippetsURL: URL
    let collectionsURL: URL

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        snippetsURL = directory.appending(path: "snippets.json", directoryHint: .notDirectory)
        collectionsURL = directory.appending(path: SnippetStore.collectionsFileName, directoryHint: .notDirectory)
    }

    private func makeStore() -> SnippetStore {
        SnippetStore(fileURL: snippetsURL)
    }

    private func fileNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
    }

    @Test func collectionsAreSavedInTheirOwnFileNextToSnippets() throws {
        let store = makeStore()
        #expect(store.canSave)
        let work = store.addCollection(name: "업무", icon: "briefcase", prefix: "!", suffix: "")
        let snippet = store.add(keyword: "owl", name: "부엉이", text: "🦉", collectionID: work.id)
        store.flush()

        #expect(try fileNames() == ["snippets.json", SnippetStore.collectionsFileName])
        let savedCollections = try JSONDecoder().decode([SnippetCollection].self, from: Data(contentsOf: collectionsURL))
        #expect(savedCollections == [work])
        // snippets.json 은 예전처럼 스니펫 JSON 배열 그대로다 (예전 Release 앱이 같은 파일을 읽는다)
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: snippetsURL))
        let array = try #require(raw as? [[String: Any]])
        #expect(array.count == 1)
        #expect(array.first?["keyword"] as? String == "owl")
        #expect(array.first?["collectionID"] as? String == work.id)

        let reloaded = makeStore()
        #expect(reloaded.collections == [work])
        #expect(reloaded.snippets == [snippet])
        #expect(reloaded.collection(for: snippet) == work)
    }

    @Test func legacySnippetsFileStillLoads() throws {
        let legacy = #"[{"id":"a","keyword":"addr","name":"주소","text":"서울시"}]"#
        try Data(legacy.utf8).write(to: snippetsURL)

        let store = makeStore()
        #expect(store.lastError == nil)
        #expect(store.collections.isEmpty)
        let snippet = try #require(store.snippets.first)
        #expect(snippet.autoExpand, "예전 파일에는 없던 값은 기본값 (자동 확장 허용)")
        #expect(snippet.collectionID == nil)
        #expect(snippet.richText == nil)
        #expect(try fileNames() == ["snippets.json"], "모음 파일이 없어도 만들지 않는다")
    }

    @Test func undecodableCollectionsFileIsBackedUpAndSnippetsStillLoad() throws {
        let snippet = Snippet(id: "a", keyword: "k", name: "n", text: "t")
        try JSONEncoder().encode([snippet]).write(to: snippetsURL)
        let broken = Data("[{\"id\":".utf8)
        try broken.write(to: collectionsURL)

        let store = makeStore()
        #expect(store.snippets == [snippet])
        #expect(store.collections.isEmpty)
        #expect(!store.isCollectionsWriteBlocked)
        let backup = directory.appending(path: "\(SnippetStore.collectionsFileName).bak", directoryHint: .notDirectory)
        #expect(try Data(contentsOf: backup) == broken)
        #expect(store.lastError?.contains(backup.path(percentEncoded: false)) == true)

        store.addCollection(name: "새 모음")
        store.flush()
        #expect(try JSONDecoder().decode([SnippetCollection].self, from: Data(contentsOf: collectionsURL)).map(\.name) == ["새 모음"])
        #expect(try Data(contentsOf: backup) == broken, "백업은 건드리지 않는다")
    }

    @Test func unreadableCollectionsFileBlocksOnlyCollectionWrites() throws {
        let original = Data(#"[{"id":"c","name":"원본"}]"#.utf8)
        try original.write(to: collectionsURL)
        let path = collectionsURL.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }

        let store = makeStore()
        #expect(store.isCollectionsWriteBlocked)
        #expect(!store.isWriteBlocked, "스니펫 파일 저장은 막지 않는다")
        #expect(!store.canSave, "두 파일 중 하나라도 막히면 바깥에서 더하는 경로(가져오기·⌘S)는 저장할 수 없다")
        #expect(store.lastError != nil)

        store.addCollection(name: "덮어쓰면 안 됨")
        store.add(keyword: "x")
        store.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try Data(contentsOf: collectionsURL) == original)
        #expect(try JSONDecoder().decode([Snippet].self, from: Data(contentsOf: snippetsURL)).count == 1)
    }

    @Test func removingACollectionMovesItsSnippetsToNoCollection() throws {
        let store = makeStore()
        let work = store.addCollection(name: "업무")
        let home = store.addCollection(name: "집")
        let a = store.add(keyword: "a", collectionID: work.id)
        let b = store.add(keyword: "b", collectionID: home.id)

        store.removeCollection(id: work.id)
        #expect(store.collections == [home])
        #expect(store.snippet(id: a.id)?.collectionID == nil, "스니펫은 지우지 않고 모음 없음으로")
        #expect(store.snippet(id: b.id)?.collectionID == home.id)
        store.flush()
        #expect(makeStore().snippet(id: a.id)?.collectionID == nil)
    }

    @Test func bulkAutoExpandAndMoveChangeOnlyTheGivenSnippets() {
        let store = makeStore()
        let work = store.addCollection(name: "업무")
        let a = store.add(keyword: "a")
        let b = store.add(keyword: "b")
        let c = store.add(keyword: "c")

        store.setAutoExpand(false, ids: [a.id, b.id])
        #expect(store.snippets.map(\.autoExpand) == [false, false, true])
        store.move(ids: [b.id, c.id], toCollection: work.id)
        #expect(store.snippets.map(\.collectionID) == [nil, work.id, work.id])
        store.move(ids: [a.id], toCollection: "없는 모음")
        #expect(store.snippet(id: a.id)?.collectionID == nil, "없는 모음으로는 옮기지 않는다")
        store.move(ids: [c.id], toCollection: nil)
        #expect(store.snippet(id: c.id)?.collectionID == nil)
    }

    @Test func snippetsPointingAtMissingCollectionsAreUnfiled() {
        let store = makeStore()
        let orphan = store.add(keyword: "o", collectionID: "gone")
        #expect(store.collection(for: orphan) == nil)
        #expect(SnippetListLogic.visible(store.snippets, filter: .unfiled, collectionIDs: []).map(\.id) == [orphan.id])
    }

    @Test func unchangedUpdateDoesNotSave() throws {
        let store = makeStore()
        store.flush()
        store.update(id: "없음") { $0.name = "x" }
        store.flush()
        #expect(try fileNames().isEmpty, "바뀐 것이 없으면 아무 파일도 쓰지 않는다")

        let snippet = store.add(keyword: "k", name: "이름")
        store.flush()
        store.update(id: snippet.id) { $0.name = "이름" }
        store.updateCollection(id: "없음") { $0.name = "x" }
        store.flush()
        #expect(try fileNames() == ["snippets.json"])
        store.update(id: snippet.id) { $0.name = "새 이름" }
        #expect(store.snippet(id: snippet.id)?.name == "새 이름")
    }

    @Test func snippetLookupByKeywordIgnoresCaseAndSpaces() {
        let store = makeStore()
        let sig = store.add(keyword: " Sig ", text: "-- 톡톡")
        #expect(store.snippet(keyword: "sig")?.id == sig.id)
        #expect(store.snippet(keyword: "SIG ")?.id == sig.id)
        #expect(store.snippet(keyword: "") == nil)
    }

    @Test func archiveExportAndImportKeepSnippetsAndAvoidIDClashes() throws {
        let store = makeStore()
        let work = store.addCollection(name: "업무", icon: "💼", prefix: "!")
        let a = store.add(keyword: "owl", name: "부엉이", text: "🦉", collectionID: work.id)
        store.add(keyword: "free", text: "모음 없음")
        let archive = try #require(store.archive(collectionID: work.id))
        #expect(archive.collection == work)
        #expect(archive.snippets == [a], "그 모음의 스니펫만")
        #expect(store.archive(collectionID: "없음") == nil)

        // 같은 파일을 다시 가져오면 ID 가 겹치므로 새 ID 로 더한다
        var counter = 0
        let decoded = try SnippetCollectionArchive.decode(archive.encoded())
        let imported = store.importArchive(decoded) {
            counter += 1
            return "new-\(counter)"
        }
        #expect(imported.id != work.id)
        #expect(imported.name == "업무")
        #expect(store.collections.count == 2)
        let copies = store.snippets.filter { $0.collectionID == imported.id }
        #expect(copies.count == 1)
        #expect(copies.first?.id != a.id)
        #expect(copies.first?.keyword == "owl")
        #expect(a.autoExpand)
        #expect(copies.first?.autoExpand == false, "가져온 스니펫은 자동 확장 허용을 끈 채로 들어온다")
        #expect(store.snippet(id: a.id)?.autoExpand == true, "원래 스니펫은 그대로")
    }
}
