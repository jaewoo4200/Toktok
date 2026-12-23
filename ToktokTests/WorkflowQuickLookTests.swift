import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 워크플로 결과의 Quick Look 대상 (workflows-2, workflows-7): quicklookurl 이 웹 주소면 웹 미리보기, 파일이면 Quick Look,
/// quicklookurl 이 없는 파일 항목(type:file)은 경로.
@Suite("Workflow Quick Look target")
@MainActor
struct WorkflowQuickLookTests {
    private func item(quickLook: String? = nil, path: String? = nil) -> SearchItem {
        var payload = [WorkflowPayload.workflowID: "alfred:x", WorkflowPayload.objectUID: "o"]
        if let quickLook { payload[WorkflowPayload.quickLookURL] = quickLook }
        return SearchItem(id: "wf:alfred:x:o:1", title: "t", kind: .other, path: path, payload: payload)
    }

    @Test func webQuickLookURLOpensWebPreview() {
        let target = QuickLookController.previewTarget(for: item(quickLook: "https://dict.example.com/word?q=사과"), clipboardFiles: .shared)
        guard case .web(let url) = target else {
            Issue.record("웹 미리보기가 아니다: \(String(describing: target))")
            return
        }
        #expect(url.host() == "dict.example.com")
    }

    @Test func fileQuickLookURLAndFilePathOpenQuickLook() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "note.txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)

        #expect(QuickLookController.previewTarget(for: item(quickLook: file.path), clipboardFiles: .shared) == .file(file))
        // quicklookurl 이 없는 파일 항목은 경로로
        #expect(QuickLookController.previewTarget(for: item(path: file.path), clipboardFiles: .shared) == .file(file))
        // 웹 주소가 경로보다 먼저
        guard case .web = QuickLookController.previewTarget(for: item(quickLook: "http://example.com", path: file.path), clipboardFiles: .shared) else {
            Issue.record("quicklookurl 웹 주소가 먼저여야 한다")
            return
        }
    }

    @Test func nothingToPreview() {
        #expect(QuickLookController.previewTarget(for: item(), clipboardFiles: .shared) == nil)
        #expect(QuickLookController.previewTarget(for: item(quickLook: "ftp://example.com/a"), clipboardFiles: .shared) == nil)
        #expect(QuickLookController.previewTarget(for: item(quickLook: "/없는/파일.txt"), clipboardFiles: .shared) == nil)
    }

    @Test(arguments: [
        ("https://example.com/a", true),
        ("HTTP://example.com", true),
        ("  https://example.com/b  ", true),
        ("https://", false),
        ("mailto:a@example.com", false),
        ("file:///tmp/a", false),
        ("", false),
    ])
    func webURLRecognition(raw: String, isWeb: Bool) {
        #expect((QuickLookController.quickLookWebURL(from: raw) != nil) == isWeb)
    }
}
