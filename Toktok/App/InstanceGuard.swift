import AppKit

/// 같은 번들 ID 의 톡톡이 둘 이상 떠 있을 때(예: /Applications 의 Release 와 개발 중인 Debug 빌드) 전역 입력을 바꾸는 기능
/// (스니펫 자동 확장, 워크플로 핫키)을 **한 인스턴스만** 갖게 하는 판정. 둘이 같이 켜져 있으면 같은 키 입력에 둘 다 반응해
/// ⌫·⌘V 가 두 번 가고(글자가 더 지워짐) 핫키 체인이 두 번 실행된다.
///
/// 규칙: **가장 먼저 뜬 인스턴스가 갖는다.** 나보다 먼저 뜬(또는 언제 떴는지 모르는) 같은 번들 ID 의 인스턴스가 하나라도 살아 있으면
/// 갖지 않고, 그것들이 모두 끝나면 이어받는다. 나보다 나중에 뜬 인스턴스는 나를 막지 않는다.
/// - "다른 인스턴스가 하나도 없을 때만" 으로 두면 셋 이상 떠 있다가 먼저 뜬 쪽이 끝났을 때 남은 둘이 서로를 보고 아무도 갖지 않는다.
///   먼저 뜬 순서는 모든 프로세스가 같은 LaunchServices 값(`launchDate`)으로 보므로, 각자 판정해도 갖는 쪽이 하나로 정해진다.
/// - 언제 떴는지 모르면(`launchDate` 가 nil) 먼저 뜬 것으로 본다. 그때는 서로 막아 둘 다 갖지 않을 수는 있어도 둘 다 갖지는 않는다.
/// - 실행 목록의 변화는 `InstanceOwnership` 이 `NSWorkspace.runningApplications` KVO 로 받아 다시 판정한다
///   (LSUIElement 앱의 종료에는 `didTerminateApplicationNotification` 이 오지 않는다).
/// - 나 자신이 없는 실행 목록은 믿지 않는다 (`isPlausibleSnapshot`): LaunchServices 가 잠깐 빈 목록을 줄 때 맡아 버리면 둘이 함께 갖는다.
/// 판정은 순수 함수로 두어 테스트한다.
enum InstanceGuard {
    struct Instance: Equatable, Sendable {
        var pid: pid_t
        var bundleID: String?
        /// LaunchServices 가 기록한 실행 시각. LaunchServices 를 거치지 않고 뜬 프로세스는 nil.
        var launchDate: Date?
        /// 앱 테스트의 host 로 떠 있는 인스턴스 (`AppDataLocation` 표식). 전역 입력을 맡지 않으므로 남을 막지도 않는다.
        var isTestHost: Bool

        init(pid: pid_t, bundleID: String?, launchDate: Date? = nil, isTestHost: Bool = false) {
            self.pid = pid
            self.bundleID = bundleID
            self.launchDate = launchDate
            self.isTestHost = isTestHost
        }
    }

    /// `other` 가 `me` 보다 먼저 떴는지. 실행 시각이 같으면 PID 가 작은 쪽이 먼저다.
    /// 어느 한쪽의 실행 시각이라도 모르면 먼저 뜬 것으로 본다 (모를 때 둘 다 갖는 일이 없게).
    static func launched(_ other: Instance, before me: Instance) -> Bool {
        guard let theirs = other.launchDate, let mine = me.launchDate else { return true }
        if theirs != mine { return theirs < mine }
        return other.pid < me.pid
    }

    /// 나를 막는 인스턴스: 같은 번들 ID 이고 나보다 먼저 뜬(또는 언제 떴는지 모르는) 다른 프로세스. 먼저 뜬 순서로.
    /// 첫 항목이 지금 전역 입력을 갖고 있을 인스턴스다. 내 번들 ID 를 모르면(테스트 실행 파일 등) 늘 빈 배열.
    /// 테스트 host 는 판정을 시작하지 않아 아무것도 맡지 않으므로 막는 쪽에 세지 않는다 (먼저 떠 있어도 Release 가 맡는다).
    static func blockers(of me: Instance, among running: [Instance]) -> [Instance] {
        guard let bundleID = me.bundleID else { return [] }
        return running
            .filter { $0.pid != me.pid && $0.bundleID == bundleID && !$0.isTestHost && launched($0, before: me) }
            .sorted { lhs, rhs in
                switch (lhs.launchDate, rhs.launchDate) {
                case let (l?, r?) where l != r: return l < r
                case (nil, _?): return true
                case (_?, nil): return false
                default: return lhs.pid < rhs.pid
                }
            }
    }

    /// 나를 막는 인스턴스가 하나도 없을 때만 true
    static func shouldOwnGlobalInput(me: Instance, running: [Instance]) -> Bool {
        blockers(of: me, among: running).isEmpty
    }

    /// 실행 목록을 판정에 써도 되는지: 내 번들 ID 를 알면 목록에 나 자신이 있어야 한다.
    /// 자신이 빠진 목록은 LaunchServices 가 잠깐 돌려준 빈 목록이다 (그대로 쓰면 먼저 뜬 쪽이 살아 있는데 맡는다).
    static func isPlausibleSnapshot(_ running: [Instance], me: Instance) -> Bool {
        me.bundleID == nil || running.contains { $0.pid == me.pid }
    }

    /// 지금 이 프로세스
    @MainActor
    static func current() -> Instance {
        Instance(
            pid: ProcessInfo.processInfo.processIdentifier,
            bundleID: Bundle.main.bundleIdentifier,
            launchDate: NSRunningApplication.current.launchDate
        )
    }

    /// 지금 떠 있는 같은 번들 ID 의 인스턴스들 (나 자신 포함, 끝난 것은 뺀다).
    /// `NSWorkspace.shared.runningApplications` 에서 고른다: KVO 로 지켜보는 바로 그 목록이라 알림과 내용이 어긋나지 않는다.
    /// `NSRunningApplication.runningApplications(withBundleIdentifier:)` 는 쓰지 않는다: 같은 번들 앱이 뜨고 끝날 때
    /// 가끔 자기 자신까지 빠진 빈 배열을 돌려준다 (실험에서 약 3500번 중 13번, 같은 순간 NSWorkspace 목록은 정상).
    @MainActor
    static func runningInstances() -> [Instance] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        return NSWorkspace.shared.runningApplications
            .filter { $0.bundleIdentifier == bundleID && !$0.isTerminated }
            .map {
                Instance(
                    pid: $0.processIdentifier, bundleID: $0.bundleIdentifier, launchDate: $0.launchDate,
                    isTestHost: AppDataLocation.isTestHost(
                        pid: $0.processIdentifier,
                        startDate: AppDataLocation.processStartDate($0.processIdentifier) ?? $0.launchDate
                    )
                )
            }
    }
}
