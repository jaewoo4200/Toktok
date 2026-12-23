import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// ⌘C⌘C 클립 이어 붙이기 (clipboard-snippets-ui-8, 리뷰 D 2·4·9·10·16·17·30). 전역 이벤트 모니터는 설치하지 않지만(start 는 거친다)
/// 판정 메서드를 직접 부른다. 임시 기록·이름 붙은 보드·고정 시계·가짜 소리·바꿀 수 있는 출처 앱과 보안 입력만 쓴다.
@Suite("ClipboardMerge")
@MainActor
final class ClipboardMergeTests {
    private let pasteboard = ClipboardFixture.makePasteboard()
    private let history: ClipboardHistory
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private var clockUptime: TimeInterval = 100
    private var clockNow: Date
    private var sounds = 0
    private var frontmost: String?
    private var secureInput = false
    private let sourceBox = SourceBox()
    private var monitor: ClipboardMergeMonitor!

    @MainActor
    final class SourceBox {
        var source: ClipboardSource? = ClipboardFixture.safari
    }

    init() throws {
        clockNow = t0
        let box = sourceBox
        history = ClipboardHistory(settings: ClipboardFixture.makeSettings(), directory: try TestSupport.makeTemporaryDirectory(),
                                   pasteboard: pasteboard, currentSource: { box.source })
        history.startMonitoring(timer: false)
        history.settings.mergeEnabled = true
        monitor = ClipboardMergeMonitor(
            history: history, installsEventMonitors: false, settleDelay: .zero,
            uptime: { [unowned self] in self.clockUptime }, now: { [unowned self] in self.clockNow },
            isSecureInputEnabled: { [unowned self] in self.secureInput }, frontmostBundleID: { [unowned self] in self.frontmost },
            playSound: { [unowned self] in self.sounds += 1 }
        )
        monitor.start()
    }

    deinit {
        pasteboard.releaseGlobally()
    }

    /// 앞 앱이 복사한 것처럼 보드를 바꾸고 감시의 폴링을 돌린다
    private func copy(_ text: String, at offset: TimeInterval, extraTypes: [String] = []) {
        pasteboard.clearContents()
        pasteboard.declareTypes([.string] + extraTypes.map { NSPasteboard.PasteboardType($0) }, owner: nil)
        pasteboard.setString(text, forType: .string)
        for type in extraTypes { pasteboard.setString("", forType: NSPasteboard.PasteboardType(type)) }
        history.monitor?.poll(now: t0.addingTimeInterval(offset))
    }

