import Foundation
import Testing
@testable import ToktokCore

@Suite("WorkflowFolderName")
struct WorkflowFolderNameTests {
    @Test(arguments: [
        ("com.example.x", "com.example.x"),
        ("", nil),
        (".", nil),
        ("..", nil),
        (".hidden", nil),
        ("a/b", "a_b"),
        ("a:b", "a_b"),
        (" x ", "x"),
        ("한글 이름", "한글 이름"),
        ("a\nb", "ab"),
    ] as [(String, String?)])
    func sanitize(raw: String, expected: String?) {
        #expect(WorkflowFolderName.sanitize(raw) == expected)
    }

    @Test func sanitizeRejectsTraversalAfterCleanup() {
        // 공백·제어 문자를 걷어 낸 뒤에 "." 으로 시작하게 되는 경우도 막는다
        #expect(WorkflowFolderName.sanitize("  ..  ") == nil)
        #expect(WorkflowFolderName.sanitize("\t.\n") == nil)
        #expect(WorkflowFolderName.sanitize("\u{0}..") == nil)
        #expect(WorkflowFolderName.sanitize("   ") == nil)
        #expect(WorkflowFolderName.sanitize("\n") == nil)
        // 구분자가 "_" 로 바뀌므로 상위 폴더를 가리키는 조각이 남지 않는다
        #expect(WorkflowFolderName.sanitize("../x") == nil)
        #expect(WorkflowFolderName.sanitize("x/../..") == "x_.._..")
        #expect(WorkflowFolderName.sanitize("/") == "_")
    }

    @Test func sanitizeKeepsOrdinaryBundleIDs() {
        // 이미 있는 데이터 폴더 이름과 맞아야 하므로 보통의 번들 ID 는 한 글자도 바꾸지 않는다
        for id in ["com.alfredapp.vero.github", "user.workflow.1A2B3C4D-5E6F", "net.deanishe.alfred-searchio", "my workflow (beta)", "a.b-c_d+e", "이름.워크플로"] {
            #expect(WorkflowFolderName.sanitize(id) == id)
        }
        // 가운데의 점은 괜찮다
        #expect(WorkflowFolderName.sanitize("a..b") == "a..b")
        #expect(WorkflowFolderName.sanitize("x.") == "x.")
    }

    @Test func isDirectChildChecksPathTextOnly() {
        let parent = URL(fileURLWithPath: "/private/var/folders/zz/T/Toktok Workflows", isDirectory: true)
        #expect(WorkflowFolderName.isDirectChild(parent.appendingPathComponent("com.example.x", isDirectory: true), of: parent))
        #expect(WorkflowFolderName.isDirectChild(parent.appendingPathComponent("한글 이름", isDirectory: true), of: parent))
        // 끝의 "/" 유무는 상관없다
        #expect(WorkflowFolderName.isDirectChild(URL(fileURLWithPath: "/private/var/folders/zz/T/Toktok Workflows/x"), of: URL(fileURLWithPath: "/private/var/folders/zz/T/Toktok Workflows")))

        #expect(!WorkflowFolderName.isDirectChild(parent.appendingPathComponent("..", isDirectory: true), of: parent))
        #expect(!WorkflowFolderName.isDirectChild(parent.appendingPathComponent(".", isDirectory: true), of: parent))
        #expect(!WorkflowFolderName.isDirectChild(parent.appendingPathComponent("x/../..", isDirectory: true), of: parent))
        #expect(!WorkflowFolderName.isDirectChild(parent.appendingPathComponent("a/b", isDirectory: true), of: parent))
        #expect(!WorkflowFolderName.isDirectChild(parent, of: parent))
        #expect(!WorkflowFolderName.isDirectChild(URL(fileURLWithPath: "/private/var/folders/zz/T/Other/x"), of: parent))
    }
}
