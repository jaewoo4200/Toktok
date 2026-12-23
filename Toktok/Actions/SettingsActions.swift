import AppKit
import ToktokCore

/// ↩ (톡톡 설정 항목): 설정 창을 열고 해당 섹션으로 스크롤한다 (SettingsProvider 의 결과).
@MainActor
final class OpenSettingsAction: ItemAction {
    let id = "openSettings"
    let title = "설정 열기"
    let symbol = "gearshape"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .command && item.payload[SettingsProvider.payloadKey] != nil
    }

    func perform(_ item: SearchItem) async throws {
        let section = item.payload[SettingsProvider.payloadKey].flatMap(SettingsSection.init(rawValue:))
        SettingsWindowController.shared.show(section: section)
    }
}
