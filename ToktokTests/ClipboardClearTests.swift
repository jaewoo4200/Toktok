import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 런처 `clear` (clipboard-snippets-ui-4): 최근 5분·15분·전체 지우기 줄과 실행. 임시 기록·고정 시각·대화상자 대신 정한 답만 쓴다.
@Suite("ClipboardClear")
@MainActor
struct ClipboardClearTests {
    let history: ClipboardHistory
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(),
            currentSource: { nil }
        )
    }

    var store: ClipboardStore { history.store! }

    /// 1분 전·7분 전·20분 전에 복사한 세 항목
    func fillHistory() {
        store.add(ClipboardFixture.textEntry("20분 전"), at: now.addingTimeInterval(-20 * 60))
        store.add(ClipboardFixture.textEntry("7분 전"), at: now.addingTimeInterval(-7 * 60))
        store.add(ClipboardFixture.textEntry("1분 전"), at: now.addingTimeInterval(-60))
    }

    func provider() -> ClipboardClearProvider {
        ClipboardClearProvider(history: history, now: { [now] in now })
    }

    func search(_ raw: String) async -> [SearchItem] {
        let provider = provider()
        return await provider.search(QueryParser.parse(raw, keywords: provider.keywords), limit: 40)
    }

    @Test func listsThreeRangesWithCounts() async {
        fillHistory()
        let items = await search("clear")
        #expect(items.map(\.id) == ["clipboardClear:5m", "clipboardClear:15m", "clipboardClear:all"])
        #expect(items[0].subtitle == "지난 5분 동안 복사한 1개 · ↩ 바로 지우기 · 되돌릴 수 없습니다")
        #expect(items[1].subtitle == "지난 15분 동안 복사한 2개 · ↩ 바로 지우기 · 되돌릴 수 없습니다")
        #expect(items[2].subtitle?.hasPrefix("기록 3개") == true)
        #expect(items.allSatisfy { $0.subtitle?.contains("되돌릴 수 없습니다") == true })
        #expect(items.allSatisfy { $0.kind != .clipboard }, "클립 항목 액션(붙여넣기·삭제)이 붙지 않는다")
    }

    @Test func emptyHistoryShowsOneGuideLine() async {
        let items = await search("clear")
        #expect(items.map(\.id) == ["clipboardClear:empty"])
    }

    @Test func textAfterKeywordFiltersRanges() async {
        fillHistory()
        #expect(await search("clear 전체").map(\.id) == ["clipboardClear:all"])
        #expect(await search("clear 15").map(\.id) == ["clipboardClear:15m"])
        #expect(await search("clip").isEmpty, "다른 키워드에는 답하지 않는다")
        #expect(await provider().search(QueryParser.parse("clear"), limit: 40).isEmpty, "키워드 모드가 아니면 답하지 않는다")
    }

    @Test func recentRangesDeleteWithoutConfirmation() async throws {
        fillHistory()
        var asked = false
        let action = ClipboardClearRangeAction(history: history, now: { [now] in now }, confirmAll: { _ in asked = true; return true })
        let items = await search("clear")

        try await action.perform(items[0])
        #expect(history.entries.map(\.textPreview) == ["7분 전", "20분 전"])
        try await action.perform(items[1])
        #expect(history.entries.map(\.textPreview) == ["20분 전"])
        #expect(!asked, "최근 N분은 확인 없이 바로 지운다")

        await #expect(throws: ActionError.self, "지울 것이 없으면 안내") { try await action.perform(items[0]) }
        #expect(history.entries.count == 1)
    }

    @Test func clearAllAsksAndCancelKeepsEverything() async throws {
        fillHistory()
        let items = await search("clear 전체")
        let refusing = ClipboardClearRangeAction(history: history, confirmAll: { _ in false })
        await #expect(throws: CancellationError.self) { try await refusing.perform(items[0]) }
        #expect(history.entries.count == 3)

        let accepting = ClipboardClearRangeAction(history: history, confirmAll: { _ in true })
        try await accepting.perform(items[0])
        #expect(history.entries.isEmpty)
    }

    @Test func registryPicksTheRangeActionAsDefault() async {
        fillHistory()
        let registry = ActionRegistry()
        registry.registerClipboardActions(history: history)
        let item = await search("clear")[0]
        #expect(registry.defaultAction(for: item)?.id == ClipboardClearRangeAction.actionID)
        #expect(!registry.actions(for: item).contains { $0.id == ClipboardPasteAction.actionID })
    }

    @Test func clearKeywordsPersistAndNormalize() {
        let defaults = TestSupport.makeDefaults("clipboard-clear").defaults
        let settings = ClipboardSettings(defaults: defaults)
        #expect(settings.clearKeywords == ["clear"])
        settings.setClearKeywords(fromText: "Wipe, open, 지우기")
        #expect(settings.clearKeywords == ["wipe", "지우기"], "open 같은 예약어는 빠진다")
        #expect(ClipboardSettings(defaults: defaults).clearKeywords == ["wipe", "지우기"])
        settings.setClearKeywords(fromText: "  ")
        #expect(settings.clearKeywords == ["clear"], "비우면 기본값")
        #expect(settings.keywords == ClipboardSettings.defaultKeywords, "뷰어 키워드와 따로 저장")
    }

    /// 리뷰 31번: 지우기 키워드가 다른 기능·뷰어 키워드와 겹치면 경고한다 (자기 자신은 빼고)
    @Test func clearKeywordOverlapIsWarned() {
        let others: [(name: String, keywords: Set<String>)] = [("워크플로", ["clear", "todo"]), (AppDelegate.keywordFeatureName(ClipboardClearProvider.providerID), ["clear"])]
        let warnings = ClipboardSettingsSection.clearKeywordWarnings(clearKeywords: ["clear", "wipe"], viewerKeywords: ["clip", "wipe"], others: others)
        #expect(warnings.count == 2)
        #expect(warnings[0].contains("‘clear’ 는 워크플로"))
        #expect(warnings[1].contains("‘wipe’ 는 클립보드 뷰어"))
        #expect(ClipboardSettingsSection.clearKeywordWarnings(clearKeywords: ["clear"], viewerKeywords: ["clip"], others: []).isEmpty)
    }
}
