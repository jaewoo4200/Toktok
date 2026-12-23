import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 클립보드 뷰어 줄의 아이콘 힌트 (`ClipboardProvider.icon`) 가운데 파일 클립.
/// 계약(리뷰 D 23): 뷰어가 보관 개수만큼 줄을 만들므로 파일이 있는지 줄마다 확인하지 않고 첫 파일의 경로를 그대로 넘긴다.
/// 없는 경로는 그릴 때 `IconProvider` 가 일반 아이콘으로 만든다. 파일은 테스트 임시 폴더에만 만든다.
@Suite("클립보드 파일 클립 아이콘")
@MainActor
struct ClipboardProviderIconTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func fileClip(_ paths: [String]) -> ClipboardEntry {
        ClipboardEntry(id: "f", kind: .files, copiedAt: t0, fingerprint: "f", filePaths: paths)
    }

    @Test func existingFileClipUsesItsPath() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "보고서.txt")
        try Data("x".utf8).write(to: file)

        #expect(ClipboardProvider.icon(for: fileClip([file.path])) == .fileAtPath(file.path))
        // 뷰어 줄도 같은 아이콘
        let row = ClipboardProvider.item(for: fileClip([file.path]), now: t0, homeDirectory: nil)
        #expect(row.icon == .fileAtPath(file.path))
    }

    @Test func missingFileClipKeepsThePathAndStillDraws() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appending(path: "지운 파일.txt").path
        #expect(!FileManager.default.fileExists(atPath: missing))

        let hint = ClipboardProvider.icon(for: fileClip([missing]))
        #expect(hint == .fileAtPath(missing), "줄마다 파일 존재를 확인하지 않는다")
        // 그릴 때: 없는 경로도 요청한 크기의 아이콘이 나온다 (빈 그림이나 크래시가 아니다)
        let image = IconProvider().icon(for: SearchItem(id: "clip:f", title: "지운 파일.txt", kind: .clipboard, icon: hint), size: 32)
        #expect(image.size == NSSize(width: 32, height: 32))
        #expect(image.isValid)
    }

    @Test func firstPathDecidesTheIcon() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appending(path: "없음.txt").path
        let existing = directory.appending(path: "있음.txt")
        try Data("x".utf8).write(to: existing)

        // 첫 경로 그대로 (뒤의 파일이 있어도 찾아 바꾸지 않는다)
        #expect(ClipboardProvider.icon(for: fileClip([missing, existing.path])) == .fileAtPath(missing))
        #expect(ClipboardProvider.icon(for: fileClip([existing.path, missing])) == .fileAtPath(existing.path))
    }

    @Test func fileClipWithoutPathsUsesASymbol() {
        #expect(ClipboardProvider.icon(for: fileClip([])) == .systemSymbol("doc.on.doc"))
    }

    @Test func textClipUsesSourceAppOnlyWhenItExists() {
        var text = ClipboardEntry(id: "t", kind: .text, copiedAt: t0, fingerprint: "t", sourcePath: "/Applications/Example.app")
        #expect(ClipboardProvider.icon(for: text, appExists: { _ in true }) == .fileAtPath("/Applications/Example.app"))
        #expect(ClipboardProvider.icon(for: text, appExists: { _ in false }) == .systemSymbol("text.alignleft"))
        text.sourcePath = nil
        #expect(ClipboardProvider.icon(for: text, appExists: { _ in true }) == .systemSymbol("text.alignleft"))
    }
}
