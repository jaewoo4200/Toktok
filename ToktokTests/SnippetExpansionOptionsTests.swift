import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 자동 확장의 스니펫별 허용·모음 affix·문장 중간 확장·소리·키 이벤트 지연·`{cursor}`·서식·클립보드 기록이 모니터 판정과 요청에 반영되는지.
/// 전역 모니터는 설치하지 않고 `process` 를 직접 부른다. 수행은 가짜(FakeSnippetExpander), 소리는 이름만 기록한다.
@Suite("SnippetExpansionOptions")
@MainActor
final class SnippetExpansionOptionsTests {
    private let directory: URL
    private let defaults = TestSupport.makeDefaults("snippetOptions")
    private let features: FeatureSettings
    private let settings: SnippetSettings
    private let store: SnippetStore
    private let performer = FakeSnippetExpander()
    private let sounds = SoundLog()
    private let monitor: SnippetExpansionMonitor
    private let editor = "com.apple.TextEdit"

    final class SoundLog {
        var names: [String] = []
    }

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        features = FeatureSettings(defaults: defaults.defaults)
        settings = SnippetSettings(defaults: defaults.defaults)
        store = SnippetStore(fileURL: directory.appending(path: "snippets.json", directoryHint: .notDirectory))
        store.snippets = [
            Snippet(id: "addr", keyword: "addr", name: "주소", text: "서울특별시 강남구"),
            Snippet(id: "quiet", keyword: "quiet", name: "조용", text: "확장 안 함", autoExpand: false),
        ]
        features.snippetAutoExpandEnabled = true
        let sounds = self.sounds
        let older = [
            ClipboardEntry(id: "now", kind: .text, copiedAt: Date(), fingerprint: ClipboardFingerprint.text("지금"), textPreview: "지금"),
            ClipboardEntry(id: "prev", kind: .text, copiedAt: Date(), fingerprint: ClipboardFingerprint.text("하나 전"), textPreview: "하나 전"),
        ]
        monitor = SnippetExpansionMonitor(
            features: features, store: store, performer: performer, installsEventMonitors: false,
            inputSourceIsASCIICapable: { true }, isSecureInputEnabled: { false }, clipboardText: { "지금" },
            pendingFlushDelay: .milliseconds(150),
            settings: settings,
            clipboardHistory: SnippetClipboardHistory(entries: { older }, fullText: { id in older.first { $0.id == id }?.textPreview }),
            playSound: { sounds.names.append($0) }
        )
        monitor.start()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
        defaults.cleanup()
    }

    @discardableResult
    private func type(_ text: String) -> SnippetTriggerMatch? {
        var result: SnippetTriggerMatch?
        for character in text {
            if let match = monitor.process(
                characters: String(character), keyCode: 0, modifiers: [],
                isSecureInput: false, frontmostBundleID: editor, isSynthesized: false
            ) {
                result = match
            }
        }
        return result
    }

    /// 확장 한 번을 끝까지 기다린다
    private func waitForExpansion(_ count: Int = 1) async {
        await TestSupport.waitUntil("확장 호출") { self.performer.requests.count == count }
        await TestSupport.waitUntil("확장 종료") { !self.monitor.isExpanding }
    }

    // MARK: - 스니펫별 자동 확장 허용 (ui-12)

    @Test func snippetsWithAutoExpandOffAreNotTriggers() async {
        #expect(monitor.triggerCount == 1, "quiet 는 자동 확장을 끈 스니펫")
        #expect(type(";quiet") == nil)
        store.setAutoExpand(true, ids: ["quiet"])
        await TestSupport.waitUntil("허용 반영") { self.monitor.triggerCount == 2 }
        #expect(type(";quiet")?.snippetID == "quiet")
        store.setAutoExpand(false, ids: ["addr", "quiet"])
        await TestSupport.waitUntil("끄기 반영") { self.monitor.triggerCount == 0 }
        #expect(type(";addr") == nil)
    }

    // MARK: - 모음 affix (ui-13)

    @Test func collectionAffixReplacesTheGlobalPrefix() async {
        let animals = store.addCollection(name: "동물", prefix: "!")
        let tagged = store.addCollection(name: "태그", suffix: "#")
        store.snippets.append(contentsOf: [
            Snippet(id: "owl", keyword: "owl", name: "", text: "🦉", collectionID: animals.id),
            Snippet(id: "todo", keyword: "todo", name: "", text: "할 일", collectionID: tagged.id),
        ])
        await TestSupport.waitUntil("모음 반영") { self.monitor.triggerCount == 3 }
        #expect(type(";owl") == nil, "모음 affix 가 있으면 전역 접두 문자로는 안 된다")
        #expect(type(" !owl")?.snippetID == "owl")
        await waitForExpansion()
        #expect(type(" todo#")?.snippetID == "todo", "접미만 있는 모음은 접두 문자 없이 키워드 + 접미")
        await waitForExpansion(2)
        #expect(performer.requests.map(\.deleting) == [4, 5])

        store.updateCollection(id: animals.id) { $0.prefix = "한" }
        await TestSupport.waitUntil("쓸 수 없는 affix 반영") { self.monitor.triggerCount == 2 }
    }

    // MARK: - 문장 중간 확장 (ui-16)

    @Test func midStringModeIsPassedToTheEngine() async {
        features.snippetExpansionPrefix = ""
        await TestSupport.waitUntil("접두 문자 반영") { self.monitor.expansionPrefix.isEmpty }
        #expect(type("myaddr") == nil, "자동: 접두 문자가 없으면 낱말 시작에서만")
        #expect(type(" addr")?.snippetID == "addr")
        await waitForExpansion()

        settings.midStringMode = .always
        await TestSupport.waitUntil("항상 반영") { self.monitor.midStringMode == .always }
        #expect(type("myaddr")?.snippetID == "addr", "항상: 낱말 중간에서도")
        await waitForExpansion(2)

        features.snippetExpansionPrefix = ";"
        settings.midStringMode = .wordStart
        await TestSupport.waitUntil("낱말 시작 반영") { self.monitor.expansionPrefix == ";" && self.monitor.midStringMode == .wordStart }
        #expect(type("x;addr") == nil, "낱말 시작에서만: 접두 문자가 있어도 글자 바로 뒤에서는 안 된다")
        #expect(type(" ;addr")?.snippetID == "addr")
        await waitForExpansion(3)
    }

    // MARK: - 소리 (ui-14)

    @Test func soundPlaysOnlyAfterAPerformedExpansion() async {
        #expect(type(";addr") != nil)
        await waitForExpansion()
        #expect(sounds.names.isEmpty, "기본은 소리 끔")

        settings.expansionSound = "Pop"
        #expect(type(";addr") != nil)
        await waitForExpansion(2)
        #expect(sounds.names == ["Pop"])

        performer.performs = false
        #expect(type(";addr") != nil)
        await waitForExpansion(3)
        #expect(sounds.names == ["Pop"], "권한이 없어 수행하지 못하면 소리를 내지 않는다")
    }

    // MARK: - 키 이벤트 지연 (ui-15)

    @Test func keyEventDelayAndRestoreSettingAreInTheRequest() async {
        settings.keyEventDelayMilliseconds = 200
        features.snippetRestoresClipboard = false
        #expect(type(";addr") != nil)
        await waitForExpansion()
        let request = performer.requests.first
        #expect(request?.keyEventDelay == .milliseconds(200))
        #expect(request?.restoresClipboard == false)
    }

    // MARK: - 자리 표시자·서식 (ui-11·17)

    @Test func cursorAndClipboardHistoryAreRenderedForAutoExpansion() async {
        store.snippets.append(Snippet(id: "quote", keyword: "quote", name: "", text: "\"{clipboard:1}{cursor}\" — {clipboard}"))
        await TestSupport.waitUntil("스니펫 반영") { self.monitor.triggerCount == 2 }
        #expect(type(";quote") != nil)
        await waitForExpansion()
        let request = performer.requests.first
        #expect(request?.text == "\"하나 전\" — 지금", "{clipboard:1} 은 기록 맨 위(지금 보드와 같은 내용) 다음 항목")
        #expect(request?.leftArrows == "\" — 지금".count)
        #expect(request?.deleting == 6)
        #expect(request?.richText == nil)
    }

    @Test func richSnippetSendsRTFAndPlainText() async throws {
        let rtf = try #require(SnippetRichText.rtfData(fromPlainText: "서식 {clipboard}"))
        store.snippets.append(Snippet(id: "rich", keyword: "rich", name: "", text: "서식 {clipboard}", richText: rtf))
        await TestSupport.waitUntil("스니펫 반영") { self.monitor.triggerCount == 2 }
        #expect(type(";rich") != nil)
        await waitForExpansion()
        let request = try #require(performer.requests.first)
        #expect(request.text == "서식 지금")
        let data = try #require(request.richText)
        #expect(SnippetRichText.plainText(fromRTF: data) == "서식 지금")
    }
}
