import AppKit
import ToktokCore

/// ↩ (사용자 정의 명령 줄): 스크립트를 돌리고 출력을 설정대로 보낸다 (SPEC F-55)
@MainActor
final class RunCustomCommandAction: ItemAction {
    static let actionID = "customCommand"
    let id = RunCustomCommandAction.actionID
    let title = "명령 실행"
    let symbol = "terminal"
    let shortcutHint: String? = "↩"
    private let settings: IntegrationSettings
    private let executor: CustomCommandExecutor

    init(settings: IntegrationSettings = .shared, executor: CustomCommandExecutor = .shared) {
        self.settings = settings
        self.executor = executor
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[CustomCommandPayload.id] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let raw = item.payload[CustomCommandPayload.id],
              let command = settings.customCommands.first(where: { $0.id.uuidString == raw })
        else { throw ActionError.failed("명령을 찾지 못했습니다 (설정에서 지웠을 수 있습니다)") }
        try await executor.execute(command, query: item.payload[CustomCommandPayload.query] ?? "")
    }
}
