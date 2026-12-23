import Foundation
import Testing
@testable import Toktok

/// URL 스킴 (workflows-21): `toktok://runtrigger/…` 와 직접 넘어온 `alfred://runtrigger/…` 만 엔진에 넘긴다. Info.plist 에는 `toktok` 만 등록한다.
@Suite("WorkflowURLScheme")
@MainActor
struct WorkflowURLSchemeTests {
    @Test func acceptsRunTriggerOnBothSchemes() throws {
        #expect(WorkflowURLScheme.isRunTrigger(try #require(URL(string: "toktok://runtrigger/com.example.wf/go/?argument=hi"))))
        #expect(WorkflowURLScheme.isRunTrigger(try #require(URL(string: "alfred://runtrigger/com.example.wf/go/"))))
        #expect(WorkflowURLScheme.isRunTrigger(try #require(URL(string: "TOKTOK://RunTrigger/com.example.wf/go"))), "스킴·호스트는 대소문자를 가리지 않는다")
    }

    @Test func rejectsOtherSchemesAndHosts() throws {
        #expect(!WorkflowURLScheme.isRunTrigger(try #require(URL(string: "https://runtrigger/com.example.wf/go"))))
        #expect(!WorkflowURLScheme.isRunTrigger(try #require(URL(string: "toktok://search/abc"))))
        #expect(!WorkflowURLScheme.isRunTrigger(try #require(URL(string: "alfred://preferences"))))
        #expect(!WorkflowURLScheme.isRunTrigger(try #require(URL(string: "file:///tmp/runtrigger"))))
    }

    @Test func openRoutesOnlyRunTriggerURLsToHandler() throws {
        var received: [URL] = []
        let urls = [
            try #require(URL(string: "toktok://runtrigger/a/b")),
            try #require(URL(string: "toktok://other/a")),
            try #require(URL(string: "alfred://runtrigger/c/d/?argument=x")),
        ]
        let handled = WorkflowURLScheme.open(urls) { url in
            received.append(url)
            return url.scheme == "toktok"
        }
        #expect(received == [urls[0], urls[2]])
        #expect(handled == 1, "처리기가 true 를 돌려준 것만 센다")
    }

    /// 빌드한 앱(테스트 host)의 Info.plist: toktok 스킴은 있고 alfred 스킴은 없다 (Alfred 의 URL 을 가로채지 않게)
    @Test func infoPlistRegistersOnlyToktokScheme() {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        let schemes = types.flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }.map { $0.lowercased() }
        #expect(schemes.contains("toktok"))
        #expect(!schemes.contains("alfred"))
    }
}
