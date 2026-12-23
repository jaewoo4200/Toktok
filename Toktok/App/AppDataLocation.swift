import Foundation

/// 톡톡이 사용자 폴더에 쓰는 곳(데이터·캐시·로그)의 뿌리와, 앱 테스트의 host 로 떠 있는지의 판정.
///
/// 앱 테스트(ToktokTests)는 Debug Toktok.app 을 host 로 띄워 `AppDelegate` 를 그대로 돌린다. 그때 실제
/// `~/Library/Application Support/Toktok`(학습 기록·통계·스니펫·클립보드 기록·워크플로 데이터), `~/Library/Caches/Toktok`,
/// `~/Library/Logs/Toktok` 에 쓰면 매일 쓰는 Release 의 기록과 진단 로그에 테스트 흔적이 섞이고 로그가 회전돼 밀려난다.
/// 그래서 host 로 떠 있으면 셋 모두를 사용자 임시 폴더 아래 `ToktokTestHost-<pid>/` 로 보낸다.
///
/// 그 폴더는 다른 톡톡 인스턴스가 이 프로세스를 테스트 host 로 알아보는 표식도 된다 (`InstanceGuard.runningInstances`:
/// 테스트 host 는 전역 입력을 맡지 않으므로 소유 판정에서 뺀다). 끝난 host 의 폴더는 다음 host 가 쓸어 낸다.
/// 끝난 host 의 표식이 남은 채 보통 인스턴스가 같은 pid 를 받으면 그 인스턴스를 host 로 잘못 볼 수 있으므로 (리뷰 G 11):
/// 표식은 그 프로세스가 시작한 뒤에 만들어진 것만 믿고(`markerIsCurrent`, 시작 시각은 커널 기록), 보통 실행은 시작할 때 자기 pid 의
/// 낡은 표식을 지우며, 테스트 host 는 자기 폴더를 새로 만든다 (`prepareTestHostFolder`).
enum AppDataLocation {
    struct Roots: Equatable, Sendable {
        var applicationSupport: URL
        var caches: URL
        var logs: URL
    }

    /// 앱 테스트(XCTest/Swift Testing)의 host 로 떠 있는지
    nonisolated static var isHostingTests: Bool {
        isHostingTests(environment: ProcessInfo.processInfo.environment)
    }

    nonisolated static func isHostingTests(environment: [String: String]) -> Bool {
        environment["XCTestConfigurationFilePath"] != nil
    }

    static let testHostFolderPrefix = "ToktokTestHost-"

