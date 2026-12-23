import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 스크립트 필터의 argv (workflows-23): "빈 인자를 nil 로"(argumenttreatemptyqueryasnil)면 빈 인자일 때 argv 를 넘기지 않는다.
/// 실제 bash 를 띄워 `$#` 를 본다.
@Suite("WorkflowScriptFilter argv")
@MainActor
final class WorkflowScriptFilterArgvTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let provider: WorkflowProvider

    /// argc 와 첫 인자를 제목으로 내는 스크립트 필터 (bash argv, 인자 선택)
    private static func filter(_ uid: String, keyword: String, treatsEmptyAsNil: Bool) -> [String: Any] {
        WorkflowPlist.object(uid, "alfred.workflow.input.scriptfilter", [
            "keyword": keyword,
            "withspace": true,
            "argumenttype": 1,
            "script": #"printf '{"items":[{"title":"argc=%s first=%s"}]}' "$#" "${1-unset}""#,
            "scriptargtype": 1,
            "scriptfile": "",
            "type": 0,
            "escaping": 102,
            "queuemode": 1,
            "queuedelaymode": 0,
            "argumenttreatemptyqueryasnil": treatsEmptyAsNil,
        ])
    }

    init() throws {
        let env = try WorkflowTestEnvironment()
        let info = WorkflowPlist.workflow(
            bundleID: env.bundleID("argv"),
            name: "Argv Test",
            objects: [
                Self.filter("nil", keyword: "argnil", treatsEmptyAsNil: true),
                Self.filter("keep", keyword: "argkeep", treatsEmptyAsNil: false),
            ]
        )
        try env.write(WorkflowFixture(dirName: "user.workflow.ARGV", info: info))
        let store = env.makeStore()
        let workflow = try #require(store.workflow(id: "alfred:user.workflow.ARGV"))
        store.setEnabled(true, for: workflow)
        self.env = env
        self.store = store
        provider = WorkflowProvider(store: store, usageCount: { _ in 0 }, dependencies: .live(bridge: WorkflowLauncherBridge()))
    }

    deinit {
        env.cleanup()
    }

    private func titles(_ raw: String, keyword: String, text: String) async -> [String] {
        await provider.search(ParsedQuery(raw: raw, mode: .keyword(keyword), text: text), limit: 10).map(\.title)
    }

    @Test func emptyArgumentIsDroppedWhenTreatedAsNil() async {
        #expect(await titles("argnil", keyword: "argnil", text: "") == ["argc=0 first=unset"])
        #expect(await titles("argnil hi", keyword: "argnil", text: "hi") == ["argc=1 first=hi"])
    }

    @Test func emptyArgumentIsPassedAsEmptyStringByDefault() async {
        #expect(await titles("argkeep", keyword: "argkeep", text: "") == ["argc=1 first="])
        #expect(await titles("argkeep a b", keyword: "argkeep", text: "a b") == ["argc=1 first=a b"])
    }
}
