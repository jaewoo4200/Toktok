import Foundation
import Testing
@testable import Toktok

/// 테스트 전용 UserDefaults 가 ~/Library/Preferences 에 파일을 남기지 않고, 설정 클래스가 그 위에서 쓰고 읽는지
@Suite("TestDefaults")
struct TestDefaultsTests {
    @MainActor
    @Test func inMemoryDefaultsNeverWriteAPreferencesFile() async throws {
        let suite = TestSupport.makeDefaults("hygiene")
        suite.defaults.set("x", forKey: "k")
        suite.defaults.set(true, forKey: "b")
        suite.defaults.set(3, forKey: "i")
        _ = suite.defaults.synchronize()
        #expect(suite.defaults.string(forKey: "k") == "x")
        #expect(suite.defaults.bool(forKey: "b"))
        #expect(suite.defaults.integer(forKey: "i") == 3)
        #expect(suite.defaults.persistentDomain(forName: suite.suiteName)?.count == 3)
        // cfprefsd 가 파일을 쓸 기회를 준 뒤에도 없어야 한다 (실제 도메인이면 수 초 뒤 빈 plist 가 생겼다)
        try await Task.sleep(for: .milliseconds(400))
        let file = TestSupport.preferencesDirectory.appending(path: suite.suiteName + ".plist", directoryHint: .notDirectory)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        suite.cleanup()
        #expect(suite.defaults.object(forKey: "k") == nil)
        #expect(suite.defaults.persistentDomain(forName: suite.suiteName) == nil)
    }

    /// 설정 클래스가 메모리 도메인 위에서 저장·재읽기까지 동작한다 (같은 defaults 인스턴스를 두 번 감쌀 때)
    @MainActor
    @Test func settingsClassesRoundTripThroughInMemoryDefaults() {
        let suite = TestSupport.makeDefaults("roundtrip")
        let first = DragWheelSettings(defaults: suite.defaults)
        first.jpegQuality = 0.5
        first.setToolPath("/opt/x/pandoc", for: .pandoc)
        let second = DragWheelSettings(defaults: suite.defaults)
        #expect(second.jpegQuality == 0.5)
        #expect(second.toolPath(for: .pandoc) == "/opt/x/pandoc")
        suite.cleanup()
    }
}
