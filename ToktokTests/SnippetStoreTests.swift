import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 스니펫 저장소의 원본 보존 규칙. 임시 폴더의 snippets.json 만 쓴다.
@Suite("SnippetStore")
@MainActor
struct SnippetStoreTests {
    let directory: URL
    let fileURL: URL
    let backupURL: URL

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        fileURL = directory.appending(path: "snippets.json", directoryHint: .notDirectory)
        backupURL = directory.appending(path: "snippets.json.bak", directoryHint: .notDirectory)
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    private func fileNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)))
    }

    /// 해석할 수 없는 파일: 필수 키(name) 누락, 잘린 JSON
    @Test(arguments: [#"[{"id":"a","keyword":"k","text":"t"}]"#, "[{"])
    func undecodableFileIsBackedUpBeforeNextSave(contents: String) throws {
        let original = Data(contents.utf8)
        try original.write(to: fileURL)

        let store = SnippetStore(fileURL: fileURL)
        #expect(store.snippets.isEmpty)
        #expect(!store.isWriteBlocked)
        let error = try #require(store.lastError)
        #expect(error.contains(backupURL.path(percentEncoded: false)))
        #expect(!exists(fileURL))
        #expect(try Data(contentsOf: backupURL) == original)

        // 다음 저장은 새 파일에 쓰고 백업은 건드리지 않는다
        let added = store.add(keyword: "addr", name: "집 주소", text: "서울시")
        store.flush()
        let saved = try JSONDecoder().decode([Snippet].self, from: Data(contentsOf: fileURL))
        #expect(saved == [added])
        #expect(try Data(contentsOf: backupURL) == original)
        #expect(store.lastError == error, "백업 안내는 저장에 성공해도 남긴다")
        #expect(SnippetStore(fileURL: fileURL).snippets == [added])
    }

    @Test func existingBackupIsKeptAndTimestampedOneIsUsed() throws {
        let olderBackup = Data("older backup".utf8)
        try olderBackup.write(to: backupURL)
        let original = Data("[{".utf8)
        try original.write(to: fileURL)

        let store = SnippetStore(fileURL: fileURL)
        #expect(try Data(contentsOf: backupURL) == olderBackup)
        let stamped = try fileNames().subtracting(["snippets.json.bak"])
        #expect(stamped.count == 1)
        let name = try #require(stamped.first)
        // snippets.json.<yyyyMMdd-HHmmss>.bak
        #expect(name.hasPrefix("snippets.json.") && name.hasSuffix(".bak"))
        let stamp = Array(name.dropFirst("snippets.json.".count).dropLast(".bak".count))
        #expect(stamp.count == 15)
        #expect(stamp.enumerated().allSatisfy { index, character in index == 8 ? character == "-" : character.isASCII && character.isNumber })
        #expect(try Data(contentsOf: directory.appending(path: name)) == original)
        #expect(store.lastError?.contains(name) == true)

        // 같은 초에 또 손상돼도 기존 백업들을 덮어쓰지 않는다
        try original.write(to: fileURL)
        _ = SnippetStore(fileURL: fileURL)
        #expect(try fileNames().count == 3)
        #expect(try Data(contentsOf: backupURL) == olderBackup)
    }

    @Test func validFileMakesNoBackup() throws {
        let snippet = Snippet(id: "a", keyword: "k", name: "이름", text: "t")
        try JSONEncoder().encode([snippet]).write(to: fileURL)

        let store = SnippetStore(fileURL: fileURL)
        #expect(store.snippets == [snippet])
        #expect(store.lastError == nil)
        #expect(try fileNames() == ["snippets.json"])

        store.add(keyword: "b")
        store.flush()
        #expect(try fileNames() == ["snippets.json"])
        #expect(store.lastError == nil)
    }

    @Test func missingFileStartsEmptyWithoutError() throws {
        let store = SnippetStore(fileURL: fileURL)
        #expect(store.snippets.isEmpty)
        #expect(store.lastError == nil)
        #expect(!store.isWriteBlocked)
        #expect(try fileNames().isEmpty)
    }

    /// 읽기 자체가 실패하면(권한) 옮기지도 덮어쓰지도 않는다
    @Test func unreadableFileIsNeitherMovedNorOverwritten() throws {
        let original = Data(#"[{"id":"a","keyword":"k","name":"n","text":"t"}]"#.utf8)
        try original.write(to: fileURL)
        let path = fileURL.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }

        let store = SnippetStore(fileURL: fileURL)
        #expect(store.isWriteBlocked)
        #expect(store.lastError != nil)
        #expect(store.snippets.isEmpty)

        store.add(keyword: "x", name: "덮어쓰면 안 됨", text: "x")
        store.flush()
        #expect(try fileNames() == ["snippets.json"])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try Data(contentsOf: fileURL) == original)
    }
}
