import AppKit
import AudioToolbox
import CoreAudio
import IOKit.pwr_mgt
import ToktokCore

/// 시스템 명령 실행부의 이음매. 앱 가리기·종료·추출·휴지통 열기·AppleScript 를 부르는 액션은 이 프로토콜을 거친다.
/// 앱은 `LiveSystemControl.shared`(아래 `SystemControl` 정적 함수), 테스트는 부른 것을 기록하는 가짜를 넘긴다
/// (실제 앱을 가리거나 끄거나 디스크를 빼지 않게).
@MainActor
protocol SystemControlling: AnyObject {
    func hide(pid: pid_t) throws
    /// `pid` 앱을 앞으로 가져오고 나머지 일반 앱을 모두 가린다
    func hideOthers(keeping pid: pid_t) throws
    func quit(pid: pid_t, force: Bool) throws
    func eject(_ url: URL) throws
    func showTrash() throws
    /// 휴지통 비우기 (Finder AppleScript, 메인 스레드 밖 osascript)
    func emptyTrash() async throws
    /// Finder 를 뺀 모든 일반 앱에 종료 요청. 요청을 보낸 앱 수.
    @discardableResult func quitAllApps() -> Int
    func runningApps() -> [SystemControl.RunningApp]
    func mountedVolumes() -> [MountedVolume]
    func trashItemCount() -> Int?
    /// 다른 앱을 제어하는 AppleScript: 메인 스레드 밖(osascript 프로세스)에서, 제한 시간이 지나면 끝낸다 (`AppleScriptRunner`)
    func runAppleScript(_ source: String, controlling appName: String) async throws
    /// 사용자가 적은 AppleScript: 메인 스레드 밖(osascript 프로세스)에서, 제한 시간이 지나면 끝낸다
    func runUserAppleScript(_ source: String, timeout: Duration) async throws
    func isInstalled(bundleIdentifier: String) -> Bool
}

/// 실제 OS 를 부르는 이음매 구현
@MainActor
final class LiveSystemControl: SystemControlling {
    static let shared = LiveSystemControl()

    func hide(pid: pid_t) throws { try SystemControl.hide(pid: pid) }
    func hideOthers(keeping pid: pid_t) throws { try SystemControl.hideOthers(keeping: pid) }
    func quit(pid: pid_t, force: Bool) throws { try SystemControl.quit(pid: pid, force: force) }
    func eject(_ url: URL) throws { try SystemControl.eject(url) }
    func showTrash() throws { try SystemControl.showTrash() }
    func emptyTrash() async throws { try await SystemControl.emptyTrash() }
    @discardableResult func quitAllApps() -> Int { SystemControl.quitAllApps() }
    func runningApps() -> [SystemControl.RunningApp] { SystemControl.runningApps() }
    func mountedVolumes() -> [MountedVolume] { SystemControl.mountedVolumes() }
    func trashItemCount() -> Int? { SystemControl.trashItemCount() }
    func runAppleScript(_ source: String, controlling appName: String) async throws { try await AppleScriptRunner.run(source, controlling: appName) }
    func runUserAppleScript(_ source: String, timeout: Duration) async throws { try await UserAppleScriptRunner.run(source, timeout: timeout) }
    func isInstalled(bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }
}

