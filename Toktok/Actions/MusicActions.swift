import AppKit
import ToktokCore

/// ↩ (Music 줄): 재생 제어 또는 곡·앨범·아티스트·재생목록 재생 (SPEC F-15)
@MainActor
final class MusicCommandAction: ItemAction {
    static let actionID = "music"
    let id = MusicCommandAction.actionID
    let title = "실행"
    let symbol = "play.circle"
    let shortcutHint: String? = "↩"
    private let controller: MusicController

    init(controller: MusicController = .shared) {
        self.controller = controller
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[MusicPayload.command].flatMap(MusicCommand.init(payload:)) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let command = item.payload[MusicPayload.command].flatMap(MusicCommand.init(payload:)) else {
            throw ActionError.failed("알 수 없는 Music 명령입니다")
        }
        try await controller.perform(command)
    }
}

/// ↩ (Music 보조 줄): 라이브러리 다시 읽기, Music 열기, 자동화 권한 설정 열기
@MainActor
final class MusicUtilityAction: ItemAction {
    static let actionID = "musicUtility"
    let id = MusicUtilityAction.actionID
    let title = "실행"
    let symbol = "music.note"
    let shortcutHint: String? = "↩"
    private let controller: MusicController

    init(controller: MusicController = .shared) {
        self.controller = controller
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[MusicPayload.utility] != nil
    }

    func perform(_ item: SearchItem) async throws {
        switch item.payload[MusicPayload.utility] {
        case MusicPayload.refresh?:
            controller.invalidateLibrary()
            let library = await controller.loadLibrary(allowLaunch: true, force: true)
            if controller.automationDenied { throw MusicError.automationDenied }
            guard let library, !controller.lastLoadFailed else { throw MusicError.libraryUnreadable }
            LargeTypeController.shared.show("Music 라이브러리 \(library.tracks.count)곡", autoDismiss: .seconds(2))
        case MusicPayload.openApp?:
            controller.environment.openMusicApp()
        case MusicPayload.openAutomation?:
            controller.environment.openAutomationSettings()
        default:
            throw ActionError.failed("알 수 없는 Music 항목입니다")
        }
    }
}
