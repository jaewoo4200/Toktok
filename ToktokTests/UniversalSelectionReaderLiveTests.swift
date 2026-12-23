import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// Universal Actions 의 실제 선택 읽기(`UniversalSelectionReader.live`)가 핫키에 맞춰 ⌘C 대체를 끄고 켜는지.
/// 핫키와 선택 글자 캡처는 가짜로 넘기고 `selectedText` 만 부른다 (실제 ⌘C·손쉬운 사용 API·Finder 자동화에 닿지 않는다).
@Suite("UniversalSelectionReader live")
@MainActor
struct UniversalSelectionReaderLiveTests {
    /// 캡처가 받은 '⌘C 대체 허락' 값을 차례로 남긴다
    @MainActor
    final class CaptureRecorder {
        private(set) var allowsCopyFallback: [Bool] = []

        func record(_ allows: Bool) -> String? {
            allowsCopyFallback.append(allows)
            return "고른 글"
        }
    }

    /// 테스트가 바꾸는 Universal Actions 핫키
    @MainActor
    final class HotkeyBox {
        var combo: HotkeyCombo?

        init(_ combo: HotkeyCombo?) {
            self.combo = combo
        }
    }

    /// ⌘C (kVK_ANSI_C 8)
    private let commandC = HotkeyCombo(keyCode: 8, modifiers: .command)

    private func makeReader(_ box: HotkeyBox, _ recorder: CaptureRecorder) -> UniversalSelectionReader {
        UniversalSelectionReader.makeLive(hotkey: { box.combo }, captureSelectedText: { allows in recorder.record(allows) })
    }

    @Test func commandCHotkeyDisallowsCopyFallback() {
        #expect(!UniversalSelectionReader.allowsCopyFallback(for: commandC), "⌘C 핫키는 ⌘C 를 합성하지 않는다")
    }

    @Test func otherHotkeysAllowCopyFallback() {
        #expect(UniversalSelectionReader.allowsCopyFallback(for: UniversalActionsSettings.defaultHotkey), "기본 ⌥⌘\\ 는 ⌘C 로 받아도 된다")
        #expect(UniversalSelectionReader.allowsCopyFallback(for: HotkeyCombo(keyCode: 8, modifiers: [.command, .option])), "⌥⌘C 는 ⌘C 와 다르다")
        #expect(UniversalSelectionReader.allowsCopyFallback(for: nil), "핫키가 꺼져 있으면 막을 이유가 없다")
    }

    @Test func liveReaderPassesNoCopyFallbackForCommandCHotkey() async {
        let recorder = CaptureRecorder()
        let reader = makeReader(HotkeyBox(commandC), recorder)

        let text = await reader.selectedText()

        #expect(text == "고른 글")
        #expect(recorder.allowsCopyFallback == [false])
    }

    @Test func liveReaderAllowsCopyFallbackForOtherHotkey() async {
        let recorder = CaptureRecorder()
        let reader = makeReader(HotkeyBox(UniversalActionsSettings.defaultHotkey), recorder)

        _ = await reader.selectedText()

        #expect(recorder.allowsCopyFallback == [true])
    }

    @Test func liveReaderReadsHotkeyAtEachPress() async {
        // 설정 창에서 핫키를 ⌘C 로 바꾸면 다음 눌림부터 ⌘C 대체를 끈다 (읽기를 만들 때 한 번만 읽지 않는다)
        let box = HotkeyBox(UniversalActionsSettings.defaultHotkey)
        let recorder = CaptureRecorder()
        let reader = makeReader(box, recorder)

        _ = await reader.selectedText()
        box.combo = commandC
        _ = await reader.selectedText()
        box.combo = nil
        _ = await reader.selectedText()

        #expect(recorder.allowsCopyFallback == [true, false, true])
    }
}