/// F-11 시스템 명령의 OS 호출부. 공개 API 만 쓴다 (NSWorkspace, IOKit, CoreAudio, CGEvent, Apple Event).
/// AppleScript 는 공개 API 가 없는 두 곳(다크 모드 전환 → System Events, 휴지통 비우기 → Finder)에만 쓴다.
///
/// 확인 창은 호출자(SystemCommandAction)가 띄운다. 여기 함수들은 부르면 바로 실행한다.
@MainActor
enum SystemControl {
    enum Failure: LocalizedError {
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .failed(let message): return message
            }
        }
    }

    // MARK: - 전원

    /// 잠자기. IOPMSleepSystem (콘솔 사용자는 root 없이 된다), 실패하면 `pmset sleepnow`.
    static func sleep() throws {
        let port = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
        if port != 0 {
            let result = IOPMSleepSystem(port)
            IOServiceClose(port)
            if result == kIOReturnSuccess { return }
        }
        try run("/usr/bin/pmset", ["sleepnow"])
    }

    /// 디스플레이만 끈다 (`pmset displaysleepnow`). 암호 요구 설정에 따라 잠금도 된다.
    static func sleepDisplays() throws {
        try run("/usr/bin/pmset", ["displaysleepnow"])
    }

    /// 화면 잠금: 시스템 단축키 ⌃⌘Q 를 합성한다 (손쉬운 사용 권한 필요). 런처 패널이 닫힌 뒤 앞 앱에 전달되도록 잠시 뒤에 보낸다.
    static func lockScreen() throws {
        guard AccessibilityPermission.isTrusted else {
            throw Failure.failed("화면 잠금은 손쉬운 사용 권한이 필요합니다")
        }
        Keystroke.post(keyCode: Keystroke.keyQ, flags: [.maskCommand, .maskControl], after: .milliseconds(350))
    }

    enum PowerRequest {
        case restart, shutDown, logOut

        /// loginwindow 가 받는 Apple Event ID (Technical Q&A QA1134: kAERestart 'rest', kAEShutDown 'shut', kAEReallyLogOut 'rlgo')
        var eventID: AEEventID {
            switch self {
            case .restart: return 0x7265_7374
            case .shutDown: return 0x7368_7574
            case .logOut: return 0x726C_676F
            }
        }
    }

    /// 재시작·시스템 종료·로그아웃. loginwindow 에 Apple Event 를 보낸다 (확인은 호출자가 이미 받았다).
    static func request(_ request: PowerRequest) throws {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.loginwindow")
        let event = NSAppleEventDescriptor(
            eventClass: 0x6165_7674, // kCoreEventClass 'aevt'
            eventID: request.eventID,
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        do {
            _ = try event.sendEvent(options: [.noReply], timeout: 10)
        } catch {
            throw Failure.failed("시스템에 요청하지 못했습니다: \(error.localizedDescription)")
        }
    }

    // MARK: - 휴지통

    /// 휴지통 항목 수. 권한이 없어 읽지 못하면 nil.
    static func trashItemCount() -> Int? {
        let trash = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash", directoryHint: .isDirectory)
        return (try? FileManager.default.contentsOfDirectory(atPath: trash.path))?.filter { $0 != ".DS_Store" }.count
    }

    /// 휴지통을 Finder 창으로 연다
    static func showTrash() throws {
        let trash = (try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false))
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash", directoryHint: .isDirectory)
        guard NSWorkspace.shared.open(trash) else { throw Failure.failed("휴지통을 열지 못했습니다") }
    }

    /// 휴지통 비우기를 기다리는 시간. Finder 는 다 비운 뒤에 답하므로 항목이 많으면 오래 걸린다 (AppleScript 이벤트 기본 제한과 같은 2분).
    /// 시간이 지나 osascript 를 끝내도 Finder 는 하던 비우기를 계속한다.
    static let emptyTrashTimeout: TimeInterval = 120
    /// 다크 모드 전환을 기다리는 시간
    static let darkModeTimeout: TimeInterval = 15

    /// 휴지통 비우기 (Finder AppleScript). 외장 디스크의 휴지통도 함께 비워진다. `runner` 는 테스트가 기록만 하는 가짜로 바꾼다.
    static func emptyTrash(runner: FinderAutomation.Runner = FinderAutomation.live) async throws {
        try await AppleScriptRunner.run(
            #"tell application id "com.apple.finder" to empty trash"#,
            controlling: "Finder",
            timeout: emptyTrashTimeout,
            runner: runner
        )
    }

    // MARK: - 화면 보호기, 다크 모드

    static func startScreenSaver() throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ScreenSaver.Engine") else {
            throw Failure.failed("화면 보호기 앱을 찾지 못했습니다")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    }

    static var isDarkMode: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// 다크 ↔ 라이트 전환 (System Events AppleScript. 공개 API 가 없다). `runner` 는 테스트가 기록만 하는 가짜로 바꾼다.
    static func toggleDarkMode(runner: FinderAutomation.Runner = FinderAutomation.live) async throws {
        try await AppleScriptRunner.run(
            #"tell application id "com.apple.systemevents" to tell appearance preferences to set dark mode to not dark mode"#,
            controlling: "System Events",
            timeout: darkModeTimeout,
            runner: runner
        )
    }

    // MARK: - 디스크

    struct Volume: Equatable {
        var url: URL
        var name: String
    }

    /// 추출할 볼륨: 설정(`SystemCommandSettings` 의 범위·제외 목록)으로 거른 마운트 (`EjectPolicy`)
    static func ejectableVolumes() -> [Volume] {
        let settings = SystemCommandSettings.shared
        return ejectableVolumes(scope: settings.ejectScope, exclusions: settings.ejectExclusions)
    }

    static func ejectableVolumes(scope: EjectScope, exclusions: [String]) -> [Volume] {
        EjectPolicy.filter(mountedVolumes(), scope: scope, exclusions: exclusions).map { volume in
            Volume(url: URL(fileURLWithPath: volume.path, isDirectory: true), name: volume.name)
        }
    }

    /// 마운트된 볼륨과 그 성질 (숨은 볼륨 제외)
    static func mountedVolumes() -> [MountedVolume] {
        let keys: [URLResourceKey] = [.volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey, .volumeIsRootFileSystemKey, .volumeLocalizedNameKey, .volumeIsLocalKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return MountedVolume(
                path: url.path,
                name: values.volumeLocalizedName ?? url.lastPathComponent,
                isEjectable: values.volumeIsEjectable == true,
                isRemovable: values.volumeIsRemovable == true,
                isInternal: values.volumeIsInternal != false,
                isLocal: values.volumeIsLocal != false,
                isRootFileSystem: values.volumeIsRootFileSystem == true
            )
        }
    }

    static func eject(_ url: URL) throws {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            throw Failure.failed("‘\(url.lastPathComponent)’ 을(를) 추출하지 못했습니다: \(error.localizedDescription)")
        }
    }

    // MARK: - 앱 종료

    struct RunningApp: Equatable {
        var pid: pid_t
        var name: String
        var bundleIdentifier: String?
        var bundlePath: String?
    }

    /// Dock 에 보이는 일반 앱들 (톡톡 자신 제외), 실행 순서
    static func runningApps() -> [RunningApp] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, app.processIdentifier != ownPID, !app.isTerminated else { return nil }
            return RunningApp(
                pid: app.processIdentifier,
                name: app.localizedName ?? app.bundleURL?.deletingPathExtension().lastPathComponent ?? "앱",
                bundleIdentifier: app.bundleIdentifier,
                bundlePath: app.bundleURL?.path
            )
        }
    }

    static func quit(pid: pid_t, force: Bool) throws {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            throw Failure.failed("이미 종료된 앱입니다")
        }
        let accepted = force ? app.forceTerminate() : app.terminate()
        if !accepted {
            throw Failure.failed("‘\(app.localizedName ?? "앱")’ 이(가) 종료 요청을 받지 않았습니다. ⌘↩ 로 강제 종료할 수 있습니다")
        }
    }

    static func hide(pid: pid_t) throws {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
            throw Failure.failed("이미 종료된 앱입니다")
        }
        if !app.hide() {
            throw Failure.failed("‘\(app.localizedName ?? "앱")’ 을(를) 가리지 못했습니다")
        }
    }

    /// `pid` 앱을 앞으로 가져오고 나머지 일반 앱(톡톡 제외)을 가린다
    static func hideOthers(keeping pid: pid_t) throws {
        guard let keep = NSRunningApplication(processIdentifier: pid), !keep.isTerminated else {
            throw Failure.failed("이미 종료된 앱입니다")
        }
        keep.activate()
        for app in runningApps() where app.pid != pid {
            NSRunningApplication(processIdentifier: app.pid)?.hide()
        }
    }

    /// 모든 일반 앱 종료 (Finder 는 계속 떠 있어야 하므로 뺀다). 종료 요청을 보낸 앱 수.
    @discardableResult
    static func quitAllApps() -> Int {
        var count = 0
        for app in runningApps() where app.bundleIdentifier != "com.apple.finder" {
            if NSRunningApplication(processIdentifier: app.pid)?.terminate() == true { count += 1 }
        }
        return count
    }

    // MARK: - 내부

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        do {
            try process.run()
        } catch {
            throw Failure.failed("\(executable) 실행 실패: \(error.localizedDescription)")
        }
    }
}

