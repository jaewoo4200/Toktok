import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 자동 확장을 수행하는 대신 호출만 기록하는 가짜. `holds` 면 `finish()` 까지 끝나지 않는다 (확장 중 입력 무시 확인용).
@MainActor
final class FakeSnippetExpander: SnippetExpansionPerforming {
    struct Call: Equatable {
        var text: String
        var deleting: Int
        var restoresClipboard: Bool
    }

    private(set) var calls: [Call] = []
    /// 받은 요청 그대로 (서식·← 수·키 이벤트 지연까지 볼 때)
    private(set) var requests: [SnippetExpansionRequest] = []
    var holds = false
    /// false 면 권한이 없어 수행하지 못한 것처럼 돌려준다 (소리를 내지 않아야 한다)
    var performs = true
    private var waiting: CheckedContinuation<Void, Never>?
    /// `finish()` 가 `expand` 의 대기보다 먼저 불린 경우를 기억한다 (확장 Task 가 아직 시작 전일 수 있다 — 깨우기 유실 방지)
    private var releasedEarly = false

    func expand(_ request: SnippetExpansionRequest) async -> Bool {
        requests.append(request)
        calls.append(Call(text: request.text, deleting: request.deleting, restoresClipboard: request.restoresClipboard))
        guard performs else { return false }
        if holds {
            if releasedEarly {
                releasedEarly = false
            } else {
                await withCheckedContinuation { waiting = $0 }
            }
        }
        return true
    }

    func finish() {
        if let waiting {
            waiting.resume()
            self.waiting = nil
        } else {
            releasedEarly = true
        }
    }
}

/// SnippetExpansionMonitor: 키 입력 판정, 보안 입력·제외 앱·합성 이벤트 무시, 설정 추적. 전역 모니터는 설치하지 않고 `process` 를 직접 부른다.
@Suite("SnippetExpansionMonitor")
@MainActor
final class SnippetExpansionMonitorTests {
    private let directory: URL
    private let suiteName: String
    private let features: FeatureSettings
    private let settings: SnippetSettings
    private let store: SnippetStore
    private let performer = FakeSnippetExpander()
    private let monitor: SnippetExpansionMonitor

