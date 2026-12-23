import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 클립보드 기록 붙여넣기(⌘V 합성으로 끝나는 길, tests-12): `ClipboardHistory.paste(entryID:plainText:)` 와 그 길로 가는 액션들.
/// 임시 폴더의 기록과 이름 붙은 보드를 쓰고, 런처 닫기와 ⌘V 는 순서를 기록하는 클로저로 바꾼다 (실제 키 입력·일반 보드에 닿지 않는다).
@Suite("ClipboardPaste")
@MainActor
final class ClipboardPasteTests {
    /// 런처 닫기·⌘V 가 불린 순서와 그때 보드의 글자 (`hideLauncher` 는 액터 표시가 없는 클로저라 이 기록도 액터에 묶지 않는다)
    final class PasteEventLog {
        private(set) var events: [String] = []

        func append(_ event: String) {
            events.append(event)
        }
    }

    private let directory: URL
    private let pasteboard: NSPasteboard
    private let history: ClipboardHistory
    private let log: PasteEventLog

    init() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        let pasteboard = ClipboardFixture.makePasteboard()
        let log = PasteEventLog()
        let history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(), directory: directory, pasteboard: pasteboard, currentSource: { nil }
        )
        // 실제 런처·⌘V 대신 순서만 남긴다 (권한이 있는 테스트 host 에서도 키를 보내지 않게)
        history.hideLauncher = { log.append("hide:" + (pasteboard.string(forType: .string) ?? "")) }
        history.postPaste = { log.append("⌘V:" + (pasteboard.string(forType: .string) ?? "")) }
        self.directory = directory
        self.pasteboard = pasteboard
        self.log = log
        self.history = history
    }

    deinit {
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
    }

    private func addText(_ text: String, rich: Bool = false) throws -> ClipboardEntry {
        let newEntry = ClipboardFixture.textEntry(text, rtf: rich ? ClipboardFixture.rtf(text) : nil)
        return try #require(history.store?.add(newEntry, at: Date()))
    }

    private func item(for entry: ClipboardEntry) -> SearchItem {
        ClipboardProvider.item(for: entry, now: Date(), homeDirectory: nil)
    }

    // MARK: - ClipboardHistory.paste

    @Test func pasteWithoutAccessibilityOnlyCopiesAndExplains() async throws {
        history.isTrusted = { false }
        let entry = try addText("권한 없이 붙일 글")
        let history = self.history

        let error = await #expect(throws: ActionError.self) {
            try await history.paste(entryID: entry.id, plainText: false)
        }

        #expect(error?.localizedDescription.contains("손쉬운 사용 권한") == true, "왜 붙여넣지 못했는지 알린다")
        #expect(error?.localizedDescription.contains("복사만") == true)
        #expect(pasteboard.string(forType: .string) == "권한 없이 붙일 글", "보드에는 쓴다 (⌘V 는 사용자가)")
        #expect(log.events.isEmpty, "런처를 닫지도, ⌘V 를 보내지도 않는다")
    }

    @Test func trustedPasteWritesThenHidesLauncherThenPostsCommandV() async throws {
        history.isTrusted = { true }
        let entry = try addText("붙일 글")

        try await history.paste(entryID: entry.id, plainText: false)

        #expect(log.events == ["hide:붙일 글", "⌘V:붙일 글"], "보드에 쓴 뒤 런처를 먼저 닫고 그다음 ⌘V 를 한 번")
    }

    @Test func pasteOfMissingEntryThrowsBeforeHidingOrPasting() async {
        history.isTrusted = { true }
        let history = self.history

        await #expect(throws: ClipboardHistory.WriteError.self) {
            try await history.paste(entryID: "없는 항목", plainText: false)
        }

        #expect(log.events.isEmpty)
    }

    // MARK: - 액션 → paste

    @Test func pasteActionKeepsFormattingAndPlainActionDropsIt() async throws {
        history.isTrusted = { true }
        let entry = try addText("굵은 글", rich: true)

        try await ClipboardPasteAction(history: history).perform(item(for: entry))
        #expect(log.events == ["hide:굵은 글", "⌘V:굵은 글"], "↩ 는 붙여넣기 길로 간다")
        #expect(pasteboard.data(forType: .rtf) != nil, "↩ 는 서식을 함께 붙인다")

        try await ClipboardPastePlainAction(history: history).perform(item(for: entry))
        #expect(log.events == ["hide:굵은 글", "⌘V:굵은 글", "hide:굵은 글", "⌘V:굵은 글"], "⌥↩ 도 붙여넣기 길로 간다")
        #expect(pasteboard.data(forType: .rtf) == nil, "⌥↩ 는 서식 없이")
    }

    @Test func pasteActionsSurfaceTheNoticeWithoutAccessibility() async throws {
        history.isTrusted = { false }
        let entry = try addText("권한 없음")
        let row = item(for: entry)
        let paste = ClipboardPasteAction(history: history)
        let plain = ClipboardPastePlainAction(history: history)

        await #expect(throws: ActionError.self) { try await paste.perform(row) }
        await #expect(throws: ActionError.self) { try await plain.perform(row) }

        #expect(pasteboard.string(forType: .string) == "권한 없음")
        #expect(log.events.isEmpty)
    }

    @Test func commandReturnPastesOnlyWhileAutoPasteIsOff() async throws {
        history.isTrusted = { true }
        let entry = try addText("⌘↩ 글")
        let copy = ClipboardCopyAction(history: history)

        try await copy.perform(item(for: entry))
        #expect(pasteboard.string(forType: .string) == "⌘↩ 글")
        #expect(log.events.isEmpty, "자동 붙여넣기가 켜져 있으면 ⌘↩ 는 복사만")

        history.settings.autoPaste = false
        try await copy.perform(item(for: entry))
        #expect(log.events == ["hide:⌘↩ 글", "⌘V:⌘↩ 글"], "끄면 ⌘↩ 가 붙여넣기 길로 간다")
    }
}
