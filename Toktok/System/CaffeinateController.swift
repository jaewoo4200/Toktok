import AppKit
import IOKit.pwr_mgt
import Observation
import ToktokCore

/// 잠자기 방지 (SPEC F-08). IOKit 전원 관리 assertion 으로 `caffeinate` 명령과 같은 원리로 동작한다.
///
/// - `caffeinateKeepsDisplayOn` 설정이 켜져 있으면 디스플레이 잠자기까지 막고(시스템 잠자기도 함께 막힌다), 꺼져 있으면 시스템 잠자기만 막는다.
/// - 시간을 정하면 만료 시점에 스스로 끈다. 켜진 상태에서 다시 켜면 시간만 새로 잰다.
/// - 조건부 모드(`caf until 앱`, `caf until pid n`): 그 프로세스를 `conditionPollInterval` 마다 보고(`kill(pid, 0)`), 끝나면 스스로 끈다.
///   조건부로 켜면 정한 시간은 없어지고, 시간·무기한으로 다시 켜면 조건이 없어진다 (마지막 명령 하나만 따른다).
/// - 상태는 @Observable 이라 메뉴 막대 아이콘, 설정 창, 검색 결과 부제가 함께 따라간다.
/// - 켜질 때·켜진 채 시간을 바꿀 때·정한 시간이 다 돼 꺼질 때·조건이 채워져 꺼질 때 사용자 알림을 보낸다 (설정 `caffeinate.notifies`).
///   손으로 끌 때는 보내지 않고 알림 센터에 남은 항목만 지운다. 알림은 모두 같은 식별자를 써서 서로 대체한다.
@MainActor
@Observable
final class CaffeinateController {
    static let shared = CaffeinateController()
    /// 알림 센터 식별자 (접두 `toktok.caffeinate.` 뒤). 켜짐·변경·꺼짐이 모두 같은 항목을 대체한다.
    static let noticeIdentifier = "state"

    private(set) var isActive = false
    /// 만료 시각 (무기한이면 nil)
    private(set) var expiresAt: Date?
    /// 조건부 모드에서 기다리는 프로세스 (아니면 nil)
    private(set) var condition: CaffeinateCondition?

    @ObservationIgnored private var assertionID: IOPMAssertionID = 0
    /// 지금 잡고 있는 assertion 이 디스플레이까지 막는지 (알림 문구용; 설정이 바뀌어도 다시 켤 때까지는 그대로)
    @ObservationIgnored private var assertionKeepsDisplayOn = false
    @ObservationIgnored private var expiryTask: Task<Void, Never>?
    @ObservationIgnored private var conditionTask: Task<Void, Never>?
    /// 꺼짐→켜짐으로 바뀐 시각 (만료 알림의 "N 동안 켜 둔 뒤" 는 이때부터 정한 만료 시각까지)
    @ObservationIgnored private var activatedAt: Date?
    /// 알림에 영향 주는 상태가 바뀔 때마다 1 증가. 권한 대화상자를 기다리다 늦게 나가는 알림이 그 사이 바뀐 상태를 말하지 않게 한다.
    @ObservationIgnored private var noticeGeneration = 0

    /// 알림을 실제로 내보내는 곳 (테스트에서 가짜로 바꿔 끼움)
    @ObservationIgnored var noticePoster: CaffeinateNoticePosting = CaffeinateNoticeNotifier()
    /// 알림을 보낼지 (기본: 설정 `caffeinate.notifies`)
    @ObservationIgnored var notificationsEnabled: @MainActor () -> Bool = { SettingsStore.shared.caffeinateNotifies }
    /// 조건부 모드가 보는 프로세스 상태 (테스트에서 가짜로 바꿔 끼움)
    @ObservationIgnored var processWatcher: CaffeinateProcessWatching = SystemProcessWatcher()
    /// 조건부 모드가 프로세스를 다시 보는 간격
    @ObservationIgnored var conditionPollInterval: Duration = .seconds(2)
    /// 켜 둔 시간을 재는 시계 (테스트는 고정 시계)
    @ObservationIgnored var now: @MainActor () -> Date = { Date() }

    /// 앱은 `shared` 하나만 쓴다. 테스트는 공유 인스턴스를 바꿔 끼우지 않도록 따로 만든다.
    init() {}

    /// 남은 시간 (꺼져 있거나 무기한이면 nil)
    var remaining: TimeInterval? {
        guard isActive, let expiresAt else { return nil }
        return max(0, expiresAt.timeIntervalSinceNow)
    }

    /// 메뉴·설정·검색 결과에 보여줄 상태 문구
    var statusText: String {
        guard isActive else { return "꺼짐" }
        if let condition { return "켜짐 · \(condition.name) 종료까지" }
        if let remaining { return "켜짐 · 남은 시간 \(DurationFormatter.korean(remaining))" }
        return "켜짐 · 무기한"
    }