    private let editor = "com.apple.TextEdit"
    /// 보류한 일치를 확정하기까지의 대기 (테스트용으로 짧게)
    private static let flushDelay: Duration = .milliseconds(150)

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        let suite = TestSupport.makeDefaults("snippets")
        suiteName = suite.suiteName
        features = FeatureSettings(defaults: suite.defaults)
        settings = SnippetSettings(defaults: suite.defaults)
        store = SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
        store.snippets = [
            Snippet(id: "addr", keyword: "addr", name: "주소", text: "서울특별시 강남구"),
            Snippet(id: "sig", keyword: " sig ", name: "서명", text: "-- 톡톡"),
        ]
        features.snippetAutoExpandEnabled = true
        let sounds = SoundRecorder()
        soundRecorder = sounds
        monitor = SnippetExpansionMonitor(
            features: features, store: store, performer: performer, installsEventMonitors: false,
            inputSourceIsASCIICapable: { true }, isSecureInputEnabled: { false }, clipboardText: { nil },
            pendingFlushDelay: Self.flushDelay,
            settings: settings, clipboardHistory: .empty, playSound: { sounds.names.append($0) }
        )
        monitor.start()
    }

    /// init 안에서 self 를 잡지 않고 소리를 기록한다
    private final class SoundRecorder {
        var names: [String] = []
    }

    private let soundRecorder: SoundRecorder

    deinit {
        try? FileManager.default.removeItem(at: directory)
        TestSupport.removePreferencesFile(forSuite: suiteName)
    }

    /// 글자를 하나씩 넣는다. 마지막으로 돌아온 일치를 돌려준다.
    @discardableResult
    private func type(_ text: String, in app: String? = nil, secure: Bool = false, ascii: Bool = true) -> SnippetTriggerMatch? {
        var result: SnippetTriggerMatch?
        for character in text {
            if let match = monitor.process(
                characters: String(character), keyCode: 0, modifiers: [],
                isSecureInput: secure, frontmostBundleID: app ?? editor, isSynthesized: false,
                isASCIIInputSource: ascii
            ) {
                result = match
            }
        }
        return result
    }

    private func press(keyCode: Int, modifiers: NSEvent.ModifierFlags = [], characters: String? = nil) -> SnippetTriggerMatch? {
        monitor.process(characters: characters, keyCode: UInt16(keyCode), modifiers: modifiers, isSecureInput: false, frontmostBundleID: editor, isSynthesized: false)
    }

    // MARK: - 확장

    @Test func typingPrefixedKeywordExpandsSnippet() async {
        #expect(monitor.isMonitoring)
        #expect(monitor.triggerCount == 2)
        #expect(type("hello ;add") == nil)
        let match = type("r")
        #expect(match?.snippetID == "addr")
        #expect(match?.typedLength == 5)
        await TestSupport.waitUntil("확장 호출") { self.performer.calls.count == 1 }
        #expect(performer.calls == [FakeSnippetExpander.Call(text: "서울특별시 강남구", deleting: 5, restoresClipboard: true)])
        await TestSupport.waitUntil("확장 종료") { !self.monitor.isExpanding }
    }

    @Test func keywordWhitespaceIsTrimmedAndClipboardRestoreFollowsSetting() async {
        features.snippetRestoresClipboard = false
        #expect(type(";sig")?.snippetID == "sig")
        await TestSupport.waitUntil("확장 호출") { self.performer.calls.count == 1 }
        #expect(performer.calls.first == FakeSnippetExpander.Call(text: "-- 톡톡", deleting: 4, restoresClipboard: false))
    }

    @Test func inputDuringExpansionAndSynthesizedEventsAreIgnored() async {
        performer.holds = true
        #expect(type(";addr") != nil)
        #expect(monitor.isExpanding)
        // 확장 중에는 새 입력을 무시한다 (합성한 ⌫·⌘V 가 모니터로 되돌아오는 동안)
        #expect(type(";sig") == nil)
        // 표식이 붙은 합성 이벤트는 언제나 무시
        performer.finish()
        await TestSupport.waitUntil("확장 종료") { !self.monitor.isExpanding }
        #expect(monitor.process(characters: ";", keyCode: 0, modifiers: [], isSecureInput: false, frontmostBundleID: editor, isSynthesized: true) == nil)
        #expect(type("sig") == nil, "합성 ';' 는 버퍼에 들어가지 않았다")
        #expect(type(";sig")?.snippetID == "sig")
    }

    // MARK: - 보안 입력 · 제외 앱

    @Test func secureInputClearsBufferAndRecordsNothing() {
        #expect(type(";add") == nil)
        #expect(type("r", secure: true) == nil, "보안 입력 중에는 판정하지 않는다")
        #expect(type("r") == nil, "보안 입력이 버퍼를 비웠으므로 'r' 만으로는 안 맞는다")
        #expect(type(";addr")?.snippetID == "addr")
    }

    @Test func excludedAppIsIgnored() {
        features.snippetExpansionExcludedApps = ["com.1password.1password"]
        #expect(type(";addr", in: "com.1password.1password") == nil)
        #expect(type(";addr", in: editor)?.snippetID == "addr")
        // 제외 앱에서 친 글자는 버퍼에 남지 않는다
        #expect(type(";add", in: "com.1password.1password") == nil)
        #expect(type("r", in: editor) == nil)
    }

    @Test func defaultExcludedAppsArePasswordManagers() {
        #expect(features.snippetExpansionExcludedApps == ClipboardPolicy.defaultExcludedBundleIDs)
        #expect(type(";addr", in: "com.apple.Passwords") == nil)
    }

    // MARK: - 버퍼 편집

    @Test func backspaceRemovesLastCharacterAndNavigationClearsBuffer() {
        #expect(type(";adx") == nil)
        #expect(press(keyCode: kVK_Delete) == nil)
        #expect(type("dr")?.snippetID == "addr")

        #expect(type(";ad") == nil)
        #expect(press(keyCode: kVK_LeftArrow, characters: "\u{F702}") == nil)
        #expect(type("dr") == nil, "화살표가 버퍼를 비웠다")

        #expect(type(";ad") == nil)
        #expect(press(keyCode: 0, modifiers: .command, characters: "a") == nil)
        #expect(type("dr") == nil, "⌘ 조합이 버퍼를 비웠다")

        #expect(type(";ad") == nil)
        #expect(press(keyCode: 0, modifiers: .shift, characters: "D") == nil)
        #expect(type("r") == nil, "대소문자를 구별한다 (;adDr)")
    }

    @Test func keystrokeMappingFollowsKeyKindAndModifiers() {
        typealias M = SnippetExpansionMonitor
        #expect(M.keystroke(characters: "a", keyCode: 0, modifiers: []) == .characters("a"))
        #expect(M.keystroke(characters: "å", keyCode: 0, modifiers: .option) == .characters("å"), "⌥ 는 글자를 바꿀 뿐 끊지 않는다")
        #expect(M.keystroke(characters: "a", keyCode: 0, modifiers: .command) == .interruption)
        #expect(M.keystroke(characters: "a", keyCode: 0, modifiers: .control) == .interruption)
        #expect(M.keystroke(characters: "\u{7F}", keyCode: UInt16(kVK_Delete), modifiers: []) == .deleteBackward)
        #expect(M.keystroke(characters: "\r", keyCode: UInt16(kVK_Return), modifiers: []) == .interruption)
        #expect(M.keystroke(characters: "\t", keyCode: UInt16(kVK_Tab), modifiers: []) == .interruption)
        #expect(M.keystroke(characters: "\u{1B}", keyCode: UInt16(kVK_Escape), modifiers: []) == .interruption)
        #expect(M.keystroke(characters: "\u{F704}", keyCode: UInt16(kVK_F1), modifiers: []) == .interruption, "기능키")
        #expect(M.keystroke(characters: nil, keyCode: UInt16(kVK_Shift), modifiers: .shift) == nil, "수정키만 누른 것은 무시")
        #expect(M.keystroke(characters: "", keyCode: 0, modifiers: []) == nil)
        #expect(M.keystroke(characters: "한", keyCode: 0, modifiers: []) == .characters("한"))
    }

    // MARK: - 설정 추적

    @Test func settingsChangesAreAppliedWithoutRestart() async {
        features.snippetExpansionPrefix = "!"
        await TestSupport.waitUntil("접두 문자 반영") { self.type("!sig") != nil }
        #expect(type(";addr") == nil, "옛 접두 문자는 더 이상 안 맞는다")

        store.snippets.append(Snippet(id: "new", keyword: "new", name: "새", text: "n"))
        await TestSupport.waitUntil("스니펫 반영") { self.monitor.triggerCount == 3 }
        #expect(type("!new")?.snippetID == "new")

        features.snippetAutoExpandEnabled = false
        await TestSupport.waitUntil("끄기 반영") { !self.monitor.isMonitoring }
        features.snippetAutoExpandEnabled = true
        await TestSupport.waitUntil("켜기 반영") { self.monitor.isMonitoring }

        features.snippetsEnabled = false
        await TestSupport.waitUntil("스니펫 기능 끄기 반영") { !self.monitor.isMonitoring }
    }

    @Test func stopRemovesMonitoring() {
        monitor.stop()
        #expect(!monitor.isMonitoring)
        #expect(!monitor.isRunning)
    }

    // MARK: - 다른 키워드의 앞부분인 키워드 (SNIP-4)

    /// sig 와 sig2 를 둘 다 둔다
    private func addLongerSignature() async {
        store.snippets.append(Snippet(id: "sig2", keyword: "sig2", name: "서명 2", text: "-- 톡톡 2"))
        await TestSupport.waitUntil("스니펫 반영") { self.monitor.triggerCount == 3 }
    }

    /// date 와 그보다 긴 datetime 을 둔다 (`;date` 는 보류된다)
    private func addDateSnippets() async {
        let expected = monitor.triggerCount + 2
        store.snippets.append(contentsOf: [
            Snippet(id: "date", keyword: "date", name: "", text: "D"),
            Snippet(id: "datetime", keyword: "datetime", name: "", text: "DT"),
        ])
        await TestSupport.waitUntil("스니펫 반영") { self.monitor.triggerCount == expected }
    }

    /// 대조 보류 `;date` 의 확장 (다섯 글자를 지우고 "D")
    private let dateCall = FakeSnippetExpander.Call(text: "D", deleting: 5, restoresClipboard: true)

    /// 보류 대기가 지났다는 양성 신호: 지금 거는 대조 보류(`;date`)가 같은 대기(`flushDelay`) 뒤 확정·확장될 때까지 기다린다.
    /// 그보다 먼저 걸린 보류 대기가 남아 있었다면 그 전에 끝났다. `addDateSnippets()` 를 먼저 부른다.
    private func flushControlPending() async {
        let before = performer.calls.count
        #expect(type(";date") == nil, "대조 키워드는 더 긴 datetime 때문에 보류된다")
        #expect(monitor.hasPendingMatch)
        await TestSupport.waitUntil("대조 보류 확정") { self.performer.calls.count == before + 1 }
        await TestSupport.waitUntil("대조 확장 종료") { !self.monitor.isExpanding }
    }

    @Test func longerKeywordSharingPrefixExpandsOnlyLonger() async throws {
        await addLongerSignature()
        #expect(type(";sig") == nil, "sig2 가 있으므로 바로 확장하지 않는다")
        #expect(monitor.hasPendingMatch)
        let match = type("2")
        #expect(match?.snippetID == "sig2")
        await TestSupport.waitUntil("확장 호출") { self.performer.calls.count == 1 }
        await TestSupport.waitUntil("확장 종료") { !self.monitor.isExpanding }
        // sig 의 보류 대기가 남았다면 나중에 거는 대조 보류보다 먼저 끝난다
        await addDateSnippets()
        await flushControlPending()
        #expect(performer.calls == [FakeSnippetExpander.Call(text: "-- 톡톡 2", deleting: 5, restoresClipboard: true), dateCall],
                "sig 는 한 번도 확장되지 않는다 (sig2 뒤에는 나중에 건 대조 date 뿐)")
    }

    @Test func shorterKeywordExpandsWithTrailingCharacterWhenLongerBreaks() async {
        await addLongerSignature()
        #expect(type(";sig") == nil)
        let match = type(" ")
        #expect(match?.snippetID == "sig")
        #expect(match?.trailingText == " ")
        #expect(match?.typedLength == 5)
        await TestSupport.waitUntil("확장 호출") { self.performer.calls.count == 1 }
        #expect(performer.calls == [FakeSnippetExpander.Call(text: "-- 톡톡 ", deleting: 5, restoresClipboard: true)],
                "보류 뒤 친 공백도 지우고 스니펫 뒤에 다시 붙인다")
    }

    @Test func pendingKeywordExpandsAfterPause() async {
        await addLongerSignature()
        #expect(type(";sig") == nil)
        await TestSupport.waitUntil("멈춘 뒤 확장") { self.performer.calls.count == 1 }
        #expect(performer.calls == [FakeSnippetExpander.Call(text: "-- 톡톡", deleting: 4, restoresClipboard: true)])
        #expect(!monitor.hasPendingMatch)
        await TestSupport.waitUntil("확장 종료") { !self.monitor.isExpanding }
    }

    @Test func interruptionOrKeepTypingCancelsPendingFlush() async throws {
        await addLongerSignature()
        await addDateSnippets()
        #expect(monitor.triggerCount == 5)
        #expect(type(";sig") == nil)
        #expect(press(keyCode: kVK_LeftArrow, characters: "\u{F702}") == nil)
        #expect(!monitor.hasPendingMatch, "끊김은 보류를 버린다")
        // 버린 sig 보류의 대기가 남았다면 나중에 거는 대조 보류보다 먼저 끝난다: 대조만 확장됐는지 본다
        await flushControlPending()
        #expect(performer.calls == [dateCall], "끊긴 sig 는 확장되지 않는다")

        // 보류 중에 이어 치면 대기가 다시 시작된다 (긴 키워드의 앞부분인 동안은 확장하지 않는다)
        #expect(type(";date") == nil)
        // 글자 사이 50ms × 4 = 200ms 로 대기(150ms)보다 길지만, 키마다 대기가 다시 시작되므로 date 로 확정되지 않는다.
        // (이 멈춤은 사람이 치는 간격 자체가 시험 대상이라 그대로 둔다. 대기 시간은 테스트가 주입한 flushDelay.)
        for character in "time" {
            try await Task.sleep(for: .milliseconds(50))
            _ = type(String(character))
        }
        await TestSupport.waitUntil("확장 호출") { self.performer.calls.count == 2 }
        #expect(performer.calls.last?.text == "DT")
    }

    // MARK: - 입력기 (SNIP-5)

    @Test func imeInputSourceSuppressesExpansion() async {
        #expect(type(";addr", ascii: false) == nil, "한글 등 입력기 상태에서는 판정하지 않는다")
        #expect(type(";ad", ascii: false) == nil)
        #expect(type("dr") == nil, "입력기 구간이 버퍼를 비워 이어 붙지 않는다")
        // 확장은 일치한 그 자리에서 isExpanding 을 세우고 시작하고, 보류는 hasPendingMatch 로 보인다: 아무것도 시작하지 않았다
        #expect(!monitor.isExpanding)
        #expect(!monitor.hasPendingMatch)
        let match = type(";addr")
        #expect(match?.snippetID == "addr")
        #expect(match?.typedLength == 5)
        // 대조: ASCII 로 친 addr 의 확장이 호출될 때까지 기다린 뒤, 그것 하나뿐인지 본다
        await TestSupport.waitUntil("확장 호출") { self.performer.calls.count == 1 }
        #expect(performer.calls == [FakeSnippetExpander.Call(text: "서울특별시 강남구", deleting: 5, restoresClipboard: true)])
        await TestSupport.waitUntil("확장 종료") { !self.monitor.isExpanding }
    }

    @Test func nonASCIIKeywordIsNotATrigger() async {
        store.snippets.append(contentsOf: [
            Snippet(id: "home", keyword: "주소", name: "", text: "한글 키워드"),
            Snippet(id: "spaced", keyword: "my sig", name: "", text: "가운데 공백"),
            Snippet(id: "mail", keyword: "e-mail2", name: "", text: "a@example.com"),
        ])
        await TestSupport.waitUntil("스니펫 반영") { self.monitor.triggerCount == 3 }
        #expect(monitor.triggerCount == 3, "addr, sig, e-mail2 만 트리거다")
        #expect(type(";주소") == nil)
        #expect(type(";e-mail2")?.snippetID == "mail")
    }

    @Test func currentInputSourceQueryDoesNotCrash() {
        // 실제 값은 사용자 입력 소스에 따른다. 읽기만 하고 바꾸지 않는다.
        _ = SnippetExpansionMonitor.currentInputSourceIsASCIICapable()
    }
}