    private func pressCommandC(atUptime time: TimeInterval, nowOffset: TimeInterval) -> CopyMergeTrigger? {
        clockUptime = time
        clockNow = t0.addingTimeInterval(nowOffset)
        return monitor.processKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command, isRepeat: false)
    }

    /// 직전 클립 "첫째 줄" → 첫 ⌘C → 앞 앱이 `text`(와 추가 형식)를 보드에 씀 → 두 번째 ⌘C. 합친 결과 (판정이 막으면 nil)
    private func mergeAfterCopying(_ text: String, extraTypes: [String] = [], base: TimeInterval = 100) async -> ClipboardEntry? {
        copy("첫째 줄", at: base - 100)
        _ = pressCommandC(atUptime: base, nowOffset: base - 90)
        copy(text, at: base - 89.9, extraTypes: extraTypes)
        guard pressCommandC(atUptime: base + 0.3, nowOffset: base - 89.7) != nil else { return nil }
        return await monitor.pendingMerge?.value
    }

    @Test func doubleCommandCAppendsTheSelectionToThePreviousClip() async throws {
        #expect(monitor.isMonitoring)
        let merged = await mergeAfterCopying("둘째 줄")
        #expect(merged?.textPreview == "첫째 줄\n둘째 줄")
        #expect(pasteboard.string(forType: .string) == "첫째 줄\n둘째 줄")
        #expect(history.entries.map(\.textPreview) == ["첫째 줄\n둘째 줄"], "직전 클립과 첫 ⌘C 항목은 합친 항목 하나로")
        #expect(sounds == 1 && monitor.mergeCount == 1)
        history.monitor?.poll(now: t0.addingTimeInterval(11))
        #expect(history.entries.count == 1, "합친 쓰기는 자기 쓰기라 새 복사로 세지 않는다")
    }

    /// 리뷰 4·9번: 첫 ⌘C 뒤 보드가 그대로면(선택 없음·느린 앱) 직전 클립을 자기 자신과 합치지 않는다
    @Test func unchangedPasteboardIsNotMerged() async {
        copy("그대로", at: 0)
        _ = pressCommandC(atUptime: 100, nowOffset: 10)
        #expect(pressCommandC(atUptime: 100.3, nowOffset: 10.3) != nil)
        #expect(await monitor.pendingMerge?.value == nil)
        #expect(pasteboard.string(forType: .string) == "그대로")
        #expect(history.entries.map(\.textPreview) == ["그대로"])
        #expect(sounds == 0)
    }

    /// 리뷰 2번: 기록 정책이 막는 보드(transient·톡톡 자기 쓰기·숨김 표식)는 합치지 않는다
    @Test(arguments: ["org.nspasteboard.TransientType", ClipboardPolicy.selfWriteType, "org.nspasteboard.ConcealedType"])
    func policySkippedPasteboardIsNotMerged(type: String) async {
        #expect(await mergeAfterCopying("비밀", extraTypes: [type]) == nil)
        #expect(!history.entries.contains { $0.textPreview.contains("비밀") })
        #expect(sounds == 0)
    }

    /// 리뷰 2번: 보드 내용을 만든 앱(출처)이 제외 앱이면 합치지 않는다
    @Test func excludedSourceAppIsNotMerged() async {
        copy("첫째 줄", at: 0)
        _ = pressCommandC(atUptime: 100, nowOffset: 10)
        sourceBox.source = ClipboardSource(bundleID: history.settings.excludedBundleIDs.first, name: "키체인", path: nil)
        pasteboard.clearContents()
        pasteboard.setString("비밀값", forType: .string)
        #expect(pressCommandC(atUptime: 100.3, nowOffset: 10.3) != nil)
        #expect(await monitor.pendingMerge?.value == nil)
        #expect(!history.entries.contains { $0.textPreview.contains("비밀값") })
    }

    /// 리뷰 10·30번: 새 텍스트나 합친 결과가 최대 텍스트 크기를 넘으면 합치지 않는다
    @Test func mergedTextOverTheSizeLimitIsNotMerged() async {
        history.settings.maxTextBytes = 1024
        let big = String(repeating: "가", count: 340)   // 1020B: 감시는 기록하지만 "첫째 줄\n"(11B)과 합치면 1031B
        #expect(await mergeAfterCopying(big) == nil)
        #expect(sounds == 0)
    }

    /// 리뷰 16번: 보안 입력 중, 텍스트 기록 끔, 제외 앱이 앞에 있음, 병합 끔 → 합치지 않는다
    @Test func privacyGuardsStopTheMerge() async {
        secureInput = true
        #expect(await mergeAfterCopying("둘째", base: 100) == nil)
        secureInput = false
        history.settings.recordsText = false
        #expect(await mergeAfterCopying("셋째", base: 200) == nil)
        history.settings.recordsText = true
        frontmost = history.settings.excludedBundleIDs.first
        #expect(await mergeAfterCopying("넷째", base: 300) == nil)
        frontmost = nil
        history.settings.mergeEnabled = false
        #expect(await mergeAfterCopying("다섯째", base: 400) == nil)
        #expect(sounds == 0)
    }

    /// 리뷰 17번: 설정을 따라 모니터가 켜지고 꺼진다 (start 경로)
    @Test func monitorFollowsTheSettings() async {
        #expect(monitor.isMonitoring)
        history.settings.mergeEnabled = false
        await TestSupport.waitUntil("병합을 끄면 해제") { !monitor.isMonitoring }
        history.settings.mergeEnabled = true
        await TestSupport.waitUntil("다시 켜면 설치") { monitor.isMonitoring }
        history.settings.isEnabled = false
        await TestSupport.waitUntil("기록을 끄면 해제") { !monitor.isMonitoring }
        monitor.stop()
        #expect(!monitor.isMonitoring)
    }

    @Test func releasingCommandOrOtherInputBreaksTheSequence() {
        copy("첫째", at: 0)
        _ = pressCommandC(atUptime: 100, nowOffset: 10)
        monitor.processFlagsChanged(modifiers: [])
        #expect(pressCommandC(atUptime: 100.2, nowOffset: 10.2) == nil, "⌘ 를 떼고 다시 누른 것은 두 번 따로 복사")
        monitor.processInterruption()
        #expect(pressCommandC(atUptime: 100.3, nowOffset: 10.3) == nil)
        clockUptime = 100.35
        #expect(monitor.processKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: .command, isRepeat: true) == nil, "자동 반복은 끊김")
        #expect(monitor.processKeyDown(keyCode: UInt16(kVK_ANSI_C), modifiers: [.command, .shift], isRepeat: false) == nil)
        #expect(sounds == 0)
    }

    @Test func withoutAPreviousTextClipNothingIsMerged() async {
        _ = pressCommandC(atUptime: 100, nowOffset: 10)
        copy("처음 복사", at: 10.1)
        _ = pressCommandC(atUptime: 100.2, nowOffset: 10.2)
        #expect(await monitor.pendingMerge?.value == nil)
        #expect(pasteboard.string(forType: .string) == "처음 복사")
        #expect(sounds == 0)
    }

    @Test func settingPersistsAndIsOffByDefault() {
        let defaults = TestSupport.makeDefaults("clipboard-merge").defaults
        let settings = ClipboardSettings(defaults: defaults)
        #expect(!settings.mergeEnabled, "Alfred 처럼 따로 켜야 한다")
        settings.mergeEnabled = true
        #expect(ClipboardSettings(defaults: defaults).mergeEnabled)
    }
}
