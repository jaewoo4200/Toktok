import AppKit
import ToktokCore

/// 실행 전 확인 창의 내용 (`ConfirmationPrompt.confirm` 에 넘긴다)
struct ConfirmationRequest: Equatable {
    var title: String
    var message: String
    var confirmTitle: String
    /// ↩ 기본 버튼이 취소 (되돌릴 수 없는 명령)
    var defaultIsCancel = false
}

/// ↩ (시스템 명령): 명령 실행. 확인 창은 명령별 설정(`SystemCommandSettings.needsConfirmation`)을 따른다 —
/// 기본은 재시작·종료·로그아웃·휴지통 비우기·모든 앱 종료 (F-11). 휴지통 비우기의 ↩ 기본 버튼은 늘 취소.
@MainActor
final class SystemCommandAction: ItemAction {
    static let actionID = "systemCommand"
    let id = SystemCommandAction.actionID
    let title = "실행"
    let symbol = "gearshape"
    let shortcutHint: String? = "↩"

    private let commandSettings: SystemCommandSettings
    private let system: any SystemControlling
    private let confirmer: @MainActor (ConfirmationRequest) throws -> Void

    /// 테스트는 임시 설정, 가짜 이음매, 가짜 확인(창을 띄우지 않음)을 넘긴다
    init(
        commandSettings: SystemCommandSettings = .shared,
        system: any SystemControlling = LiveSystemControl.shared,
        confirmer: @escaping @MainActor (ConfirmationRequest) throws -> Void = SystemCommandAction.presentConfirmation
    ) {
        self.commandSettings = commandSettings
        self.system = system
        self.confirmer = confirmer
    }

    func canHandle(_ item: SearchItem) -> Bool {
        Self.command(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let command = Self.command(of: item) else { throw ActionError.failed("알 수 없는 명령입니다") }
        if let request = try confirmationRequest(for: command) {
            try confirmer(request)
        }
        switch command {
        case .sleep: try SystemControl.sleep()
        case .sleepDisplays: try SystemControl.sleepDisplays()
        case .lockScreen: try SystemControl.lockScreen()
        case .screenSaver: try SystemControl.startScreenSaver()
        case .restart: try SystemControl.request(.restart)
        case .shutDown: try SystemControl.request(.shutDown)
        case .logOut: try SystemControl.request(.logOut)
        case .showTrash: try system.showTrash()
        case .emptyTrash: try await system.emptyTrash()
        case .ejectAll:
            // 이 액션이 받은 설정의 추출 범위·제외 목록으로 고른다 (실행 시점의 마운트를 다시 읽는다)
            let volumes = EjectPolicy.filter(system.mountedVolumes(), scope: commandSettings.ejectScope, exclusions: commandSettings.ejectExclusions)
                .map { SystemControl.Volume(url: URL(fileURLWithPath: $0.path, isDirectory: true), name: $0.name) }
            guard !volumes.isEmpty else { throw ActionError.failed("추출할 디스크가 없습니다") }
            var failures: [String] = []
            for volume in volumes {
                do { try system.eject(volume.url) } catch { failures.append(volume.name) }
            }
            if !failures.isEmpty { throw ActionError.failed("추출하지 못한 디스크: \(failures.joined(separator: ", "))") }
        case .quitAll: system.quitAllApps()
        case .toggleDarkMode: try await SystemControl.toggleDarkMode()
        case .toggleMute: try AudioOutput.setMuted(!(AudioOutput.isMuted ?? false))
        case .volumeUp: try AudioOutput.setVolume((AudioOutput.volume ?? 0) + AudioOutput.step)
        case .volumeDown: try AudioOutput.setVolume((AudioOutput.volume ?? 0) - AudioOutput.step)
        }
    }

    /// 이 명령을 실행하기 전에 띄울 확인 창. 설정상 확인하지 않는 명령이면 nil.
    func confirmationRequest(for command: SystemCommand) throws -> ConfirmationRequest? {
        guard commandSettings.needsConfirmation(command) else { return nil }
        switch command {
        case .restart:
            return ConfirmationRequest(title: "지금 재시작할까요?", message: "저장하지 않은 작업이 있는 앱은 저장 여부를 묻습니다.", confirmTitle: "재시작")
        case .shutDown:
            return ConfirmationRequest(title: "지금 시스템을 종료할까요?", message: "저장하지 않은 작업이 있는 앱은 저장 여부를 묻습니다.", confirmTitle: "시스템 종료")
        case .logOut:
            return ConfirmationRequest(title: "지금 로그아웃할까요?", message: "열려 있는 앱이 모두 종료됩니다.", confirmTitle: "로그아웃")
        case .emptyTrash:
            let count = system.trashItemCount()
            let detail = count.map { "휴지통의 항목 \($0)개를 영구히 지웁니다." } ?? "휴지통의 항목을 영구히 지웁니다."
            // 되돌릴 수 없으므로 ↩ 기본 버튼은 취소 (↩ 연타로 확정되지 않게)
            return ConfirmationRequest(title: "휴지통을 비울까요?", message: detail + " 이 작업은 되돌릴 수 없습니다.", confirmTitle: "휴지통 비우기", defaultIsCancel: true)
        case .quitAll:
            let names = system.runningApps().filter { $0.bundleIdentifier != "com.apple.finder" }.map(\.name)
            guard !names.isEmpty else { throw ActionError.failed("종료할 앱이 없습니다") }
            return ConfirmationRequest(title: "앱 \(names.count)개를 모두 종료할까요?", message: names.joined(separator: ", "), confirmTitle: "모두 종료")
        default:
            // 사용자가 확인을 켠 그 밖의 명령 (예: 잠자기)
            return ConfirmationRequest(title: "‘\(command.title)’ 을(를) 실행할까요?", message: "설정 > 기능 > 시스템 명령에서 이 확인을 끌 수 있습니다.", confirmTitle: command.title, defaultIsCancel: false)
        }
    }

    static func presentConfirmation(_ request: ConfirmationRequest) throws {
        try ConfirmationPrompt.confirm(title: request.title, message: request.message, confirmTitle: request.confirmTitle, defaultIsCancel: request.defaultIsCancel)
    }

    /// 휴지통 비우기(최대 2분)·다크 모드 전환(System Events)은 다른 앱을 기다리므로 시작할 때 런처를 닫는다
    func closesLauncherBeforeRunning(_ item: SearchItem) -> Bool {
        guard let command = Self.command(of: item) else { return false }
        return command == .emptyTrash || command == .toggleDarkMode
    }

    static func command(of item: SearchItem) -> SystemCommand? {
        item.payload[SystemCommandPayload.command].flatMap(SystemCommand.init(rawValue:))
    }
}

/// `quit`·`forcequit`·`hide` 항목의 pid
@MainActor
private func pid(_ item: SearchItem, _ key: String) throws -> pid_t {
    guard let pid = item.payload[key].flatMap(Int32.init) else { throw ActionError.failed("앱 정보가 없습니다") }
    return pid
}

/// ↩ (`quit` 항목): 앱 종료 요청
@MainActor
final class QuitAppAction: ItemAction {
    static let actionID = "quitApp"
    let id = QuitAppAction.actionID
    let title = "종료"
    let symbol = "xmark.circle"
    let shortcutHint: String? = "↩"
    private let system: any SystemControlling

