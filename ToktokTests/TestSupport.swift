import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 앱 계층 테스트의 공용 도우미. 실제 설정(UserDefaults.standard)과 사용 기록 파일은 건드리지 않는다.
@MainActor
enum TestSupport {
    /// 테스트 전용 UserDefaults 도메인 이름의 접두 (정리·청소는 이 접두의 plist 만 건드린다)
    nonisolated static let testDefaultsPrefix = "com.jaewoolee.toktok.tests."

    /// 테스트마다 새 UserDefaults 도메인. 디스크에 쓰지 않는 `InMemoryDefaults` 라 ~/Library/Preferences 에 파일이 생기지 않는다.
    /// (실제 도메인은 removePersistentDomain 과 plist 삭제를 해도 cfprefsd 가 2~12초 뒤 빈 plist 를 다시 써서 테스트마다 하나씩 영구히 쌓였다.)
    /// `cleanup()` 은 값을 비우고, 혹시 남은 파일이 있으면 지운다. 처음 만들 때 한 시간 넘게 남아 있던 옛 테스트 도메인 파일도 한 번 쓸어 낸다
    /// (동시에 도는 다른 테스트 프로세스의 도메인은 새것이라 건드리지 않는다).
    nonisolated struct TestDefaults {
        let suiteName: String
        let defaults: UserDefaults

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
            TestSupport.removePreferencesFile(forSuite: suiteName)
        }
    }

    nonisolated static func makeDefaults(_ label: String = "") -> TestDefaults {
        _ = sweptStaleTestDefaults
        let defaults = InMemoryDefaults(label: label)
        return TestDefaults(suiteName: defaults.suiteName, defaults: defaults)
    }

    /// 테스트마다 새 UserDefaults 도메인을 쓰는 설정. 값을 바꾸지 않으면 디스크에 아무것도 쓰지 않는다.
    static func makeSettings() -> SettingsStore {
        SettingsStore(defaults: makeDefaults().defaults)
    }

    nonisolated static var preferencesDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Preferences", directoryHint: .isDirectory)
    }

    /// ~/Library/Preferences/<suite>.plist 를 지운다 (우리 테스트 접두의 도메인만)
    nonisolated static func removePreferencesFile(forSuite suite: String) {
        guard suite.hasPrefix(testDefaultsPrefix) else { return }
        try? FileManager.default.removeItem(at: preferencesDirectory.appending(path: suite + ".plist", directoryHint: .notDirectory))
    }

    /// 한 시간 넘게 남아 있는 테스트 도메인 plist 를 지운다. 프로세스마다 한 번만 돈다.
    nonisolated private static let sweptStaleTestDefaults: Void = {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-3600)
        guard let names = try? fm.contentsOfDirectory(atPath: preferencesDirectory.path) else { return }
        for name in names where name.hasPrefix(testDefaultsPrefix) && name.hasSuffix(".plist") {
            let url = preferencesDirectory.appending(path: name, directoryHint: .notDirectory)
            guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  modified < cutoff else { continue }
            try? fm.removeItem(at: url)
        }
    }()

    /// 임시 폴더 안의 사용 기록 파일을 쓰는 UsageStore
    static func makeUsageStore(in directory: URL) -> UsageStore {
        UsageStore(fileURL: directory.appending(path: "usage.json", directoryHint: .notDirectory))
    }

    /// 경로 비교가 흔들리지 않도록 심볼릭 링크를 푼(/var → /private/var) 새 임시 폴더
    nonisolated static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ToktokTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard let resolved = realpath(url.path(percentEncoded: false), nil) else { return url }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    /// 경로가 있는 일반 파일 항목. 같은 길이의 제목끼리는 매칭 점수가 같으므로 순서는 kindPriority 로 정해진다.
    static func fileItem(_ title: String, priority: Int = 40, kind: ItemKind = .file) -> SearchItem {
        SearchItem(
            id: "file:/tmp/toktok-tests/\(title)",
            title: title,
            kind: kind,
            path: "/tmp/toktok-tests/\(title)",
            kindPriority: priority
        )
    }

    /// 조건이 참이 될 때까지 메인 액터를 양보하며 기다린다. 시간을 넘기면 테스트 실패로 기록한다.
    static func waitUntil(
        timeout: Duration = .seconds(3),
        _ description: String = "조건",
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline {
                Issue.record("\(description) 을(를) 기다리다 시간 초과", sourceLocation: sourceLocation)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// 결과 도착 시점을 테스트가 정하는 가짜 프로바이더.
/// `respond` 가 있으면 바로 돌려주고, 없으면 `release(_:)` 가 불릴 때까지 기다린다 (먼저 들어온 검색부터 풀린다).
@MainActor
class FakeProvider: SearchProvider {
    let id: String
    var minimumLength: Int
    var respond: ((ParsedQuery) -> [SearchItem])?
    /// 지금까지 받은 질의 (호출 순서대로)
    private(set) var received: [ParsedQuery] = []
    /// 지금까지 받은 limit (호출 순서대로)
    private(set) var receivedLimits: [Int] = []
    private var waiting: [CheckedContinuation<[SearchItem], Never>] = []

    init(id: String, minimumLength: Int = 1, respond: ((ParsedQuery) -> [SearchItem])? = nil) {
        self.id = id
        self.minimumLength = minimumLength
        self.respond = respond
    }

    var waitingCount: Int { waiting.count }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { minimumLength }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        received.append(query)
        receivedLimits.append(limit)
        if let respond { return respond(query) }
        return await withCheckedContinuation { continuation in
            waiting.append(continuation)
        }
    }

    /// 가장 오래 기다린 검색에 결과를 돌려준다
    func release(_ items: [SearchItem]) {
        guard !waiting.isEmpty else {
            Issue.record("\(id): 기다리는 검색이 없다")
            return
        }
        waiting.removeFirst().resume(returning: items)
    }
}

/// 파일 검색 표식이 붙은 가짜 프로바이더 (SearchPolicy 가 건너뛰는지 확인용)
@MainActor
final class FakeFileSearchProvider: FakeProvider, FileSearchProvider {}

/// 중간 결과를 테스트가 밀어 넣는 가짜 프로바이더 (Spotlight 의 점진 발행 흉내).
/// `emitPartial(_:)` 은 가장 최근 검색의 `partial` 로 전체 스냅샷을 넘긴다. 최종 결과는 `release(_:)`.
@MainActor
final class FakeStreamingProvider: FakeProvider, StreamingSearchProvider {
    private var partialHandlers: [@MainActor ([SearchItem]) -> Void] = []

    func search(_ query: ParsedQuery, limit: Int, partial: @escaping @MainActor ([SearchItem]) -> Void) async -> [SearchItem] {
        partialHandlers.append(partial)
        return await search(query, limit: limit)
    }

    /// 지금 진행 중인(가장 최근) 검색에 중간 결과를 넘긴다
    func emitPartial(_ items: [SearchItem]) {
        guard let handler = partialHandlers.last else {
            Issue.record("\(id): 진행 중인 스트리밍 검색이 없다")
            return
        }
        handler(items)
    }
}

extension LauncherEffect {
    /// `.perform` 이면 (액션 ID, 항목 ID)
    @MainActor
    var performed: (actionID: String, itemID: String)? {
        guard case .perform(let action, let item) = self else { return nil }
        return (action.id, item.id)
    }

    var isHandled: Bool {
        if case .handled = self { return true }
        return false
    }

    var isIgnored: Bool {
        if case .ignored = self { return true }
        return false
    }

    var isHide: Bool {
        if case .hide = self { return true }
        return false
    }
}

/// 도구 시트의 미리 넣은 답(ToolInputSheet.scriptedAnswers)을 테스트마다 따로 쓰게 하는 트레잇.
/// 스위트가 동시에 돌 때 한 테스트가 넣은 답을 다른 스위트의 도구가 가져가지 않는다. `@Suite(..., .isolatedToolSheets)`.
struct IsolatedToolSheets: SuiteTrait, TestTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        try await ToolInputSheet.$scriptBox.withValue(ScriptedSheetAnswers()) {
            try await function()
        }
    }
}