    /// 앱 시작 때: 잠자기 방지는 늘 꺼진 채 시작하므로, 비정상 종료(크래시·강제 종료)로 알림 센터에 남은 "켜짐" 항목을 지운다.
    /// 같은 번들 ID 의 다른 인스턴스가 떠 있으면 그쪽이 켜 둔 항목일 수 있어 건드리지 않는다.
    func clearStaleNoticeAtLaunch() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID }
        guard others.isEmpty else { return }
        noticePoster.removeDelivered(identifier: Self.noticeIdentifier)
    }

    func apply(_ command: CaffeinateCommand) throws {
        switch command {
        case .indefinite: try activate(for: nil)
        case .timed(let seconds): try activate(for: seconds)
        case .off: deactivate()
        case .untilProcess(let target): try activate(until: target)
        }
    }

    /// 켜기. duration 이 nil 이면 무기한. 켜진 상태에서 다시 부르면 시간만 새로 잰다.
    /// 무기한→무기한은 바뀌는 게 없어 알림도, 세대 번호 증가도 없다 (권한 대화상자를 기다리는 첫 알림을 버리지 않기 위해).
    func activate(for duration: TimeInterval?) throws {
        let wasActive = isActive
        let isTimed = (duration ?? 0) > 0
        let unchanged = wasActive && !isTimed && expiresAt == nil && condition == nil
        if !isActive {
            try createAssertion()
            isActive = true
            activatedAt = now()
        }
        expiryTask?.cancel()
        expiryTask = nil
        clearCondition()
        if unchanged {
            DebugLog.log("caffeinate on (unchanged)")
            return
        }
        noticeGeneration &+= 1
        if isTimed, let duration {
            let expiry = Date().addingTimeInterval(duration)
            expiresAt = expiry
            expiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled, let self, self.expiresAt == expiry else { return }
                // 실제로 켜 둔 시간: 처음 켠 때부터 정한 만료 시각까지 (잠들어 있던 시간이나 타이머가 늦게 깬 시간은 세지 않는다)
                let ranFor = self.activatedAt.map { expiry.timeIntervalSince($0) } ?? duration
                self.deactivate(reason: .expired)
                DebugLog.log("caffeinate expired")
                self.notify(.expired(duration: ranFor))
            }
        } else {
            expiresAt = nil
        }
        DebugLog.log("caffeinate on \(duration.map { "\(Int($0))s" } ?? "indefinite")")
        notify(.activated(duration: duration, expiresAt: expiresAt, keepsDisplayOn: assertionKeepsDisplayOn, wasActive: wasActive))
    }

    /// 조건부로 켜기: `target` 이 끝나면 스스로 끈다. 지금 실행 중이 아니면 던진다 (켜지 않는다).
    /// 이미 켜져 있으면 정한 시간·이전 조건을 버리고 이 조건으로 바꾼다.
    func activate(until target: CaffeinateProcessTarget) throws {
        guard let process = processWatcher.resolve(target) else {
            switch target {
            case .app(let name): throw ActionError.failed("실행 중인 앱에서 “\(name)” 을(를) 찾지 못했습니다")
            case .pid(let pid): throw ActionError.failed("pid \(pid) 프로세스가 실행 중이 아닙니다")
            }
        }
        let wasActive = isActive
        if !isActive {
            try createAssertion()
            isActive = true
            activatedAt = now()
        }
        expiryTask?.cancel()
        expiryTask = nil
        expiresAt = nil
        clearCondition()
        condition = process
        noticeGeneration &+= 1
        let interval = conditionPollInterval
        conditionTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.condition == process else { return }
                guard !self.processWatcher.isRunning(pid: process.pid) else { continue }
                let ranFor = self.activatedAt.map { self.now().timeIntervalSince($0) } ?? 0
                self.deactivate(reason: .conditionMet)
                DebugLog.log("caffeinate condition met (pid \(process.pid))")
                self.notify(.conditionMet(name: process.name, duration: ranFor))
                return
            }
        }
        DebugLog.log("caffeinate on until pid \(process.pid)")
        notify(.activatedUntil(name: process.name, keepsDisplayOn: assertionKeepsDisplayOn, wasActive: wasActive))
    }

    private func clearCondition() {
        conditionTask?.cancel()
        conditionTask = nil
        condition = nil
    }

    /// 설정이 켜져 있을 때만. 보내기 직전에 세대 번호와 설정을 다시 봐서, 기다리는 사이 상태가 바뀌었거나 설정이 꺼진 알림은 버린다.
    private func notify(_ notice: CaffeinateNotice) {
        guard notificationsEnabled() else { return }
        let generation = noticeGeneration
        noticePoster.post(notice, identifier: Self.noticeIdentifier) { [weak self] in
            guard let self else { return false }
            return self.noticeGeneration == generation && self.notificationsEnabled()
        }
    }

    /// 손으로 끄기 (메뉴·설정·`caf off`·종료). 알림은 보내지 않고, 알림 센터에 남은 "켜짐" 항목만 지운다.
    func deactivate() {
        deactivate(reason: .manual)
    }

    private enum DeactivationReason { case manual, expired, conditionMet }

    private func deactivate(reason: DeactivationReason) {
        expiryTask?.cancel()
        expiryTask = nil
        expiresAt = nil
        clearCondition()
        guard isActive else { return }
        releaseAssertion()
        isActive = false
        activatedAt = nil
        noticeGeneration &+= 1
        DebugLog.log("caffeinate off")
        // 손으로 껐거나, 만료·조건 충족이지만 설정이 꺼져 있어 "꺼짐" 으로 대체하지 않을 때: 남은 "켜짐" 항목을 지운다 (지우기는 권한·설정과 무관)
        if reason == .manual || !notificationsEnabled() {
            noticePoster.removeDelivered(identifier: Self.noticeIdentifier)
        }
    }

    func toggle() throws {
        if isActive { deactivate() } else { try activate(for: nil) }
    }

    // MARK: - IOKit

    private func createAssertion() throws {
        let keepsDisplayOn = SettingsStore.shared.caffeinateKeepsDisplayOn
        let type = keepsDisplayOn
            ? kIOPMAssertionTypePreventUserIdleDisplaySleep
            : kIOPMAssertionTypePreventUserIdleSystemSleep
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "톡톡 Caffeinate" as CFString,
            &id
        )
        guard result == kIOReturnSuccess else {
            throw ActionError.failed("잠자기 방지를 켜지 못했습니다 (IOKit \(result))")
        }
        assertionID = id
        assertionKeepsDisplayOn = keepsDisplayOn
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }
}