/// 기본 출력 장치의 볼륨과 음소거 (CoreAudio). 볼륨을 지원하지 않는 장치(일부 HDMI)는 오류.
@MainActor
enum AudioOutput {
    /// 볼륨 키 한 번과 같은 단계 (1/16)
    static let step: Float = 1.0 / 16.0

    static var volume: Float? {
        guard let device = defaultDevice() else { return nil }
        var value = Float32(0)
        var address = volumeAddress
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static var isMuted: Bool? {
        guard let device = defaultDevice() else { return nil }
        var value = UInt32(0)
        var address = muteAddress
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    static func setVolume(_ newValue: Float) throws {
        guard let device = defaultDevice() else { throw SystemControl.Failure.failed("출력 장치를 찾지 못했습니다") }
        var value = Float32(min(max(newValue, 0), 1))
        var address = volumeAddress
        guard AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value) == noErr else {
            throw SystemControl.Failure.failed("이 출력 장치는 볼륨 조절을 지원하지 않습니다")
        }
        // 소리를 키우면 음소거도 푼다 (볼륨 키와 같게)
        if value > 0, isMuted == true { try? setMuted(false) }
    }

    static func setMuted(_ muted: Bool) throws {
        guard let device = defaultDevice() else { throw SystemControl.Failure.failed("출력 장치를 찾지 못했습니다") }
        var value = UInt32(muted ? 1 : 0)
        var address = muteAddress
        guard AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr else {
            throw SystemControl.Failure.failed("이 출력 장치는 음소거를 지원하지 않습니다")
        }
    }

    /// "볼륨 50%" / "음소거" / "볼륨 정보 없음"
    static var statusText: String {
        if isMuted == true { return "지금 음소거" }
        guard let volume else { return "볼륨 정보 없음" }
        return "지금 볼륨 \(Int((volume * 100).rounded()))%"
    }

    private static var volumeAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static var muteAddress = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyMute,
        mScope: kAudioDevicePropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain
    )

