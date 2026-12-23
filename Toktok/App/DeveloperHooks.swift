import Foundation

/// 개발·검증용 분산 알림 훅의 공용 관문 (`tools/toktokctl.swift` 가 보낸다).
///
/// 분산 알림은 같은 로그인 세션의 아무 프로세스(샌드박스 앱 포함)나 보낼 수 있고 받는 쪽은 발신자를 알 수 없다.
/// 그대로 열어 두면 남이 톡톡의 손쉬운 사용·자동화 권한을 빌려 쓰거나(검색어 넣고 ↩) 임의 경로에 파일을 쓰게 할 수 있다. 그래서
/// 1. 훅은 Debug 빌드에서만 등록한다. 릴리스 빌드는 하나도 등록하지 않는다. Debug 에서도 환경 변수 `TOKTOK_DEV_HOOKS=0` 이면 끈다.
/// 2. 파일을 쓰는 훅은 받은 경로를 `outputURL(for:)` 로 거르고, 임시 폴더 밖이면 아무것도 쓰지 않는다.
///
/// 알림 이름은 두 가지를 다 받는다: `com.jaewoolee.toktok.<명령>` (실행 중인 모든 톡톡이 반응) 과
/// `com.jaewoolee.toktok.<pid>.<명령>` (이 프로세스만). 여러 워크트리의 톡톡이 동시에 떠 있을 때 `tools/toktokctl.swift` 에
/// `TOKTOK_PID=<pid>` 를 주면 후자로 보내 다른 인스턴스를 건드리지 않는다.
enum DeveloperHooks {
    static let notificationPrefix = "com.jaewoolee.toktok."

    /// 앱이 받는 훅 명령 전체. 새 훅을 더하면 여기에도 적는다 (테스트가 중복을 본다).
    static let allCommands: [String] = [
        // AppDelegate
        "show", "hide", "snapshot", "probe", "query", "window",
        // DeveloperKeyEvents (런처 명령 spec 은 AppDelegate 가 넘긴 처리기로 보낸다)
        "key",
        // DragWheelController
        "wheel", "wheel.activate", "wheel.hide", "wheel.snapshot",
        // SpotlightDiagnostics
        "diagnose",
    ]

    // MARK: - 켜짐 판정

    /// 이 빌드에서 훅을 등록하는지. 릴리스 빌드에서는 항상 false.
    static var isEnabled: Bool {
        isEnabled(debugBuild: isDebugBuild, environment: ProcessInfo.processInfo.environment)
    }

    /// `#if DEBUG` 로 컴파일됐는지 (project.yml 의 Debug 구성은 XcodeGen 기본값으로 `SWIFT_ACTIVE_COMPILATION_CONDITIONS = DEBUG`)
    static var isDebugBuild: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// 앱 테스트의 host 로 떠 있을 때도 끈다 (`TOKTOK_PID` 없이 보낸 `toktokctl` 에 테스트 host 가 함께 반응하지 않게, `LaunchPlan`).
    static func isEnabled(debugBuild: Bool, environment: [String: String]) -> Bool {
        debugBuild && environment["TOKTOK_DEV_HOOKS"] != "0" && !AppDataLocation.isHostingTests(environment: environment)
    }

    // MARK: - 등록

    /// 모든 인스턴스용 이름과 이 프로세스 전용 이름
    static func names(for command: String, pid: Int32) -> [String] {
        [notificationPrefix + command, notificationPrefix + "\(pid)." + command]
    }

    /// 훅 하나를 두 이름으로 등록한다. 처리기는 메인 액터에서 불린다. 꺼져 있으면 아무것도 등록하지 않고 [] 를 돌려준다.
    /// 돌려준 토큰은 `DistributedNotificationCenter.default().removeObserver(_:)` 로 지운다 (앱은 끝날 때까지 두므로 보통 버린다).
    @discardableResult
    static func observe(_ command: String, handler: @escaping @MainActor (Notification) -> Void) -> [NSObjectProtocol] {
        guard isEnabled else { return [] }
        return register(command, handler: handler)
    }

    /// 켜짐 판정 없이 두 이름으로 등록한다 (`observe` 가 판정 뒤 부르고, 테스트는 꺼진 테스트 host 에서도 등록·전달을 확인한다)
    static func register(_ command: String, handler: @escaping @MainActor (Notification) -> Void) -> [NSObjectProtocol] {
        let center = DistributedNotificationCenter.default()
        return names(for: command, pid: ProcessInfo.processInfo.processIdentifier).map { name in
            center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { note in
                MainActor.assumeIsolated { handler(note) }
            }
        }
    }

