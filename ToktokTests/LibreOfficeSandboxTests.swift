import Foundation
import Testing
@testable import Toktok

/// `soffice` 자리에 `/bin/cat` 을 띄워 무엇을 읽을 수 있는지 본다 (LibreOffice 가 없어도 돈다)
@Suite("LibreOffice 샌드박스 규칙")
struct LibreOfficeSandboxTests {
    private struct Files {
        let input: URL, work: URL, neighbor: URL
    }

    private func withFiles(_ body: (URL, Files) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = Files(input: directory.appending(path: "입력 = \"1\".rtf"), work: directory.appending(path: "work", directoryHint: .isDirectory), neighbor: directory.appending(path: "옆.txt"))
        try FileManager.default.createDirectory(at: files.work, withIntermediateDirectories: true)
        for url in [files.input, files.neighbor, files.work.appending(path: "tmp")] { try Data("글".utf8).write(to: url) }
        try await body(directory, files)
    }

    private func canRead(_ url: URL, running executable: URL = URL(fileURLWithPath: "/bin/cat"), _ files: Files) async throws -> Bool {
        let arguments = try LibreOfficeSandbox.arguments(running: executable, input: files.input, workDirectory: files.work)
        return try await Shell.run(LibreOfficeSandbox.launcher, arguments + [url.path]).status == 0
    }

    @Test func onlyTheInputAndTheWorkFolderAreReadable() async throws {
        try await withFiles { _, files in
            #expect(try await canRead(files.input, files))
            #expect(try await canRead(files.work.appending(path: "tmp"), files))
            let readsNeighbor = try await canRead(files.neighbor, files)
            #expect(!readsNeighbor)
        }
    }

    /// 설정에서 고른 실행 파일이 앱 묶음 밖에 있으면 그 파일만 더 읽는다 (홈 폴더에 둔 스크립트가 홈 전체를 열지 않게)
    @Test func aScriptDoesNotOpenItsFolder() async throws {
        try await withFiles { directory, files in
            let script = directory.appending(path: "soffice.sh")
            try Data("#!/bin/sh\nexec /bin/cat \"$1\"\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            #expect(try await canRead(files.input, running: script, files))
            let readsNeighbor = try await canRead(files.neighbor, running: script, files)
            #expect(!readsNeighbor)
        }
    }

    @Test func anApplicationReadsItsOwnBundle() async throws {
        try await withFiles { directory, files in
            let contents = directory.appending(path: "Libre Office.app/Contents", directoryHint: .isDirectory)
            let script = contents.appending(path: "MacOS/soffice"), resource = contents.appending(path: "Resources/자원.txt")
            for url in [script, resource] { try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true) }
            try Data("#!/bin/sh\nexec /bin/cat \"$1\"\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            try Data("글".utf8).write(to: resource)
            #expect(try await canRead(resource, running: script, files))
            let readsNeighbor = try await canRead(files.neighbor, running: script, files)
            #expect(!readsNeighbor)
        }
    }
}