    private static func defaultDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }
}

/// 합성 키 입력 (CGEvent, 손쉬운 사용 권한 필요). 스니펫 붙여넣기(⌘V)와 화면 잠금(⌃⌘Q)에 쓴다.
enum Keystroke {
    static let keyV: CGKeyCode = 9
    static let keyQ: CGKeyCode = 12

    /// `after` 만큼 기다렸다가 키를 한 번 눌렀다 뗀다. 런처 패널이 닫힌 뒤 앞 앱이 받도록 지연을 둔다.
    @MainActor
    static func post(keyCode: CGKeyCode, flags: CGEventFlags, after delay: Duration) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            let source = CGEventSource(stateID: .combinedSessionState)
            let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
            down?.flags = flags
            up?.flags = flags
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
        }
    }
}

/// 다른 앱(Finder·System Events·터미널 앱)을 제어하는 AppleScript (휴지통 비우기, 다크 모드, `>` 터미널 명령).
/// NSAppleScript 는 메인 스레드 전용이라 메인 스레드에서 동기로 돌면 대상 앱이 늦게 답하거나 자동화 권한 창이 떠 있는 동안 톡톡 전체가 멈춘다.
/// 그래서 Finder 선택 읽기처럼 `/usr/bin/osascript` 를 따로 띄우고(`FinderAutomation.runOsascript`) 제한 시간이 지나면 프로세스를 끝낸다 (leftovers-7).
/// 권한은 처음 쓸 때 시스템이 톡톡 이름으로 묻는다 (osascript 의 책임 프로세스가 톡톡). 결과 해석(`FinderAutomation.interpret`: 시간 초과,
/// -1743·-1744 권한 없음, 오류 문구)과 안내 문구(`failureMessage`)는 순수 함수이고, 실행(`runner`)은 테스트가 가짜로 바꾼다.
enum AppleScriptRunner {
    /// 기본 제한 시간 (터미널 앱에 명령 넘기기)
    static let defaultTimeout: TimeInterval = 30

