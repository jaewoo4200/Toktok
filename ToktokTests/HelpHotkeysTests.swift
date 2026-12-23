import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// `?hotkeys` 목록 (`HelpProvider.liveHotkeys` 의 줄 만들기). 설정 싱글턴을 읽지 않고 `hotkeyRows` 에 값을 직접 넣는다.
@Suite("도움말 ?hotkeys 목록")
@MainActor
struct HelpHotkeysTests {
    /// ⌥⌘V
    private let viewer = HotkeyCombo(keyCode: 9, modifiers: [.command, .option])
    /// ⌃⌘A
    private let universal = HotkeyCombo(keyCode: 0, modifiers: [.command, .control])

    private func rows(viewer: HotkeyCombo?, universal: HotkeyCombo?) -> [HelpHotkey] {
        HelpProvider.hotkeyRows(trigger: .option, clipboardViewer: viewer, universalActions: universal, workflowEntries: [])
    }

    @Test func listsClipboardViewerAndUniversalActionsHotkeys() throws {
        let list = rows(viewer: viewer, universal: universal)
        #expect(list.first == HelpHotkey(keys: "⌥ 더블 탭", title: "런처 열기·닫기", section: .trigger))
        let clipboard = try #require(list.first { $0.title == "클립보드 기록 열기" })
        #expect(clipboard.keys == viewer.displayString())
        #expect(clipboard.section == .clipboard)
        let actions = try #require(list.first { $0.title == "Finder 에서 고른 파일·고른 글자의 액션 목록" })
        #expect(actions.keys == universal.displayString())
        #expect(actions.section == .trigger)
        // 전역 핫키(호출·뷰어·선택 액션)가 먼저, 그 뒤에 런처 안의 키 (워크플로 핫키가 없으면 런처 안의 키로 끝난다)
        let firstLauncherKey = try #require(list.firstIndex(of: HelpProvider.launcherKeys[0]))
        let clipboardIndex = try #require(list.firstIndex(of: clipboard))
        let actionsIndex = try #require(list.firstIndex(of: actions))
        #expect(clipboardIndex < firstLauncherKey && actionsIndex < firstLauncherKey)
        #expect(Array(list.suffix(HelpProvider.launcherKeys.count)) == HelpProvider.launcherKeys)
    }

    @Test func unsetHotkeysHaveNoLine() {
        let list = rows(viewer: nil, universal: nil)
        #expect(!list.contains { $0.title == "클립보드 기록 열기" })
        #expect(!list.contains { $0.title.hasPrefix("Finder 에서 고른 파일") })
        #expect(list.first == HelpHotkey(keys: "⌥ 더블 탭", title: "런처 열기·닫기", section: .trigger))
        #expect(Array(list.suffix(HelpProvider.launcherKeys.count)) == HelpProvider.launcherKeys)
    }

    @Test func triggerModifierFollowsTheSetting() {
        let list = HelpProvider.hotkeyRows(trigger: .command, clipboardViewer: nil, universalActions: nil, workflowEntries: [])
        #expect(list.first?.keys == "⌘ 더블 탭")
    }

    @Test func hotkeysTopicShowsTheLinesAndOpensTheirSections() async throws {
        let list = rows(viewer: viewer, universal: universal)
        let provider = HelpProvider(keywordOwners: { [] }, hotkeys: { list })
        let items = await provider.search(QueryParser.parse("?hotkeys", keywords: provider.keywords), limit: 100)
        let clipboard = try #require(items.first { $0.title == "\(viewer.displayString())  클립보드 기록 열기" })
        #expect(clipboard.payload[SettingsProvider.payloadKey] == SettingsSection.clipboard.rawValue)
        let actions = try #require(items.first { $0.title == "\(universal.displayString())  Finder 에서 고른 파일·고른 글자의 액션 목록" })
        #expect(actions.payload[SettingsProvider.payloadKey] == SettingsSection.trigger.rawValue)
        #expect(items.count == list.count)
    }
}