extension Trait where Self == IsolatedToolSheets {
    static var isolatedToolSheets: Self { IsolatedToolSheets() }
}

/// 디스크에 쓰지 않는 테스트용 UserDefaults. 값은 메모리 사전에만 두고, 읽기·쓰기 기본 메서드를 모두 가로챈다.
/// 설정 클래스(SettingsStore·FeatureSettings·DragWheelSettings·ClipboardSettings·SettingsNavigator)는 object/set/remove 와
/// 타입별 getter 만 쓰므로 그대로 동작한다. KVO·didChangeNotification 은 지원하지 않는다 (앱 코드가 쓰지 않는다).
final class InMemoryDefaults: UserDefaults, @unchecked Sendable {
    let suiteName: String
    private var values: [String: Any] = [:]
    private var registered: [String: Any] = [:]

    init(label: String = "") {
        let name = TestSupport.testDefaultsPrefix + "mem." + (label.isEmpty ? "" : label + ".") + UUID().uuidString
        suiteName = name
        super.init(suiteName: name)!
    }

    override func object(forKey defaultName: String) -> Any? { values[defaultName] ?? registered[defaultName] }
    override func set(_ value: Any?, forKey defaultName: String) {
        if let value { values[defaultName] = value } else { values.removeValue(forKey: defaultName) }
    }
    override func removeObject(forKey defaultName: String) { values.removeValue(forKey: defaultName) }
    override func set(_ value: Bool, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Int, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Double, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ value: Float, forKey defaultName: String) { values[defaultName] = value }
    override func set(_ url: URL?, forKey defaultName: String) { set(url as Any?, forKey: defaultName) }
    override func string(forKey defaultName: String) -> String? { object(forKey: defaultName) as? String }
    override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { object(forKey: defaultName) as? [String: Any] }
    override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    override func integer(forKey defaultName: String) -> Int { (object(forKey: defaultName) as? NSNumber)?.intValue ?? 0 }
    override func double(forKey defaultName: String) -> Double { (object(forKey: defaultName) as? NSNumber)?.doubleValue ?? 0 }
    override func float(forKey defaultName: String) -> Float { (object(forKey: defaultName) as? NSNumber)?.floatValue ?? 0 }
    override func bool(forKey defaultName: String) -> Bool { (object(forKey: defaultName) as? NSNumber)?.boolValue ?? false }
    override func url(forKey defaultName: String) -> URL? { object(forKey: defaultName) as? URL }
    override func register(defaults registrationDictionary: [String: Any]) { registered.merge(registrationDictionary) { $1 } }
    override func dictionaryRepresentation() -> [String: Any] { registered.merging(values) { $1 } }
    override func persistentDomain(forName domainName: String) -> [String: Any]? { domainName == suiteName && !values.isEmpty ? values : nil }
    override func removePersistentDomain(forName domainName: String) { if domainName == suiteName { values = [:] } }
    override func synchronize() -> Bool { true }
}