    /// `controlling`: 오류 문구에 쓸 대상 앱 이름 (예: "Finder")
    static func run(
        _ source: String, controlling appName: String, timeout: TimeInterval = defaultTimeout,
        runner: FinderAutomation.Runner = FinderAutomation.live
    ) async throws {
        let outcome = FinderAutomation.interpret(await runner(source, timeout))
        if let message = failureMessage(for: outcome, appName: appName, timeout: timeout) {
            throw SystemControl.Failure.failed(message)
        }
    }

    /// 결과 → 보일 오류 문구 (성공이면 nil)
    static func failureMessage(for outcome: FinderAutomation.Outcome, appName: String, timeout: TimeInterval) -> String? {
        switch outcome {
        case .output:
            return nil
        case .notAuthorized:
            return "자동화 권한이 필요합니다: 시스템 설정 > 개인정보 보호 및 보안 > 자동화 에서 톡톡이 \(appName) 을(를) 제어하도록 허용하세요"
        case .timedOut:
            return "\(appName) 이(가) \(Int(timeout))초 안에 답하지 않았습니다. 처음 쓰는 것이면 권한 창에서 허용한 뒤 다시 실행하세요"
        case .failed(let message):
            return "\(appName) 실행 실패: \(message)"
        }
    }
}

/// 사용자가 적은 AppleScript(터미널 사용자 스크립트)를 `/usr/bin/osascript` 프로세스로 실행한다.
/// 메인 스레드를 막지 않고(`WorkflowScriptRunner.launch`), `timeout` 이 지나면 프로세스(와 후손)를 끝낸다. 자동화 권한 오류(-1743·-1744)는
/// 대상 앱 이름 없이 안내한다 (스크립트가 어느 앱에 tell 하는지 톡톡이 정하지 않으므로).
/// 본문은 `ps` 에 보이지 않게 표준 입력으로 넘긴다 (`FinderAutomation.osascriptInvocation`). 환경 변수·작업 폴더는 앱의 것을 그대로 물려준다.
enum UserAppleScriptRunner {
    static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")

    static let permissionMessage = "자동화 권한이 필요합니다: 시스템 설정 > 개인정보 보호 및 보안 > 자동화 에서 톡톡이 스크립트가 다루는 앱(예: Warp)을 제어하도록 허용하세요"

    static func run(_ source: String, timeout: Duration, executable: URL = osascript) async throws {
        let invocation = FinderAutomation.osascriptInvocation(for: source)
        let result = try await WorkflowScriptRunner.launch(
            executable: executable.path,
            arguments: invocation.arguments,
            currentDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            environment: ProcessInfo.processInfo.environment,
            timeout: timeout / .seconds(1),
            standardInput: invocation.standardInput
        )
        // 취소되면 launch 가 프로세스를 끝내고 그때까지의 결과를 돌려준다: 결과를 버리고 취소로 알린다
        try Task.checkCancellation()
        if result.timedOut {
            throw SystemControl.Failure.failed("사용자 스크립트가 \(timeout.components.seconds)초 안에 끝나지 않아 멈췄습니다")
        }
        guard result.exitCode != 0 else { return }
        throw SystemControl.Failure.failed(message(forError: result.stderr, status: result.exitCode))
    }

