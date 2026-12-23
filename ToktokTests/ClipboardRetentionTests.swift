import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 종류별 보관 기간과 최대 텍스트 크기 (clipboard-snippets-ui-7). 메모리 UserDefaults·임시 저장소·이름 붙은 보드만 쓴다.
@Suite("ClipboardRetention")
@MainActor
struct ClipboardRetentionTests {
    @Test func kindRetentionDefaultsToTheOldSharedValueAndPersists() {
        let defaults = TestSupport.makeDefaults("clipboard-retention").defaults
        defaults.set(7, forKey: "clipboard.retentionDays")   // 예전 버전이 저장한 공용 기간
        let settings = ClipboardSettings(defaults: defaults)
        #expect(settings.retentionDays == 7)
        #expect(settings.imageRetentionDays == 7 && settings.fileRetentionDays == 7, "따로 저장한 적이 없으면 예전 공용 기간")
        #expect(settings.maxTextBytes == ClipboardSettings.defaultMaxTextBytes)

        settings.imageRetentionDays = 1
        settings.fileRetentionDays = 90
        settings.maxTextBytes = 256 * 1024
        let reopened = ClipboardSettings(defaults: defaults)
        #expect(reopened.retentionDays == 7 && reopened.imageRetentionDays == 1 && reopened.fileRetentionDays == 90)
        #expect(reopened.maxTextBytes == 256 * 1024)
        #expect(reopened.maxAge(for: .image) == 86_400)
        #expect(reopened.maxAge(for: .files) == 90 * 86_400)
        #expect(reopened.maxAge(for: .text) == 7 * 86_400)
    }

    /// 리뷰 5번: 따로 고르기 전에는 텍스트 기간을 따라가고, 그 값이 다음 실행에도 같다 (조용히 바뀌어 이미지가 지워지지 않게)
    @Test func kindRetentionFollowsTextUntilPickedSeparately() {
        let defaults = TestSupport.makeDefaults("clipboard-retention-follow").defaults
        let settings = ClipboardSettings(defaults: defaults)
        settings.retentionDays = 1
        #expect(settings.imageRetentionDays == 1 && settings.fileRetentionDays == 1, "세션 안에서 바로 따라간다")
        let reopened = ClipboardSettings(defaults: defaults)
        #expect(reopened.imageRetentionDays == 1 && reopened.fileRetentionDays == 1, "다음 실행에도 같다")

        reopened.imageRetentionDays = 90
        reopened.retentionDays = 7
        #expect(reopened.imageRetentionDays == 90, "따로 고른 뒤에는 텍스트 기간과 무관")
        #expect(reopened.fileRetentionDays == 7)
        #expect(ClipboardSettings(defaults: defaults).imageRetentionDays == 90)
    }

    @Test func applyRetentionPrunesEachKindByItsOwnAge() throws {
        let settings = ClipboardFixture.makeSettings()
        settings.retentionDays = 30
        settings.imageRetentionDays = 1
        let history = ClipboardHistory(settings: settings, directory: try TestSupport.makeTemporaryDirectory(),
                                       pasteboard: ClipboardFixture.makePasteboard(), currentSource: { nil })
        let store = try #require(history.store)
        let twoDaysAgo = Date().addingTimeInterval(-2 * 86_400)
        store.add(ClipboardFixture.textEntry("이틀 전 글"), at: twoDaysAgo)
        store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:old", imagePNG: ClipboardFixture.pngData(width: 2, height: 2),
                                          imageWidth: 2, imageHeight: 2), at: twoDaysAgo)
        store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:new", imagePNG: ClipboardFixture.pngData(width: 3, height: 3),
                                          imageWidth: 3, imageHeight: 3), at: Date())

        history.applyRetention()
        #expect(history.entries.map(\.fingerprint).sorted() == ["i:new", ClipboardFingerprint.text("이틀 전 글")].sorted(),
                "이미지는 하루가 지나면 지우고 텍스트는 30일 둔다")
    }

    @Test func monitorSkipsTextLargerThanTheSetting() throws {
        let settings = ClipboardFixture.makeSettings()
        settings.maxTextBytes = 1024
        let pasteboard = ClipboardFixture.makePasteboard()
        defer { pasteboard.releaseGlobally() }
        let store = try ClipboardStore(directory: TestSupport.makeTemporaryDirectory())
        let monitor = ClipboardMonitor(pasteboard: pasteboard, store: store, settings: settings, currentSource: { nil })
        func copy(_ text: String) {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            monitor.poll()
        }

        copy(String(repeating: "a", count: 1025))
        #expect(store.entries.isEmpty, "상한을 1바이트라도 넘으면 기록하지 않는다")
        copy(String(repeating: "b", count: 1024))
        #expect(store.entries.count == 1, "상한과 같으면 기록한다")

        settings.maxTextBytes = 4096
        copy(String(repeating: "c", count: 2000))
        #expect(store.entries.count == 2, "설정을 올리면 바로 반영된다")
        #expect(monitor.maxRichTextBytes == 4 * 4096)
    }
}
