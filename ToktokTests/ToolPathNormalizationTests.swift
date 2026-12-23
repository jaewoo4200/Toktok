import Foundation
import Testing
@testable import Toktok

/// 변환 도구 '찾아보기…' 로 고른 경로 정리 (SETTINGS-6): Homebrew Cellar 의 버전 경로 대신 `<prefix>/bin` 링크 경로를 저장한다.
/// 실제 /opt/homebrew 대신 임시 폴더에 가짜 prefix 를 만든다.
@Suite("ToolPathNormalization")
@MainActor
struct ToolPathNormalizationTests {
    /// 임시 prefix 에 `Cellar/<formula>/<version>/<sub>/<name>` 실행 파일을 만들고 경로를 돌려준다
    private func makeTool(in prefix: URL, formula: String, version: String, sub: String = "bin", name: String) throws -> URL {
        let directory = prefix.appending(path: "Cellar/\(formula)/\(version)/\(sub)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: name, directoryHint: .notDirectory)
        #expect(FileManager.default.createFile(atPath: file.path, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]))
        return file
    }

    /// `<prefix>/bin/<name>` → 상대 경로 링크 (brew link 와 같은 모양)
    private func link(_ name: String, in prefix: URL, to relative: String) throws {
        let bin = prefix.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: bin.appending(path: name).path, withDestinationPath: relative)
    }

    @Test func cellarPathBecomesTheBinLinkThatPointsAtIt() throws {
        let prefix = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: prefix) }
        let tool = try makeTool(in: prefix, formula: "ffmpeg", version: "9.0.2", name: "ffmpeg")
        try link("ffmpeg", in: prefix, to: "../Cellar/ffmpeg/9.0.2/bin/ffmpeg")
        #expect(ConverterToolsSection.preferredToolPath(tool.path) == prefix.appending(path: "bin/ffmpeg").path)
    }

    @Test func libexecToolsAreLinkedToo() throws {
        let prefix = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: prefix) }
        let tool = try makeTool(in: prefix, formula: "pandoc", version: "3.8", sub: "libexec/bin", name: "pandoc")
        try link("pandoc", in: prefix, to: "../Cellar/pandoc/3.8/libexec/bin/pandoc")
        #expect(ConverterToolsSection.preferredToolPath(tool.path) == prefix.appending(path: "bin/pandoc").path)
    }

    @Test func linkToAnotherVersionKeepsThePickedFile() throws {
        // 링크가 다른 버전을 가리키면 고른 파일을 다른 실행 파일로 바꿔치지 않는다
        let prefix = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: prefix) }
        let old = try makeTool(in: prefix, formula: "ffmpeg", version: "9.0.2", name: "ffmpeg")
        _ = try makeTool(in: prefix, formula: "ffmpeg", version: "9.0.3", name: "ffmpeg")
        try link("ffmpeg", in: prefix, to: "../Cellar/ffmpeg/9.0.3/bin/ffmpeg")
        #expect(ConverterToolsSection.preferredToolPath(old.path) == old.path)
    }

    @Test func cellarPathWithoutBinLinkIsKept() throws {
        let prefix = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: prefix) }
        let tool = try makeTool(in: prefix, formula: "unar", version: "1.10.8", name: "unar")
        #expect(ConverterToolsSection.preferredToolPath(tool.path) == tool.path)
    }

    @Test(arguments: [
        "/usr/bin/tar",
        "~/bin/x",
        "/Applications/LibreOffice.app",
        "/opt/homebrew/bin/ffmpeg",
        "/nonexistent/Cellar/x",
        "",
    ])
    func pathsOutsideACellarAreUnchanged(path: String) {
        #expect(ConverterToolsSection.preferredToolPath(path) == path)
    }
}