    // MARK: - 출력 경로 제한

    /// 훅이 파일을 써도 되는 루트. `/tmp`, `/var` 는 `/private/…` 를 가리키는 심볼릭 링크라 비교 전에 루트도 푼다.
    static var allowedOutputRoots: [String] {
        [FileManager.default.temporaryDirectory.path, "/private/tmp", "/tmp", "/private/var/folders"]
    }

    /// 훅이 받은 출력 경로를 허용 루트 안의 실제 경로(심볼릭 링크를 푼 것)로 바꾼다. 상대 경로이거나 루트 밖이면 nil.
    /// 쓰기는 반드시 돌려준 URL 에 한다 (원래 문자열에 쓰면 `링크/../x` 같은 경로가 검사와 다른 곳을 가리킬 수 있다).
    static func outputURL(for rawPath: String) -> URL? {
        guard allowsOutput(path: rawPath, allowedRoots: allowedOutputRoots),
              let resolved = resolvedPath(rawPath)
        else { return nil }
        return URL(fileURLWithPath: resolved)
    }

    /// 경로가 허용 루트 중 하나의 아래인지. 경로 구성 요소 단위로 비교한다 ("/private/tmpx" 는 "/private/tmp" 아래가 아니다). 루트 자체는 안 된다.
    static func allowsOutput(path: String, allowedRoots: [String]) -> Bool {
        guard path.hasPrefix("/"), !path.contains("\0"), let resolved = resolvedPath(path) else { return false }
        let components = pathComponents(resolved)
        guard !components.contains("..") else { return false }
        return allowedRoots.contains { root in
            guard let resolvedRoot = resolvedPath(root) else { return false }
            let rootComponents = pathComponents(resolvedRoot)
            return !rootComponents.isEmpty
                && components.count > rootComponents.count
                && components.starts(with: rootComponents)
        }
    }

    /// 심볼릭 링크를 모두 푼 절대 경로. 아직 없는 꼬리(새로 만들 파일)는 실제로 있는 가장 깊은 조상을 realpath 로 풀고 뒤에 붙인다.
    /// 끊어진 심볼릭 링크(가리키는 곳이 없는 링크)를 만나면 nil: 쓰기가 그 링크를 따라가 루트 밖에 파일을 만들 수 있다.
    /// `URL.resolvingSymlinksInPath()` 는 없는 구성 요소가 하나라도 있으면 아무것도 풀지 않고 그대로 돌려줘서
    /// (임시 폴더 안의 `홈링크/없는폴더/x`, 끊어진 링크가 통과한다. 2026-10-22 실측) 쓰지 않는다.
    static func resolvedPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        var existing = URL(fileURLWithPath: path).standardizedFileURL.path
        var tail: [String] = []
        var info = stat()
        while lstat(existing, &info) != 0 {
            let parent = (existing as NSString).deletingLastPathComponent
            guard parent != existing, !parent.isEmpty else { return nil }
            tail.insert((existing as NSString).lastPathComponent, at: 0)
            existing = parent
        }
        guard let real = realpath(existing, nil) else { return nil }
        defer { free(real) }
        return tail.reduce(String(cString: real)) { ($0 as NSString).appendingPathComponent($1) }
    }

    private static func pathComponents(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    // MARK: - 쓰기 도우미

    /// `outputURL(for:)` 와 같고, 거부하면 로그를 남긴다.
    static func checkedOutputURL(_ rawPath: String, hook: String) -> URL? {
        if let url = outputURL(for: rawPath) { return url }
        NSLog("toktok dev hook %@: output path rejected (temporary folders only): %@", hook, rawPath)
        return nil
    }

    /// 보고서 텍스트를 허용된 경로에만 쓴다. 쓰기 직전에 다시 검사하고 원자적으로 쓴다
    /// (원자적 쓰기는 마지막 구성 요소가 심볼릭 링크여도 따라가지 않고 링크를 일반 파일로 바꿔 끼운다. 실측).
    @discardableResult
    static func writeReport(_ text: String, to rawPath: String, hook: String) -> Bool {
        guard let url = checkedOutputURL(rawPath, hook: hook) else { return false }
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil
    }
}
