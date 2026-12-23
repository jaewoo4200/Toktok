import Foundation
import ToktokCore

/// 사용자 정의 명령 항목의 payload 키
enum CustomCommandPayload {
    /// 명령 UUID 문자열
    static let id = "customCommand"
    /// 키워드 뒤에 친 인자
    static let query = "customCommandQuery"
}

/// SPEC F-55 사용자 정의 명령: 설정에서 만든 `키워드` → 스크립트.
///
/// 계약:
/// - 켜진 명령의 키워드만 등록한다 (설정이 바뀌면 다음 검색부터). 같은 키워드의 명령이 여럿이면 모두 줄로 나온다 (목록 순서).
/// - 줄 하나 = 명령 하나. 부제는 인자와 출력 방식. ↩ 실행 (`RunCustomCommandAction`).
/// - SearchItem.id = "customCommand:<UUID>". kind .command.
@MainActor
final class CustomCommandProvider: SearchProvider, KeywordSearchProvider {
    let id = "customCommands"
    private let settings: IntegrationSettings

    init(settings: IntegrationSettings = .shared) {
        self.settings = settings
    }

    /// 설정 창 경고·키워드 겹침 표시에 쓰는 기능 이름
    static let featureName = "사용자 정의 명령"

    /// 켜진 명령의 키워드 (예약어 등 런처에서 닿지 못하는 것은 빼고)
    var keywords: Set<String> {
        Set(settings.customCommands.filter(\.isEnabled).compactMap { CustomCommand.usableKeyword($0.keyword) })
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword else { return [] }
        let commands = settings.customCommands.filter { $0.isEnabled && CustomCommand.usableKeyword($0.keyword) == keyword }
        return commands.prefix(limit).map { command in
            let argument = query.text.isEmpty ? "인자 없이 실행" : "“\(query.text)” 로 실행"
            return SearchItem(
                id: "customCommand:" + command.id.uuidString,
                title: command.displayTitle,
                subtitle: "\(argument) · \(command.language.displayName) · 출력: \(command.output.displayName)",
                kind: .command,
                icon: .systemSymbol(command.language == .appleScript ? "applescript" : "terminal"),
                payload: [
                    CustomCommandPayload.id: command.id.uuidString,
                    CustomCommandPayload.query: query.text,
                    ActionRegistry.defaultActionPayloadKey: RunCustomCommandAction.actionID,
                ],
                kindPriority: 100
            )
        }
    }
}