// MARK: - 키 합성 순서 (SNIP-3)

/// KeystrokeSnippetExpander: 보드를 ⌫ 보다 먼저 쓰고, ⌫·⌘V 를 쉬지 않고 연달아 게시하며, 복원이 유지된다.
/// 실제 키 이벤트는 만들지 않고 `post` 로 기록만 한다 (사용자 세션에 키를 넣지 않는다). 이름 붙은 보드만 쓴다.
@Suite("KeystrokeSnippetExpander", .serialized)
@MainActor
final class KeystrokeSnippetExpanderTests {
    struct Posted: Equatable {
        var keyCode: CGKeyCode
        var flags: CGEventFlags
        /// 게시 순간 보드의 평문
        var board: String?
    }

    private let pasteboard = SnippetClipboardFixture.makePasteboard()
    private let scheduler: ClipboardRestoreScheduler
    private var posted: [Posted] = []
    private var postTimes: [ContinuousClock.Instant] = []
    private var selfWrites: [String?] = []

    init() {
        scheduler = ClipboardRestoreScheduler(pasteboard: pasteboard, delay: .milliseconds(150))
    }

    deinit {
        pasteboard.releaseGlobally()
    }

    private var sleeps: [Duration] = []

    private func makeExpander(trusted: Bool = true) -> KeystrokeSnippetExpander {
        let pasteboard = self.pasteboard
        return KeystrokeSnippetExpander(
            restoreScheduler: scheduler,
            isTrusted: { trusted },
            post: { [weak self] keyCode, flags in
                self?.postTimes.append(.now)
                self?.posted.append(Posted(keyCode: keyCode, flags: flags, board: pasteboard.string(forType: .string)))
            },
            sleep: { [weak self] duration in self?.sleeps.append(duration) },
            onSelfWrite: { [weak self] in self?.selfWrites.append(pasteboard.string(forType: .string)) }
        )
    }

