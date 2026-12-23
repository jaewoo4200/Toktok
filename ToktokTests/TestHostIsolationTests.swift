import AppKit
import Testing
@testable import Toktok

/// 앱 테스트의 host 로 뜬 톡톡이 사용자 입력·실제 데이터·로그·다른 인스턴스에 닿지 않는지 (tests-1, tests-10, spec-6, leftovers-9).
@MainActor
@Suite("TestHostIsolation")
struct TestHostIsolationTests {
    // MARK: - 시작 계획

    @Test func testHostStartsNothingThatTouchesTheUser() {
        let plan = LaunchPlan.make(isHostingTests: true, developerHooksEnabled: true)
        #expect(plan == LaunchPlan(
            startsOwnedFeatures: false, installsDeveloperHooks: false, clearsStaleState: false, showsOnboarding: false, warmsUpProviders: false
        ), "실제 연락처·북마크를 미리 읽지도 않는다")
    }

    @Test func normalLaunchStartsEverythingAndHooksFollowTheBuild() {
        let debug = LaunchPlan.make(isHostingTests: false, developerHooksEnabled: true)
        #expect(debug == LaunchPlan(
            startsOwnedFeatures: true, installsDeveloperHooks: true, clearsStaleState: true, showsOnboarding: true, warmsUpProviders: true
        ))
        let release = LaunchPlan.make(isHostingTests: false, developerHooksEnabled: false)
        #expect(release.installsDeveloperHooks == false)
        #expect(release.startsOwnedFeatures)
    }

    @Test func thisProcessIsATestHost() {
        #expect(AppDataLocation.isHostingTests)
        #expect(AppDataLocation.isHostingTests(environment: ["XCTestConfigurationFilePath": "/x"]))
        #expect(!AppDataLocation.isHostingTests(environment: [:]))
        #expect(LaunchPlan.current == LaunchPlan.make(isHostingTests: true, developerHooksEnabled: false))
    }

    /// 지금 떠 있는 host 의 AppDelegate 가 실제로 아무것도 켜지 않았다: ⌥⌥ 감시·드래그 휠·소유 판정 모두 꺼짐
    @Test func liveAppDelegateLeftGlobalInputOff() throws {
        let delegate = try #require(NSApp.delegate as? AppDelegate)
        #expect(delegate.launchPlan.startsOwnedFeatures == false)
        #expect(delegate.launchPlan.warmsUpProviders == false)
        #expect(delegate.tapMonitor?.isRunning == false)
        #expect(delegate.dragWheel?.isRunning == false)
        // 휠 감시의 시작은 소유 인스턴스만 한다: AppDelegate 가 start() 를 직접 부르지 않았다 (설정에서 휠을 꺼 둔 Mac 에서도 잡히게 허락 여부를 본다)
        #expect(delegate.dragWheel?.startAllowed == false)
        // 파일을 끄는 중의 런처 더블 탭 억제는 이어져 있다 (AppDelegate 의 연결 한 줄. 감시를 켜지 않아도 잇는다)
        #expect(delegate.dragWheel?.suppressedLauncherMonitor === delegate.tapMonitor)
        #expect(delegate.tapMonitor != nil)
        #expect(InstanceOwnership.shared.isStarted == false)
        #expect(InstanceOwnership.shared.ownsGlobalInput == false)
    }

    // MARK: - 데이터·캐시·로그 폴더

    @Test func rootsUnderHomeLibraryForNormalLaunch() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let roots = AppDataLocation.roots(home: home, testHostFolder: nil)
        #expect(roots.applicationSupport.path == "/Users/someone/Library/Application Support/Toktok")
        #expect(roots.caches.path == "/Users/someone/Library/Caches/Toktok")
        #expect(roots.logs.path == "/Users/someone/Library/Logs/Toktok")
    }

    @Test func rootsUnderTestHostFolder() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        let folder = AppDataLocation.testHostFolder(pid: 77, in: URL(fileURLWithPath: "/private/var/folders/xx/T", isDirectory: true))
        #expect(folder.path == "/private/var/folders/xx/T/ToktokTestHost-77")
        let roots = AppDataLocation.roots(home: home, testHostFolder: folder)
        #expect(roots.applicationSupport.path == "/private/var/folders/xx/T/ToktokTestHost-77/Application Support/Toktok")
        #expect(roots.caches.path == "/private/var/folders/xx/T/ToktokTestHost-77/Caches/Toktok")
        #expect(roots.logs.path == "/private/var/folders/xx/T/ToktokTestHost-77/Logs/Toktok")
    }

    /// 이 host 의 학습 기록·통계·스니펫·클립보드 기록·워크플로 데이터·로그가 모두 임시 폴더 아래로 간다
    @Test func everyStoreWritesUnderTheTestHostFolder() {
        let folder = AppDataLocation.testHostFolder(pid: ProcessInfo.processInfo.processIdentifier).standardizedFileURL.path
        let realLibrary = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library").standardizedFileURL.path
        let paths = [
            AppDataLocation.applicationSupport, AppDataLocation.caches, AppDataLocation.logs,
            DebugLog.url, SnippetStore.defaultFileURL, WorkflowStore.applicationSupportFolder, WorkflowStore.cachesFolder,
            UsageStore.defaultFileURL, UsageStatistics.defaultFileURL, URLHistoryStore.defaultFileURL, ClipboardHistory.defaultDirectory,
        ].map(\.standardizedFileURL.path)
        for path in paths {
            #expect(path.hasPrefix(folder + "/"), "\(path)")
            #expect(!path.hasPrefix(realLibrary + "/"), "\(path)")
        }
        #expect(FileManager.default.fileExists(atPath: folder), "다른 인스턴스가 알아볼 표식 폴더")
        let me = ProcessInfo.processInfo.processIdentifier
        #expect(AppDataLocation.isTestHost(pid: me, startDate: AppDataLocation.processStartDate(me)))
    }

    @Test func staleFolderNamesAreDeadTestHostsOnly() {
        let names = ["ToktokTestHost-10", "ToktokTestHost-20", "ToktokTestHost-30", "ToktokTestHost-x", "ToktokTestHost-", "Other-40", "ToktokTestHost--5"]
        let stale = AppDataLocation.staleTestHostFolderNames(names, except: 30, isAlive: { $0 == 20 })
        #expect(stale == ["ToktokTestHost-10"], "산 것(20)·나(30)·숫자가 아닌 것·다른 이름은 남긴다")
    }

    @Test func sweepRemovesOnlyDeadHostFolders() throws {
        let temp = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        for name in ["ToktokTestHost-10", "ToktokTestHost-20", "keep-me"] {
            try FileManager.default.createDirectory(at: temp.appending(path: name), withIntermediateDirectories: true)
        }
        AppDataLocation.sweepStaleTestHostFolders(in: temp, except: 99, isAlive: { $0 == 20 })
        let left = try FileManager.default.contentsOfDirectory(atPath: temp.path).sorted()
        #expect(left == ["ToktokTestHost-20", "keep-me"])
    }

    // MARK: - 끝난 host 의 표식과 pid 재사용 (리뷰 G 11·17·20·22)

    @Test func markerMustBeNewerThanTheProcessLaunch() {
        let launch = Date(timeIntervalSinceReferenceDate: 1_000)
        #expect(AppDataLocation.markerIsCurrent(createdAt: launch.addingTimeInterval(5), startDate: launch), "뜬 뒤에 만든 표식")
        #expect(AppDataLocation.markerIsCurrent(createdAt: launch.addingTimeInterval(-1), startDate: launch), "시각 허용 차 안")
        #expect(!AppDataLocation.markerIsCurrent(createdAt: launch.addingTimeInterval(-60), startDate: launch), "뜨기 전에 남은 표식")
        // 어느 시각이든 모르면 표식을 믿지 않는다: 그 인스턴스는 보통 인스턴스로 남을 막는다 (리뷰 G V5)
        #expect(!AppDataLocation.markerIsCurrent(createdAt: nil, startDate: launch))
        #expect(!AppDataLocation.markerIsCurrent(createdAt: launch, startDate: nil))
    }

    /// 같은 pid 를 썼던 끝난 host 의 표식이 남아 있어도, 그 뒤에 뜬 보통 인스턴스는 host 가 아니고 여전히 남을 막는다
    @Test func staleMarkerDoesNotTurnAReusedPidIntoATestHost() throws {
        let temp = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let pid: pid_t = 4242
        try FileManager.default.createDirectory(at: AppDataLocation.testHostFolder(pid: pid, in: temp), withIntermediateDirectories: true)

        let launchedLater = Date().addingTimeInterval(60)
        let reused = AppDataLocation.isTestHost(pid: pid, startDate: launchedLater, in: temp)
        #expect(!reused, "표식보다 나중에 뜬 프로세스")
        #expect(AppDataLocation.isTestHost(pid: pid, startDate: Date().addingTimeInterval(-60), in: temp), "표식을 만든 host 자신")
        #expect(!AppDataLocation.isTestHost(pid: pid, startDate: nil, in: temp), "시작 시각을 모르면 host 로 보지 않는다")
        #expect(!AppDataLocation.isTestHost(pid: 4343, startDate: Date().addingTimeInterval(-60), in: temp), "표식이 없는 pid")

        let me = InstanceGuard.Instance(pid: 5000, bundleID: "com.jaewoolee.toktok", launchDate: launchedLater.addingTimeInterval(10))
        let other = InstanceGuard.Instance(pid: pid, bundleID: "com.jaewoolee.toktok", launchDate: launchedLater, isTestHost: reused)
        #expect(InstanceGuard.blockers(of: me, among: [me, other]) == [other], "먼저 뜬 보통 인스턴스는 그대로 막는다")
    }

    /// 커널이 기록한 시작 시각: 지금 프로세스는 지금보다 앞이고, 없는 pid 는 nil (리뷰 G V5)
    @Test func processStartDateComesFromTheKernel() throws {
        let started = try #require(AppDataLocation.processStartDate(ProcessInfo.processInfo.processIdentifier))
        #expect(started <= Date())
        if let launch = NSRunningApplication.current.launchDate {
            #expect(abs(launch.timeIntervalSince(started)) < 30, "LaunchServices 실행 시각과 거의 같다")
        }
        #expect(AppDataLocation.processStartDate(99_999) == nil, "macOS 의 pid 는 99998 까지")
    }

    /// 테스트 host 가 같은 pid 의 낡은 폴더를 물려받지 않는다: 지우고 새로 만들어 생성 시각이 지금이고 옛 데이터가 없다 (리뷰 G V4)
    @Test func testHostFolderIsRecreatedNotInherited() throws {
        let temp = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temp) }
        let folder = AppDataLocation.testHostFolder(pid: 4242, in: temp)
        try FileManager.default.createDirectory(at: folder.appending(path: "Application Support/Toktok"), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folder.appending(path: "Application Support/Toktok/usage.json"))
        let before = Date()

        AppDataLocation.prepareTestHostFolder(folder)

        #expect(FileManager.default.fileExists(atPath: folder.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty, "옛 host 의 데이터를 이어받지 않는다")
        #expect(AppDataLocation.isTestHost(pid: 4242, startDate: before, in: temp), "새 표식은 이 프로세스 시작 뒤의 것")
    }
}