    init(system: any SystemControlling = LiveSystemControl.shared) {
        self.system = system
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SystemCommandPayload.quitPID] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try system.quit(pid: try pid(item, SystemCommandPayload.quitPID), force: false)
    }
}

/// ⌘↩ (`quit` 항목), ↩ (`forcequit` 항목): 강제 종료
@MainActor
final class ForceQuitAppAction: ItemAction {
    static let actionID = "forceQuitApp"
    let id = ForceQuitAppAction.actionID
    let title = "강제 종료"
    let symbol = "xmark.octagon"
    let shortcutHint: String? = "⌘↩"
    private let system: any SystemControlling

    init(system: any SystemControlling = LiveSystemControl.shared) {
        self.system = system
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SystemCommandPayload.quitPID] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try system.quit(pid: try pid(item, SystemCommandPayload.quitPID), force: true)
    }
}

/// ↩ (`hide` 항목): 앱 가리기
@MainActor
final class HideAppAction: ItemAction {
    static let actionID = "hideApp"
    let id = HideAppAction.actionID
    let title = "가리기"
    let symbol = "eye.slash"
    let shortcutHint: String? = "↩"
    private let system: any SystemControlling

    init(system: any SystemControlling = LiveSystemControl.shared) {
        self.system = system
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SystemCommandPayload.hidePID] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try system.hide(pid: try pid(item, SystemCommandPayload.hidePID))
    }
}

/// ⌥↩ (`hide` 항목): 이 앱을 앞으로 가져오고 다른 앱을 모두 가리기
@MainActor
final class HideOtherAppsAction: ItemAction {
    let id = "hideOtherApps"
    let title = "이 앱만 남기고 모두 가리기"
    let symbol = "rectangle.on.rectangle.slash"
    let shortcutHint: String? = "⌥↩"
    private let system: any SystemControlling

    init(system: any SystemControlling = LiveSystemControl.shared) {
        self.system = system
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SystemCommandPayload.hidePID] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try system.hideOthers(keeping: try pid(item, SystemCommandPayload.hidePID))
    }
}

/// ↩ (볼륨 항목): 디스크 추출
@MainActor
final class EjectVolumeAction: ItemAction {
    static let actionID = "ejectVolume"
    let id = EjectVolumeAction.actionID
    let title = "추출"
    let symbol = "eject"
    let shortcutHint: String? = "↩"
    private let system: any SystemControlling

    init(system: any SystemControlling = LiveSystemControl.shared) {
        self.system = system
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SystemCommandPayload.ejectPath] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let path = item.payload[SystemCommandPayload.ejectPath] else { throw ActionError.noPath }
        try system.eject(URL(fileURLWithPath: path))
    }
}

/// ↩ (`vol 50`): 볼륨을 그 값으로
@MainActor
final class SetVolumeAction: ItemAction {
    static let actionID = "setVolume"
    let id = SetVolumeAction.actionID
    let title = "볼륨 설정"
    let symbol = "speaker.wave.2"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[SystemCommandPayload.volumeLevel] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let level = item.payload[SystemCommandPayload.volumeLevel].flatMap(Int.init) else { throw ActionError.failed("볼륨 값이 없습니다") }
        if level == 0 {
            try AudioOutput.setMuted(true)
        } else {
            try AudioOutput.setVolume(Float(level) / 100)
        }
    }
}
