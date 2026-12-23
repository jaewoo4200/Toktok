import AppKit
import Testing
@testable import Toktok

/// 개발용 분산 알림 훅의 관문: 빌드·환경 변수 판정, 출력 경로 제한, 알림 이름, key spec 분담.
/// 파일은 임시 폴더에만 만든다 (거부 검사는 쓰기 없이 판정 함수로 본다).
@Suite("DeveloperHooks")
@MainActor
struct DeveloperHooksTests {
    // MARK: - 켜짐 판정

    @Test func enabledOnlyInDebugBuildsUnlessTurnedOff() {
        #expect(DeveloperHooks.isEnabled(debugBuild: false, environment: [:]) == false)
        #expect(DeveloperHooks.isEnabled(debugBuild: false, environment: ["TOKTOK_DEV_HOOKS": "1"]) == false)
        #expect(DeveloperHooks.isEnabled(debugBuild: true, environment: [:]) == true)
        #expect(DeveloperHooks.isEnabled(debugBuild: true, environment: ["TOKTOK_DEV_HOOKS": "0"]) == false)
        #expect(DeveloperHooks.isEnabled(debugBuild: true, environment: ["TOKTOK_DEV_HOOKS": "1"]) == true)
        // 앱 테스트의 host 로 떠 있으면 Debug 에서도 끈다 (tests-1)
        #expect(DeveloperHooks.isEnabled(debugBuild: true, environment: ["XCTestConfigurationFilePath": "/x.xctestconfiguration"]) == false)
    }

    /// ToktokTests 는 Debug 구성으로 돈다. 앱 타깃이 `DEBUG` 조건으로 컴파일됐는지 (project.yml → SWIFT_ACTIVE_COMPILATION_CONDITIONS)
    @Test func appTargetIsCompiledWithDebugCondition() {
        #expect(DeveloperHooks.isDebugBuild)
    }

    // MARK: - 출력 경로

    @Test(arguments: [
        "/tmp/x.txt",
        "/private/tmp/a/b.txt",
        FileManager.default.temporaryDirectory.appendingPathComponent("r.txt").path,
        "/private/var/folders/zz/abc/T/x.png",
    ])
    func allowsTemporaryFolders(path: String) {
        #expect(DeveloperHooks.allowsOutput(path: path, allowedRoots: DeveloperHooks.allowedOutputRoots))
    }

    @Test(arguments: [
        NSHomeDirectory() + "/.zshrc",
        "/tmp/../Users/x/.zshrc",
        "x.txt",
        "/private/tmpx/evil",
        "",
        "/tmp",
        "/private/tmp/",
        "/private/var/folders",
    ])
    func rejectsPathsOutsideTemporaryFolders(path: String) {
        #expect(!DeveloperHooks.allowsOutput(path: path, allowedRoots: DeveloperHooks.allowedOutputRoots))
    }

    @Test func outputURLGivesResolvedURLOnlyForAllowedPaths() throws {
        let url = try #require(DeveloperHooks.outputURL(for: "/tmp/toktok-hooks-test.txt"))
        #expect(url.path == "/private/tmp/toktok-hooks-test.txt")
        #expect(DeveloperHooks.outputURL(for: NSHomeDirectory() + "/.zshrc") == nil)
        #expect(DeveloperHooks.outputURL(for: "relative/report.txt") == nil)
    }

