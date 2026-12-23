import AppKit
import ToktokCore

/// ↩ (북마크): 북마크를 읽어 온 브라우저에서 열기. 그 브라우저가 없으면 기본 브라우저.
@MainActor
final class OpenBookmarkAction: ItemAction {
    static let actionID = "openBookmark"
    let id = OpenBookmarkAction.actionID
    let title = "북마크 열기"
    let symbol = "bookmark"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.payload[BookmarkPayload.browser] != nil && OpenURLAction.url(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = OpenURLAction.url(of: item) else { throw ActionError.failed("주소가 없습니다") }
        if let bundleID = item.payload[BookmarkPayload.browser],
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            do {
                try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
                return
            } catch {
                DebugLog.log("open bookmark in \(bundleID) failed: \(error.localizedDescription)")
            }
        }
        if !NSWorkspace.shared.open(url) {
            throw ActionError.failed("열 수 없습니다: \(url.absoluteString)")
        }
    }
}
