import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// ↩ 자동 붙여넣기 켬/끔 (clipboard-snippets-ui-6). 붙여넣기(⌘V 합성)는 권한 확인 뒤라 테스트에서는 '복사만' 쪽 동작과 제목만 본다.
@Suite("ClipboardAutoPaste")
@MainActor
struct ClipboardAutoPasteTests {
    let history: ClipboardHistory
    let pasteboard = ClipboardFixture.makePasteboard()

    private let posts = PostCounter()

    @MainActor
    final class PostCounter {
        var count = 0
    }

    init() throws {
        history = ClipboardHistory(settings: ClipboardFixture.makeSettings(), directory: try TestSupport.makeTemporaryDirectory(),
                                   pasteboard: pasteboard, currentSource: { nil })
        // 실제 ⌘V 를 보내지 않게 (권한이 있는 테스트 host 에서도): 붙여넣기 경로는 기록만 한다
        let posts = posts
        history.isTrusted = { true }
        history.postPaste = { posts.count += 1 }
    }

    @Test func settingPersistsAndDefaultsToOn() {
        let defaults = TestSupport.makeDefaults("clipboard-autopaste").defaults
        let settings = ClipboardSettings(defaults: defaults)
        #expect(settings.autoPaste)
        settings.autoPaste = false
        #expect(!ClipboardSettings(defaults: defaults).autoPaste)
    }

    @Test func returnAndCommandReturnSwapWhenAutoPasteIsOff() throws {
        let registry = ActionRegistry()
        registry.registerClipboardActions(history: history)
        let entry = try #require(history.store?.add(ClipboardFixture.textEntry("붙일 글"), at: Date()))
        let item = ClipboardProvider.item(for: entry, now: Date(), homeDirectory: nil)

        #expect(registry.defaultAction(for: item)?.title == "붙여넣기")
        #expect(registry.action(for: item, trigger: .command_)?.title == "클립보드에 복사")

        history.settings.autoPaste = false
        #expect(registry.defaultAction(for: item)?.id == ClipboardPasteAction.actionID, "↩ 에 매인 액션은 그대로")
        #expect(registry.defaultAction(for: item)?.title == "클립보드에 복사")
        #expect(registry.action(for: item, trigger: .command_)?.title == "붙여넣기")
        #expect(registry.actions(for: item).first?.title == "클립보드에 복사", "액션 목록 첫 줄(↩)도 복사만")
    }

    @Test func returnOnlyCopiesWhenAutoPasteIsOff() async throws {
        defer { pasteboard.releaseGlobally() }
        history.settings.autoPaste = false
        let entry = try #require(history.store?.add(ClipboardFixture.textEntry("복사만 할 글"), at: Date()))
        var hidden = false
        history.hideLauncher = { hidden = true }
        let item = ClipboardProvider.item(for: entry, now: Date(), homeDirectory: nil)

        try await ClipboardPasteAction(history: history).perform(item)
        #expect(pasteboard.string(forType: .string) == "복사만 할 글")
        #expect(!hidden, "붙여넣기 경로(런처 먼저 닫기 → ⌘V)를 타지 않는다")
        #expect(posts.count == 0)

        history.settings.autoPaste = true
        try await ClipboardPasteAction(history: history).perform(item)
        #expect(hidden && posts.count == 1, "켜면 런처를 닫고 ⌘V 를 한 번 보낸다")
    }

    @Test func helpTextFollowsTheSetting() {
        #expect(ClipboardSettingsSection.helpText(keywords: ["clip"], hotkey: nil).contains("↩ 붙여넣기, ⌘↩ 복사만"))
        #expect(ClipboardSettingsSection.helpText(keywords: ["clip"], hotkey: nil, autoPaste: false).contains("↩ 복사만, ⌘↩ 붙여넣기"))
    }
}
