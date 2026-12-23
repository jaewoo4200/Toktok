import Testing
@testable import ToktokCore

@Suite("Smoke")
struct SmokeTests {
    @Test func searchItemDefaultsMatchKeysToTitle() {
        let item = SearchItem(id: "x", title: "Safari", kind: .application)
        #expect(item.matchKeys == ["Safari"])
    }
}
