import AppKit
import ToktokCore

/// 터미널 명령 (Alfred Terminal 대응). 입력이 `>` 로 시작하면 나머지를 터미널(설정에 따라 iTerm 또는 사용자 AppleScript)에서 실행한다.
///
/// 계약:
/// - `>명령` / `> 명령`: 실행 항목 하나 (id "terminal:run", 제목 = 명령). ↩ 실행. 키워드 기호는 설정에서 바꾼다 (QueryParser 규칙 3b: 기호 키워드는 붙여 쓴다).
/// - `>` 만: 사용법 줄.
@MainActor
final class TerminalProvider: KeywordSearchProvider {
    let id = "terminal"
    private let features: FeatureSettings

    init(features: FeatureSettings) {
        self.features = features
    }

    var keywords: Set<String> {
        features.terminalEnabled ? FeatureSettings.keywords(features.terminalPrefix) : []
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard features.terminalEnabled, let keyword = query.keyword, keywords.contains(keyword) else { return [] }
        let app = features.terminalApp
        let appPath = app.bundleIdentifier.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path }
        let icon = appPath.map(IconHint.fileAtPath) ?? .systemSymbol("terminal")
        guard !query.text.isEmpty else {
            let message = "\(keyword) 뒤에 명령을 적으면 \(app.displayName)에서 실행합니다 · 예: \(keyword)ls -la"
            return [SearchItem(
                id: "terminal:usage",
                title: "터미널 명령",
                subtitle: message,
                kind: .command,
                icon: icon,
                payload: HintPayload.payload(message),
                kindPriority: 100
            )]
        }
        return [SearchItem(
            id: "terminal:run",
            title: query.text,
            subtitle: runSubtitle(app: app, installed: appPath != nil),
            kind: .command,
            matchKeys: [query.text],
            icon: icon,
            payload: [
                TerminalPayload.command: query.text,
                ActionRegistry.defaultActionPayloadKey: RunInTerminalAction.actionID,
                LargeTypePayload.text: query.text,
            ],
            kindPriority: 100
        )]
    }
}

extension TerminalProvider {
    /// 실행 줄의 부제: 실행할 곳, 또는 실행할 수 없는 이유
    fileprivate func runSubtitle(app: TerminalApp, installed: Bool) -> String {
        if app == .custom {
            return TerminalScript.definesCustomHandler(features.terminalCustomScript)
                ? "사용자 스크립트로 실행 · ↩"
                : "사용자 스크립트에 on alfred_script(q) 가 없습니다 · 설정 > 기능 > 터미널 명령"
        }
        return installed ? "\(app.displayName)에서 실행 · ↩" : "\(app.displayName) 이(가) 설치돼 있지 않습니다 · 설정 > 기능 에서 터미널 앱을 바꾸세요"
    }
}

/// 터미널 항목의 payload 키
enum TerminalPayload {
    static let command = "terminal.command"
}