    /// ⌫ n, ⌘V, ← m 순서 (`{cursor}`), 지연이 0 이면 쉬지 않는다
    @Test func cursorLeftArrowsFollowPaste() async throws {
        let request = SnippetExpansionRequest(text: "<b></b>", deleting: 3, leftArrows: 4, restoresClipboard: false)
        #expect(await makeExpander().expand(request))
        let delete = CGKeyCode(kVK_Delete)
        let left = CGKeyCode(kVK_LeftArrow)
        #expect(posted.map(\.keyCode) == [delete, delete, delete, CGKeyCode(kVK_ANSI_V), left, left, left, left])
        #expect(posted.map(\.flags).suffix(4).allSatisfy { $0.isEmpty }, "← 에는 수정키가 없다")
        #expect(sleeps.isEmpty)
    }

    /// 느린 앱용 키 이벤트 지연: ⌫ 묶음과 ⌘V 사이, ← 앞에서 쉰다
    private var order: [String] = []

    @Test func keyEventDelaySleepsBetweenBackspacesAndPaste() async throws {
        let expander = KeystrokeSnippetExpander(
            restoreScheduler: scheduler,
            isTrusted: { true },
            post: { [weak self] keyCode, _ in
                self?.order.append(keyCode == CGKeyCode(kVK_Delete) ? "⌫" : keyCode == CGKeyCode(kVK_ANSI_V) ? "⌘V" : "←")
            },
            sleep: { [weak self] duration in self?.order.append("sleep \(duration)") },
            onSelfWrite: {}
        )
        let request = SnippetExpansionRequest(text: "a{}", deleting: 2, leftArrows: 1, restoresClipboard: false, keyEventDelay: .milliseconds(50))
        #expect(await expander.expand(request))
        let pause = "sleep \(Duration.milliseconds(50))"
        #expect(order == ["⌫", "⌫", pause, "⌘V", pause, "←"])
    }

