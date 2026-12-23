import AppKit
import ToktokCore

/// 웹 검색 항목(kind .webSearch)의 payload 키
enum WebSearchPayload {
    static let url = "url"
}

/// ↩ (웹 검색): 기본 브라우저에서 열기
@MainActor
final class OpenURLAction: ItemAction {
    let id = "openURL"
    let title = "브라우저에서 열기"
    let symbol = "safari"
    let shortcutHint: String? = "↩"

    /// 친 주소·URL 기록 항목은 기록까지 남기는 `OpenTypedURLAction` 이 맡는다 (액션 목록에 같은 줄이 두 번 나오지 않게)
    func canHandle(_ item: SearchItem) -> Bool {
        Self.url(of: item) != nil && item.payload[ActionRegistry.defaultActionPayloadKey] != OpenTypedURLAction.actionID
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = Self.url(of: item) else { throw ActionError.failed("URL 이 없습니다") }
        if !NSWorkspace.shared.open(url) {
            throw ActionError.failed("열 수 없습니다: \(url.absoluteString)")
        }
    }

    static func url(of item: SearchItem) -> URL? {
        item.payload[WebSearchPayload.url].flatMap(URL.init(string:))
    }
}

/// ⌥↩ (웹 검색): URL 복사
@MainActor
final class CopyURLAction: ItemAction {
    let id = "copyURL"
    let title = "URL 복사"
    let symbol = "link"
    let shortcutHint: String? = "⌥↩"

    func canHandle(_ item: SearchItem) -> Bool {
        OpenURLAction.url(of: item) != nil
    }

    func holdHint(for item: SearchItem) -> String? {
        OpenURLAction.url(of: item)?.absoluteString
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = OpenURLAction.url(of: item) else { throw ActionError.failed("URL 이 없습니다") }
        Pasteboard.copy(url.absoluteString)
    }
}