    /// 심볼릭 링크는 비교 전에 푼다: 허용 루트 안의 링크가 밖을 가리키면 거부, 아직 없는 꼬리가 붙어도, 끊어진 링크도 거부
    @Test func resolvesSymlinksBeforeComparing() throws {
        let fm = FileManager.default
        let root = try TestSupport.makeTemporaryDirectory()
        let outside = try TestSupport.makeTemporaryDirectory()
        defer {
            try? fm.removeItem(at: root)
            try? fm.removeItem(at: outside)
        }
        try fm.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: root.appending(path: "out"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appending(path: "inside"), withDestinationURL: root.appending(path: "sub"))
        try fm.createSymbolicLink(
            atPath: root.appending(path: "dangling.txt").path,
            withDestinationPath: outside.appending(path: "missing.txt").path
        )
        let roots = [root.path]

        #expect(DeveloperHooks.allowsOutput(path: root.appending(path: "sub/new.txt").path, allowedRoots: roots))
        #expect(DeveloperHooks.allowsOutput(path: root.appending(path: "new/deeper.txt").path, allowedRoots: roots))
        #expect(DeveloperHooks.allowsOutput(path: root.appending(path: "inside/x.txt").path, allowedRoots: roots))
        #expect(!DeveloperHooks.allowsOutput(path: root.appending(path: "out/x.txt").path, allowedRoots: roots))
        #expect(!DeveloperHooks.allowsOutput(path: root.appending(path: "out/new/x.txt").path, allowedRoots: roots))
        #expect(!DeveloperHooks.allowsOutput(path: root.appending(path: "dangling.txt").path, allowedRoots: roots))
        // 루트 이름을 접두로만 공유하는 형제 폴더는 아래가 아니다
        #expect(!DeveloperHooks.allowsOutput(path: root.path + "x/evil.txt", allowedRoots: roots))

        // 돌려주는 URL 은 링크를 푼 실제 경로 (쓰기는 그 URL 에 한다)
        let resolved = try #require(DeveloperHooks.outputURL(for: root.appending(path: "inside/x.txt").path))
        #expect(resolved.path == root.appending(path: "sub/x.txt").path)
    }

    @Test func writeReportWritesOnlyInsideTemporaryFolders() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "report.txt").path
        #expect(DeveloperHooks.writeReport("query=x\n", to: path, hook: "test"))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "query=x\n")
        #expect(!DeveloperHooks.writeReport("query=x\n", to: "/private/tmpx/evil/report.txt", hook: "test"))
    }

    // MARK: - 이름과 등록

    @Test func notificationNamesForAllInstancesAndThisProcess() {
        #expect(DeveloperHooks.names(for: "probe", pid: 123) == ["com.jaewoolee.toktok.probe", "com.jaewoolee.toktok.123.probe"])
    }

    @Test func commandListHasNoDuplicatesAndCoversEveryObserver() {
        let commands = DeveloperHooks.allCommands
        #expect(Set(commands).count == commands.count)
        #expect(commands.contains(DeveloperKeyEvents.command))
        #expect(commands.contains(SpotlightDiagnostics.command))
    }

    /// `key` 의 spec 하나는 한 쪽만 처리한다 (예전에는 `key down` 을 AppDelegate 와 DeveloperKeyEvents 가 함께 받아 두 칸 움직였다)
    @Test func keySpecsAreHandledByExactlyOneSide() {
        let launcherSpecs = AppDelegate.launcherKeySpecs
        #expect(launcherSpecs == ["pagedown", "pageup", "home", "end", "right", "left", "cmd", "opt", "ctrl", "none"])
        #expect(launcherSpecs.isDisjoint(with: DeveloperKeyEvents.namedSpecs))
        for spec in launcherSpecs {
            #expect(!DeveloperKeyEvents.handles(spec), "\(spec) 가 키 이벤트로도 게시된다")
        }
        for spec in ["down", "up", "esc", "return", "tab", "shift-tap", "cmd+y", "shift+tab", "a"] {
            #expect(DeveloperKeyEvents.handles(spec), "\(spec)")
        }
        #expect(!DeveloperKeyEvents.handles("wait:500"))
    }

    @Test func observeRegistersBothNamesAndDeliversOnMainActor() async throws {
        let command = "tests.\(UUID().uuidString)"
        let received = ReceivedNames()
        // 이 테스트 host 에서는 훅이 꺼져 있다: observe 는 아무것도 등록하지 않는다
        #expect(DeveloperHooks.isEnabled == false)
        #expect(DeveloperHooks.observe(command) { _ in Issue.record("꺼진 훅이 불렸다") }.isEmpty)
        let tokens = DeveloperHooks.register(command) { note in received.names.append(note.name.rawValue) }
        defer {
            for token in tokens { DistributedNotificationCenter.default().removeObserver(token) }
        }
        #expect(tokens.count == 2)

        let expected = DeveloperHooks.names(for: command, pid: ProcessInfo.processInfo.processIdentifier)
        for name in expected {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name(name), object: nil, userInfo: nil, deliverImmediately: true
            )
        }
        let deadline = Date().addingTimeInterval(5)
        while received.names.count < expected.count, Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Set(received.names) == Set(expected))
    }
}

@MainActor
private final class ReceivedNames {
    var names: [String] = []
}