    @Test func richTextIsWrittenAsRTFAndString() async throws {
        let rtf = try #require(SnippetRichText.rtfData(fromPlainText: "굵게"))
        let request = SnippetExpansionRequest(text: "굵게", richText: rtf, deleting: 1, restoresClipboard: false)
        #expect(await makeExpander().expand(request))
        let types = SnippetClipboardFixture.types(of: pasteboard)
        #expect(types.contains(.rtf) && types.contains(.string))
        #expect(pasteboard.data(forType: .rtf) == rtf)
        #expect(posted.first?.board == "굵게", "첫 ⌫ 때 보드에 이미 내용이 있다")
    }

    @Test func boardIsWrittenBeforeBackspacesAndEventsAreInOrder() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        #expect(await makeExpander().expand(text: "-- 톡톡", deleting: 4, restoresClipboard: false))
        let delete = CGKeyCode(kVK_Delete)
        #expect(posted.first?.board == "-- 톡톡", "첫 ⌫ 때 보드에 이미 내용이 있다")
        #expect(posted.map(\.keyCode) == [delete, delete, delete, delete, CGKeyCode(kVK_ANSI_V)])
        #expect(posted.map(\.flags) == [[], [], [], [], .maskCommand])
        #expect(selfWrites == ["-- 톡톡"], "임시 쓰기 직후 자기 쓰기를 알린다")
        #expect(SnippetClipboardFixture.types(of: pasteboard).contains(SnippetClipboardFixture.transient))
        #expect(SnippetClipboardFixture.types(of: pasteboard).contains(ToktokSelfWrite.type), "다른 톡톡 인스턴스도 알아보는 자기 쓰기 표식")
    }

    @Test func backspacesAndPasteArePostedWithoutPause() async throws {
        #expect(await makeExpander().expand(text: "주소", deleting: 8, restoresClipboard: true))
        let first = try #require(postTimes.first)
        let last = try #require(postTimes.last)
        #expect(postTimes.count == 9)
        #expect(last - first < .milliseconds(5), "⌫ 와 ⌘V 사이에 기다림이 없다")
    }

    @Test func originalClipboardIsRestoredAfterDelay() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        #expect(await makeExpander().expand(text: "-- 톡톡", deleting: 4, restoresClipboard: true))
        #expect(pasteboard.string(forType: .string) == "-- 톡톡")
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "orig" }
        #expect(!SnippetClipboardFixture.types(of: pasteboard).contains(SnippetClipboardFixture.transient), "되돌린 원래 내용은 임시 내용이 아니다")
        #expect(SnippetClipboardFixture.types(of: pasteboard).contains(ToktokSelfWrite.type), "되돌린 보드에도 자기 쓰기 표식")
        #expect(selfWrites == ["-- 톡톡", "orig"], "복원 직후에도 자기 쓰기를 알린다 (클립보드 기록이 새 복사로 세지 않게)")
    }

    @Test func consecutiveExpansionsRestoreTheFirstOriginal() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        let expander = makeExpander()
        #expect(await expander.expand(text: "one", deleting: 3, restoresClipboard: true))
        #expect(await expander.expand(text: "two", deleting: 3, restoresClipboard: true))
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "orig" }
        #expect(selfWrites == ["one", "two", "orig"])
    }

    /// D-snippets-4: 원래 클립보드의 주인이 형식을 늦게 만들어 주는 앱이어도(여기서는 2초) ⌫·⌘V 는 바로 게시된다.
    /// 지연 제공이 의심되는 형식(서식·이미지)은 ⌫ 앞에서 읽지 않고, 평문은 되돌린다.
    @Test func lazilyProvidedClipboardDoesNotDelayBackspaces() async throws {
        let provider = SlowPasteboardDataProvider(delay: 2)
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString("orig", forType: .string)
        try #require(item.setDataProvider(provider, forTypes: [.rtf, .png]))
        pasteboard.writeObjects([item])
        let start = ContinuousClock.now
        #expect(await makeExpander().expand(text: "-- 톡톡", deleting: 5, restoresClipboard: true))
        let paste = try #require(postTimes.last)
        #expect(posted.map(\.keyCode).last == CGKeyCode(kVK_ANSI_V))
        #expect(paste - start < .milliseconds(300), "지연 제공 클립보드가 ⌫·⌘V 를 늦추지 않는다")
        #expect(provider.requests.isEmpty, "지연 제공 형식을 ⌫ 앞에서 읽지 않는다: \(provider.requests)")
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "orig" }
        withExtendedLifetime(provider) {}
    }

    @Test func withoutPermissionNothingIsPostedOrWritten() async throws {
        SnippetClipboardFixture.copy("orig", to: pasteboard)
        #expect(await makeExpander(trusted: false).expand(text: "x", deleting: 2, restoresClipboard: true) == false)
        #expect(posted.isEmpty)
        #expect(pasteboard.string(forType: .string) == "orig")
        #expect(!scheduler.hasPendingRestore)
    }
}

/// 형식을 늦게 만들어 주는 클립보드 주인 (NSPasteboardItemDataProvider). 요청받은 형식을 기록하고 `delay` 초 뒤에 데이터를 준다.
final class SlowPasteboardDataProvider: NSObject, NSPasteboardItemDataProvider {
    let delay: TimeInterval
    private(set) var requests: [String] = []

    init(delay: TimeInterval) {
        self.delay = delay
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        requests.append(type.rawValue)
        Thread.sleep(forTimeInterval: delay)
        item.setData(Data([1, 2, 3]), forType: type)
    }
}