// MARK: - 조건부 모드의 프로세스

/// 조건부 모드가 기다리는 프로세스
struct CaffeinateCondition: Equatable, Sendable {
    let pid: Int32
    /// 알림·상태 문구에 보일 이름 (앱 이름, 없으면 프로세스 이름이나 "pid n")
    let name: String
}

/// 프로세스 찾기·살아 있는지 보기 (테스트는 가짜)
@MainActor
protocol CaffeinateProcessWatching: AnyObject {
    /// 지금 실행 중인 대상. 없으면 nil.
    func resolve(_ target: CaffeinateProcessTarget) -> CaffeinateCondition?
    func isRunning(pid: Int32) -> Bool
    /// 고를 수 있는 앱 (Dock 에 보이는 보통 앱, 톡톡 제외)
    func runningApps() -> [CaffeinateAppMatcher.Candidate]
}

/// NSWorkspace 실행 목록과 `kill(pid, 0)` 으로 본다
@MainActor
final class SystemProcessWatcher: CaffeinateProcessWatching {
    func resolve(_ target: CaffeinateProcessTarget) -> CaffeinateCondition? {
        switch target {
        case .app(let name):
            guard let app = CaffeinateAppMatcher.matches(name, in: runningApps()).first else { return nil }
            return CaffeinateCondition(pid: app.pid, name: app.name)
        case .pid(let pid):
            guard isRunning(pid: pid) else { return nil }
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? Self.processName(pid) ?? "pid \(pid)"
            return CaffeinateCondition(pid: pid, name: name)
        }
    }

    func isRunning(pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        // 다른 사용자의 프로세스는 신호를 보낼 수 없어 EPERM 이지만 살아 있다
        return kill(pid, 0) == 0 || errno == EPERM
    }

    func runningApps() -> [CaffeinateAppMatcher.Candidate] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != me,
                  let name = app.localizedName, !name.isEmpty else { return nil }
            return CaffeinateAppMatcher.Candidate(pid: app.processIdentifier, name: name)
        }
    }

    private static func processName(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        let name = String(cString: buffer)
        return name.isEmpty ? nil : name
    }
}

// MARK: - 알림 전송

/// Caffeinate 알림을 실제로 내보내는 곳. 테스트는 가짜를 끼워 식별자·보내기 직전 재확인 클로저·지우기 호출을 검사한다.
@MainActor
protocol CaffeinateNoticePosting: AnyObject {
    func post(_ notice: CaffeinateNotice, identifier: String, shouldDeliver: @escaping @MainActor () -> Bool)
    func removeDelivered(identifier: String)
}

/// 기본 구현: 사용자 알림 (권한이 없으면 조용히 건너뜀, Large Type 대체 없음)
@MainActor
final class CaffeinateNoticeNotifier: CaffeinateNoticePosting {
    private let notifier = UserNotifier(identifierPrefix: "toktok.caffeinate")

    func post(_ notice: CaffeinateNotice, identifier: String, shouldDeliver: @escaping @MainActor () -> Bool) {
        notifier.post(title: notice.title, body: notice.body, fallbackToLargeType: false, identifier: identifier, shouldDeliver: shouldDeliver)
    }

    func removeDelivered(identifier: String) {
        notifier.removeDelivered(identifier: identifier)
    }
}
