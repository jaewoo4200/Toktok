import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// SnippetSettings: `snippets.*` 키의 기본값·저장·복원, 고를 수 없는 값의 기본값 대체. 메모리 UserDefaults 만 쓴다.
@Suite("SnippetSettings")
@MainActor
struct SnippetSettingsTests {
    private let defaults = TestSupport.makeDefaults("snippetSettings")

    @Test func defaultsMatchTheHelpAndCurrentBehavior() {
        let settings = SnippetSettings(defaults: defaults.defaults)
        #expect(settings.midStringMode == .automatic)
        #expect(settings.keyEventDelayMilliseconds == 0, "기본은 지금처럼 쉬지 않는다")
        #expect(settings.keyEventDelay == .zero)
        #expect(settings.clipboardRestoreDelay == 1)
        #expect(settings.clipboardRestoreDuration == .seconds(1))
        #expect(settings.expansionSound.isEmpty, "도움말에 기본 소리가 없어 끔")
        #expect(settings.expansionSoundName == nil)
        defaults.cleanup()
    }

    @Test func changesAreSavedAndRestored() {
        let settings = SnippetSettings(defaults: defaults.defaults)
        settings.midStringMode = .wordStart
        settings.keyEventDelayMilliseconds = 100
        settings.clipboardRestoreDelay = 0.5
        settings.expansionSound = "Pop"

        let reloaded = SnippetSettings(defaults: defaults.defaults)
        #expect(reloaded.midStringMode == .wordStart)
        #expect(reloaded.keyEventDelayMilliseconds == 100)
        #expect(reloaded.keyEventDelay == .milliseconds(100))
        #expect(reloaded.clipboardRestoreDelay == 0.5)
        #expect(reloaded.clipboardRestoreDuration == .milliseconds(500))
        #expect(reloaded.expansionSoundName == "Pop")
        #expect(defaults.defaults.string(forKey: SnippetSettings.Keys.midStringExpansion) == "wordStart")
        #expect(defaults.defaults.integer(forKey: SnippetSettings.Keys.keyEventDelayMilliseconds) == 100)
        #expect(defaults.defaults.double(forKey: SnippetSettings.Keys.clipboardRestoreDelay) == 0.5)
        #expect(defaults.defaults.string(forKey: SnippetSettings.Keys.expansionSound) == "Pop")
        defaults.cleanup()
    }

    @Test func valuesThatCannotBeChosenFallBackToDefaults() {
        let store = defaults.defaults
        store.set("sideways", forKey: SnippetSettings.Keys.midStringExpansion)
        store.set(75, forKey: SnippetSettings.Keys.keyEventDelayMilliseconds)
        store.set(9.0, forKey: SnippetSettings.Keys.clipboardRestoreDelay)
        store.set("NotASystemSound", forKey: SnippetSettings.Keys.expansionSound)

        let settings = SnippetSettings(defaults: store)
        #expect(settings.midStringMode == .automatic)
        #expect(settings.keyEventDelayMilliseconds == 0)
        #expect(settings.clipboardRestoreDelay == 1)
        #expect(settings.expansionSound.isEmpty)
        defaults.cleanup()
    }

    @Test func choicesAreTheBacklogValues() {
        #expect(SnippetSettings.keyEventDelayChoices == [0, 50, 100, 200])
        #expect(SnippetSettings.clipboardRestoreDelayChoices == [0.5, 1, 2])
        #expect(SnippetExpansionOptionRows.secondsLabel(0.5) == "0.5초 뒤")
        #expect(SnippetExpansionOptionRows.secondsLabel(2) == "2초 뒤")
    }

    /// 선택지는 이 Mac 의 /System/Library/Sounds 에 실제로 있는 소리다 (다른 앱의 소리 파일은 넣지 않는다)
    @Test func soundChoicesAreRealSystemSounds() {
        #expect(SnippetSound.availableNames == SnippetSound.systemNames)
        for name in SnippetSound.systemNames {
            let path = SnippetSound.systemSoundsDirectory.appending(path: "\(name).aiff").path(percentEncoded: false)
            #expect(FileManager.default.fileExists(atPath: path), "\(name)")
        }
    }
}
