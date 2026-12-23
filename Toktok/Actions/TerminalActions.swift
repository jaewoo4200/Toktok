import AppKit
import ToktokCore

/// ↩ (`>명령`): 설정한 터미널 앱의 새 창에서 명령 실행 (AppleScript. 처음 한 번 자동화 권한을 묻는다).
/// 사용자 스크립트를 골랐으면 그 스크립트의 `alfred_script(q)` 핸들러를 명령 문자열로 부른다.
@MainActor
final class RunInTerminalAction: ItemAction {
    static let actionID = "runInTerminal"
    let id = RunInTerminalAction.actionID
    let title = "터미널에서 실행"
    let symbol = "terminal"
    let shortcutHint: String? = "↩"

    private let features: FeatureSettings
    private let system: any SystemControlling

    /// 테스트는 가짜 이음매를 넘겨 실제 AppleScript 를 실행하지 않는다
    init(features: FeatureSettings = .shared, system: any SystemControlling = LiveSystemControl.shared) {
        self.features = features
        self.system = system
    }

    /// 사용자 스크립트 제한 시간 (터미널에 명령을 넘기는 데 이보다 오래 걸리면 멈춘 것으로 본다)
    static let customScriptTimeout: Duration = .seconds(30)

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[TerminalPayload.command] != nil
    }

    /// 터미널 앱(처음이면 자동화 권한 창)을 기다리므로 시작할 때 런처를 닫는다
    func closesLauncherBeforeRunning(_ item: SearchItem) -> Bool { true }

    func perform(_ item: SearchItem) async throws {
        guard let command = item.payload[TerminalPayload.command], !command.isEmpty else {
            throw ActionError.failed("실행할 명령이 없습니다")
        }
        let app = features.terminalApp
        if app == .custom {
            let script = features.terminalCustomScript
            guard TerminalScript.definesCustomHandler(script) else {
                throw ActionError.failed("사용자 스크립트에 on alfred_script(q) 핸들러가 없습니다 (설정 > 기능 > 터미널 명령)")
            }
            // 사용자 스크립트는 길이를 알 수 없어 메인 스레드 밖에서, 제한 시간을 두고 실행한다
            try await system.runUserAppleScript(TerminalScript.source(for: command, app: .custom, customScript: script), timeout: Self.customScriptTimeout)
            return
        }
        guard let bundleID = app.bundleIdentifier, system.isInstalled(bundleIdentifier: bundleID) else {
            throw ActionError.failed("\(app.displayName) 이(가) 설치돼 있지 않습니다")
        }
        try await system.runAppleScript(TerminalScript.source(for: command, app: app), controlling: app.displayName)
    }
}

/// ⌥↩ (`>명령`): 명령 복사
@MainActor
final class CopyTerminalCommandAction: ItemAction {
    let id = "copyTerminalCommand"
    let title = "명령 복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = "⌥↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[TerminalPayload.command] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let command = item.payload[TerminalPayload.command] else { throw ActionError.failed("명령이 없습니다") }
        Pasteboard.copy(command)
    }
}