    /// 같은 사용자의 모든 프로세스가 같은 값으로 보는 임시 폴더 (`confstr(_CS_DARWIN_USER_TEMP_DIR)`).
    /// `TMPDIR` 환경 변수는 프로세스마다 다를 수 있어 표식 위치로 쓰지 않는다.
    static let userTemporaryDirectory: URL = {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        if length > 0 {
            var buffer = [CChar](repeating: 0, count: length)
            if confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) > 0 {
                return URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
            }
        }
        return FileManager.default.temporaryDirectory
    }()

    /// pid 하나의 테스트 host 폴더
    static func testHostFolder(pid: pid_t, in temporary: URL = userTemporaryDirectory) -> URL {
        temporary.appending(path: "\(testHostFolderPrefix)\(pid)", directoryHint: .isDirectory)
    }

    /// 사용자 폴더(`home`) 또는 테스트 host 폴더 아래의 세 뿌리
    static func roots(home: URL, testHostFolder: URL?) -> Roots {
        let base = testHostFolder ?? home.appending(path: "Library", directoryHint: .isDirectory)
        return Roots(
            applicationSupport: base.appending(path: "Application Support/Toktok", directoryHint: .isDirectory),
            caches: base.appending(path: "Caches/Toktok", directoryHint: .isDirectory),
            logs: base.appending(path: "Logs/Toktok", directoryHint: .isDirectory)
        )
    }

    /// 이 프로세스의 뿌리. 처음 읽을 때 정하고(테스트 host 면 표식 폴더를 만들고 끝난 host 의 폴더를 쓸어 낸다) 끝날 때까지 바꾸지 않는다.
    static let current: Roots = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let pid = ProcessInfo.processInfo.processIdentifier
        guard isHostingTests else {
            // 같은 pid 를 썼던 끝난 host 의 표식이 남아 있으면 지운다 (다른 인스턴스가 나를 host 로 보지 않게)
            try? FileManager.default.removeItem(at: testHostFolder(pid: pid))
            return roots(home: home, testHostFolder: nil)
        }
        let folder = testHostFolder(pid: pid)
        prepareTestHostFolder(folder)
        sweepStaleTestHostFolders(except: pid)
        return roots(home: home, testHostFolder: folder)
    }()

    static var applicationSupport: URL { current.applicationSupport }
    static var caches: URL { current.caches }
    static var logs: URL { current.logs }

    /// 테스트 host 의 자기 폴더를 새로 만든다. 같은 pid 를 썼던 끝난 host 의 폴더가 남아 있으면 먼저 지운다 (리뷰 G V4):
    /// 물려받으면 생성 시각이 옛것이라 다른 인스턴스가 이 host 를 host 로 보지 못하고(`markerIsCurrent`), 옛 host 의 데이터도 이어받는다.
    static func prepareTestHostFolder(_ folder: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// 다른 프로세스(`pid`, 시작 시각 `startDate`)가 테스트 host 로 떠 있는지: 그 프로세스가 시작한 뒤에 만든 표식 폴더가 있는지.
    /// 실제 실행 목록에서는 `processStartDate(_:)`(커널 기록)를 넘긴다 (`InstanceGuard.runningInstances`).
    static func isTestHost(pid: pid_t, startDate: Date?, in temporary: URL = userTemporaryDirectory) -> Bool {
        let path = testHostFolder(pid: pid, in: temporary).path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return false }
        return markerIsCurrent(createdAt: attributes[.creationDate] as? Date, startDate: startDate)
    }

    /// 표식을 만든 시각과 프로세스 시작 시각의 허용 차 (파일 시각 해상도)
    static let markerClockSlack: TimeInterval = 2

    /// 표식이 지금 그 pid 의 프로세스 것인지: 시작 시각보다 앞서 만들어졌으면 같은 pid 를 썼던 끝난 host 의 것이다.
    /// 어느 시각이든 모르면 표식을 믿지 않는다 (리뷰 G V5): 그러면 그 인스턴스는 보통 인스턴스로 세어져 `InstanceGuard` 규칙대로
    /// 남을 막는 쪽에 남는다 (실행 시각을 모르는 인스턴스는 먼저 뜬 것으로 본다). 둘이 함께 전역 입력을 맡는 쪽으로는 틀리지 않는다.
    static func markerIsCurrent(createdAt: Date?, startDate: Date?) -> Bool {
        guard let createdAt, let startDate else { return false }
        return createdAt >= startDate.addingTimeInterval(-markerClockSlack)
    }

    /// 프로세스가 시작한 시각 (커널의 `kp_proc.p_starttime`, sysctl KERN_PROC_PID). 그 pid 의 프로세스가 없으면 nil.
    /// LaunchServices 의 `launchDate` 와 달리 LaunchServices 를 거치지 않고 뜬 프로세스에도 있다.
    static func processStartDate(_ pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }

    // MARK: - 끝난 host 의 폴더 쓸기

    /// 폴더 이름 가운데 지울 것: 테스트 host 표식이고, 그 pid 가 `except` 가 아니며 이미 끝난 것.
    static func staleTestHostFolderNames(_ names: [String], except: pid_t, isAlive: (pid_t) -> Bool) -> [String] {
        names.filter { name in
            guard name.hasPrefix(testHostFolderPrefix),
                  let pid = pid_t(name.dropFirst(testHostFolderPrefix.count)), pid > 0
            else { return false }
            return pid != except && !isAlive(pid)
        }
    }

    /// 프로세스가 살아 있는지 (`kill(pid, 0)`: 신호를 보내지 않고 존재만 본다. 남의 프로세스면 EPERM 이어도 살아 있다)
    static func processIsAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    static func sweepStaleTestHostFolders(
        in temporary: URL = userTemporaryDirectory, except: pid_t,
        isAlive: (pid_t) -> Bool = processIsAlive
    ) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: temporary.path) else { return }
        for name in staleTestHostFolderNames(names, except: except, isAlive: isAlive) {
            try? fm.removeItem(at: temporary.appending(path: name, directoryHint: .isDirectory))
        }
    }
}
