import Foundation
import Testing
@testable import Toktok

/// 같은 번들 ID 의 톡톡이 여럿 떠 있을 때 전역 입력 기능(스니펫 자동 확장·워크플로 핫키)을 가장 먼저 뜬 한 인스턴스만 갖는 판정.
@Suite("InstanceGuard")
struct InstanceGuardTests {
    private let me: pid_t = 4242
    private let bundle = "com.jaewoolee.toktok"

    private func instance(_ pid: pid_t, launchedAt seconds: TimeInterval?, bundle: String? = "com.jaewoolee.toktok") -> InstanceGuard.Instance {
        InstanceGuard.Instance(pid: pid, bundleID: bundle, launchDate: seconds.map { Date(timeIntervalSinceReferenceDate: $0) })
    }

    @Test func soleInstanceOwnsGlobalInput() {
        let mine = instance(me, launchedAt: 100)
        #expect(InstanceGuard.shouldOwnGlobalInput(me: mine, running: [mine]))
        #expect(InstanceGuard.shouldOwnGlobalInput(me: mine, running: []))
    }

    @Test func earlierInstanceOfSameBundleBlocks() {
        let mine = instance(me, launchedAt: 100)
        let earlier = instance(100, launchedAt: 50)
        #expect(!InstanceGuard.shouldOwnGlobalInput(me: mine, running: [mine, earlier]))
        #expect(InstanceGuard.blockers(of: mine, among: [mine, earlier]) == [earlier])
    }

    /// 앱 테스트의 host 는 먼저 떠 있어도 막지 않는다: host 는 소유 판정을 시작하지 않아 아무것도 맡지 않는다 (leftovers-9)
    @Test func earlierTestHostDoesNotBlock() {
        let mine = instance(me, launchedAt: 100)
        var host = instance(100, launchedAt: 50)
        host.isTestHost = true
        #expect(InstanceGuard.shouldOwnGlobalInput(me: mine, running: [mine, host]))
        let earlier = instance(200, launchedAt: 60)
        #expect(InstanceGuard.blockers(of: mine, among: [host, mine, earlier]) == [earlier], "host 만 빠지고 다른 인스턴스는 그대로 막는다")
    }

    /// 실제 실행 목록에서 이 프로세스(테스트 host)는 표식 폴더로 host 로 알아본다
    @MainActor
    @Test func runningInstancesMarkThisTestHost() {
        let mine = InstanceGuard.runningInstances().first { $0.pid == ProcessInfo.processInfo.processIdentifier }
        #expect(mine?.isTestHost == true)
    }

    /// 나중에 뜬 인스턴스는 먼저 뜬 쪽을 막지 않는다 (먼저 뜬 쪽이 이미 갖고 있다)
    @Test func laterInstanceDoesNotBlock() {
        let mine = instance(me, launchedAt: 100)
        let later = instance(100, launchedAt: 150)
        #expect(InstanceGuard.shouldOwnGlobalInput(me: mine, running: [mine, later]))
    }

    /// 실행 시각을 모르면(어느 쪽이든) 먼저 뜬 것으로 본다: 둘 다 못 가질 수는 있어도 둘 다 갖지는 않는다
    @Test func unknownLaunchDateBlocksConservatively() {
        let mine = instance(me, launchedAt: 100)
        let unknown = instance(100, launchedAt: nil)
        #expect(!InstanceGuard.shouldOwnGlobalInput(me: mine, running: [unknown]))
        let mineUnknown = instance(me, launchedAt: nil)
        let known = instance(100, launchedAt: 150)
        #expect(!InstanceGuard.shouldOwnGlobalInput(me: mineUnknown, running: [known]))
    }

    @Test func sameLaunchDateTieBreaksByPID() {
        let low = instance(10, launchedAt: 100)
        let high = instance(20, launchedAt: 100)
        #expect(InstanceGuard.shouldOwnGlobalInput(me: low, running: [low, high]))
        #expect(!InstanceGuard.shouldOwnGlobalInput(me: high, running: [low, high]))
    }

    @Test func otherBundlesAndUnknownBundlesAreIgnored() {
        let running = [
            instance(100, launchedAt: 1, bundle: "com.apple.Safari"),
            instance(101, launchedAt: 1, bundle: nil),
        ]
        #expect(InstanceGuard.shouldOwnGlobalInput(me: instance(me, launchedAt: 100), running: running))
    }

    @Test func unknownOwnBundleAlwaysOwns() {
        let running = [instance(100, launchedAt: 1)]
        #expect(InstanceGuard.shouldOwnGlobalInput(me: instance(me, launchedAt: 100, bundle: nil), running: running))
    }

    /// 셋이 떠 있다가 가장 먼저 뜬 쪽이 끝나도 남은 둘 중 정확히 하나가 갖는다
    /// ("다른 인스턴스가 하나도 없을 때만" 이면 남은 둘이 서로를 보고 아무도 갖지 않았다)
    @Test func exactlyOneOwnerRemainsAfterEarliestQuits() {
        let a = instance(30, launchedAt: 10), b = instance(20, launchedAt: 20), c = instance(10, launchedAt: 30)
        func owners(_ all: [InstanceGuard.Instance]) -> [pid_t] {
            all.filter { InstanceGuard.shouldOwnGlobalInput(me: $0, running: all) }.map(\.pid)
        }
        #expect(owners([a, b, c]) == [a.pid])
        #expect(owners([b, c]) == [b.pid])
        #expect(owners([c]) == [c.pid])
        #expect(InstanceGuard.blockers(of: c, among: [a, b, c]).map(\.pid) == [a.pid, b.pid])
    }

    /// 나 자신이 빠진 목록(LaunchServices 가 잠깐 주는 빈 목록)은 판정에 쓰지 않는다. 내 번들 ID 를 모르면 늘 쓴다.
    @Test func snapshotWithoutSelfIsNotPlausible() {
        let mine = instance(me, launchedAt: 100)
        #expect(InstanceGuard.isPlausibleSnapshot([mine, instance(100, launchedAt: 50)], me: mine))
        #expect(!InstanceGuard.isPlausibleSnapshot([], me: mine))
        #expect(!InstanceGuard.isPlausibleSnapshot([instance(100, launchedAt: 150)], me: mine))
        #expect(InstanceGuard.isPlausibleSnapshot([], me: instance(me, launchedAt: 100, bundle: nil)))
    }

    /// 테스트 host 로 떠 있는 지금 프로세스가 보는 실제 실행 목록에는 자기 자신이 있다 (그래야 판정에 쓴다)
    @MainActor
    @Test func runningInstancesIncludeSelf() {
        let current = InstanceGuard.current()
        #expect(current.pid == ProcessInfo.processInfo.processIdentifier)
        #expect(InstanceGuard.isPlausibleSnapshot(InstanceGuard.runningInstances(), me: current))
    }
}