    /// osascript 오류 출력 → 안내 문구
    static func message(forError stderr: String, status: Int32) -> String {
        if stderr.contains("(-1743)") || stderr.contains("(-1744)") { return permissionMessage }
        let detail = Shell.tail(stderr, lines: 2)
        return detail.isEmpty ? "사용자 스크립트 실행 실패 (종료 코드 \(status))" : "사용자 스크립트 실행 실패: \(detail)"
    }
}

/// 되돌리기 어려운 명령 전에 묻는 확인 창. 앱을 앞으로 가져와 모달로 띄운다 (런처 패널은 그 사이 닫힌다).
@MainActor
enum ConfirmationPrompt {
    struct Cancelled: LocalizedError {
        var errorDescription: String? { "취소했습니다" }
    }

    /// 확인을 누르면 그냥 돌아오고, 취소하면 `Cancelled` 를 던진다.
    /// `defaultIsCancel` 이면 "취소" 가 첫 버튼(↩ 기본)이 된다. 되돌릴 수 없는 명령(휴지통 비우기)이 ↩ 연타로 확정되지 않게 할 때 쓴다.
    static func confirm(title: String, message: String, confirmTitle: String, destructive: Bool = true, defaultIsCancel: Bool = false) throws {
        NSApp.activate()
        let (alert, confirmButton) = makeAlert(
            title: title, message: message, confirmTitle: confirmTitle, destructive: destructive, defaultIsCancel: defaultIsCancel
        )
        // 버튼 하나에 단축키는 하나뿐이라 ↩ 를 가진 취소 버튼은 Esc 를 받지 못한다. 창이 떠 있는 동안 Esc 도 취소로 돌린다.
        var escapeMonitor: Any?
        if defaultIsCancel, let cancelButton = alert.buttons.first(where: { $0 !== confirmButton }) {
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53 else { return event } // kVK_Escape
                cancelButton.performClick(nil)
                return nil
            }
        }
        let response = alert.runModal()
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        // 런처를 부르기 전의 앱으로 포커스를 돌려준다 (톡톡은 창 없는 메뉴 막대 앱이다)
        NSApp.deactivate()
        // NSAlert 의 응답 코드는 버튼 순서(첫 버튼 = alertFirstButtonReturn)를 따른다
        let confirmIndex = alert.buttons.firstIndex(of: confirmButton) ?? 0
        guard response.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + confirmIndex else { throw Cancelled() }
    }

    /// 확인 창 구성 (runModal 없이 테스트할 수 있게 분리). 버튼 순서와 ↩·Esc 가 어느 버튼에 가는지가 여기서 정해진다.
    /// - `defaultIsCancel == false`: [확인(↩), 취소(Esc)]
    /// - `defaultIsCancel == true`: [취소(↩), 확인(단축키 없음, 눌러야만 실행)]
    static func makeAlert(
        title: String,
        message: String,
        confirmTitle: String,
        destructive: Bool = true,
        defaultIsCancel: Bool = false
    ) -> (alert: NSAlert, confirmButton: NSButton) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        let confirmButton: NSButton
        if defaultIsCancel {
            alert.addButton(withTitle: "취소").keyEquivalent = "\r"
            confirmButton = alert.addButton(withTitle: confirmTitle)
            confirmButton.keyEquivalent = ""
        } else {
            confirmButton = alert.addButton(withTitle: confirmTitle)
            confirmButton.keyEquivalent = "\r"
            alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        }
        confirmButton.hasDestructiveAction = destructive
        return (alert, confirmButton)
    }
}
