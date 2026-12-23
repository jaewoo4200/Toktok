import AppKit
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 터미널 사용자 스크립트, spell 순서·붙여넣기, 설치 사전 목록, 계산기 `=` 이어 계산 (LauncherViewModel 이음매).
/// 실행은 가짜 이음매(FakeSystemControl)·가짜 복사·붙여넣기로 확인한다. 설정은 테스트 전용 도메인.
@Suite("Terminal script, spell, calculator continuation")
@MainActor
final class TerminalSpellFeatureTests {
    private let featureDefaults = TestSupport.makeDefaults("features")
    private let features: FeatureSettings
    private let system = FakeSystemControl()

    init() {
        features = FeatureSettings(defaults: featureDefaults.defaults)
    }

    deinit {
        featureDefaults.cleanup()
    }

    // MARK: - 터미널 사용자 스크립트

    @Test func customTerminalScriptCallsHandlerThroughTheSeam() async throws {
        features.terminalApp = .custom
        features.terminalCustomScript = "on alfred_script(q)\n\ttell application \"Warp\" to activate\nend alfred_script"
        let terminal = TerminalProvider(features: features)
        let item = try #require(await terminal.search(QueryParser.parse(">ls -la", keywords: terminal.keywords), limit: 5).first)
        #expect(item.subtitle == "사용자 스크립트로 실행 · ↩")

        try await RunInTerminalAction(features: features, system: system).perform(item)
        // 사용자 스크립트는 메인 스레드 밖 실행기(osascript, 제한 시간)로 간다
        guard case .userAppleScript(let source) = system.calls.first else {
            Issue.record("사용자 AppleScript 실행기를 불러야 한다: \(system.calls)")
            return
        }
        #expect(source.hasPrefix("on alfred_script(q)"))
        #expect(source.hasSuffix("alfred_script(\"ls -la\")\n"))
    }

    @Test func customTerminalScriptWithoutHandlerFailsWithoutRunning() async throws {
        features.terminalApp = .custom
        features.terminalCustomScript = "tell application \"Warp\" to activate"
        let terminal = TerminalProvider(features: features)
        let item = try #require(await terminal.search(QueryParser.parse(">ls", keywords: terminal.keywords), limit: 5).first)
        #expect(item.subtitle?.contains("alfred_script") == true)
        await #expect(throws: ActionError.self) { try await RunInTerminalAction(features: features, system: system).perform(item) }
        #expect(system.calls.isEmpty)
    }

    @Test func builtInTerminalNeedsTheAppInstalled() async throws {
        features.terminalApp = .iTerm
        let item = SearchItem(id: "terminal:run", title: "top", kind: .command, payload: [TerminalPayload.command: "top"])
        await #expect(throws: ActionError.self) { try await RunInTerminalAction(features: features, system: system).perform(item) }
        system.installedBundleIDs = ["com.googlecode.iterm2"]
        try await RunInTerminalAction(features: features, system: system).perform(item)
        guard case .appleScript(let source, let app) = system.calls.last else {
            Issue.record("iTerm AppleScript 를 불러야 한다")
            return
        }
        #expect(app == "iTerm")
        #expect(source.contains(#"write text "top""#))
    }

    @Test func defaultCustomScriptDefinesTheHandler() {
        #expect(TerminalScript.definesCustomHandler(FeatureSettings.Defaults.terminalCustomScript))
        #expect(features.terminalCustomScript == FeatureSettings.Defaults.terminalCustomScript)
    }

    // MARK: - spell

    private func spellProvider(correct: Bool, suggestions: [String]) -> DictionaryProvider {
        DictionaryProvider(features: features, spellCheck: { _ in DictionaryProvider.SpellCheck(isCorrect: correct, suggestions: suggestions) })
    }

    @Test func misspelledWordPutsFirstSuggestionOnTop() async {
        let provider = spellProvider(correct: false, suggestions: ["receive", "relieve", "Recieve"])
        let items = await provider.search(QueryParser.parse("spell recieve", keywords: provider.keywords), limit: 10)
        #expect(items.map(\.title) == ["receive", "recieve", "relieve"])
        #expect(items[1].id == "dictionary:spell")
        #expect(items.first?.payload[DictionaryPayload.word] == "receive")
        #expect(items.first?.payload[ActionRegistry.defaultActionPayloadKey] == CopyWordAction.actionID)
    }

    @Test func correctWordStaysFirst() async {
        let provider = spellProvider(correct: true, suggestions: ["received"])
        let items = await provider.search(QueryParser.parse("spell receive", keywords: provider.keywords), limit: 10)
        #expect(items.map(\.title) == ["receive", "received"])
    }

    @Test func spellPasteSettingMakesReturnPaste() async throws {
        features.spellPastes = true
        let provider = spellProvider(correct: false, suggestions: ["receive"])
        let item = try #require(await provider.search(QueryParser.parse("spell recieve", keywords: provider.keywords), limit: 10).first)
        #expect(item.payload[ActionRegistry.defaultActionPayloadKey] == PasteWordAction.actionID)

        var copied: [String] = []
        var pasted = 0
        let paste = PasteWordAction(copy: { copied.append($0) }, isTrusted: { true }, postPaste: { pasted += 1 })
        try await paste.perform(item)
        #expect(copied == ["receive"])
        #expect(pasted == 1)

        // 권한이 없으면 복사만 하고 알린다
        let untrusted = PasteWordAction(copy: { copied.append($0) }, isTrusted: { false }, postPaste: { pasted += 1 })
        await #expect(throws: ActionError.self) { try await untrusted.perform(item) }
        #expect(copied.count == 2)
        #expect(pasted == 1)
        #expect(ActionRegistry.makeDefault().defaultAction(for: item)?.id == PasteWordAction.actionID)
    }

    // MARK: - 사전 목록

    @Test func dictionaryCatalogReadsBundleNames() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let named = directory.appending(path: "asset/AssetData/Korean.dictionary/Contents")
        try FileManager.default.createDirectory(at: named, withIntermediateDirectories: true)
        try (["CFBundleDisplayName": "국어 사전"] as NSDictionary).write(to: named.appending(path: "Info.plist"))
        try FileManager.default.createDirectory(at: directory.appending(path: "Plain.dictionary"), withIntermediateDirectories: true)
        #expect(DictionaryCatalog.installedNames(in: [directory, directory.appending(path: "missing")]) == ["Plain", "국어 사전"])
    }

    // MARK: - 계산기 = 이어 계산 (LauncherViewModel 이음매)

    @Test func equalsKeyContinuesCalculationInTheField() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = TestSupport.makeSettings()
        // 코디네이터에 'g' 키워드 프로바이더(웹 검색)가 있다: 'g 2+3=' 은 웹 검색 질의라 바꾸지 않아야 한다
        let coordinator = SearchCoordinator(providers: [WebSearchProvider(settings: settings)], usageStore: TestSupport.makeUsageStore(in: directory), settings: settings)
        let viewModel = LauncherViewModel(coordinator: coordinator, registry: .makeDefault(), settings: settings)
        let features = self.features
        // 기능 설정만 테스트용으로 바꾸고, 키워드는 제품 경로 그대로 코디네이터의 전체 키워드를 쓴다
        viewModel.rewriteQuery = { CalculatorProvider.continuedQuery(previous: $0, current: $1, features: features, otherKeywords: $2) }

        viewModel.fieldTextChanged("2+3")
        viewModel.fieldTextChanged("2+3=")
        #expect(viewModel.query == "5")
        viewModel.fieldTextChanged("5*4")
        viewModel.fieldTextChanged("5*4=")
        #expect(viewModel.query == "20")
        viewModel.fieldTextChanged("=20/8")
        viewModel.fieldTextChanged("=20/8=")
        #expect(viewModel.query == "=2.5")
        viewModel.fieldTextChanged("a=")
        #expect(viewModel.query == "a=")
        viewModel.fieldTextChanged("g 2+3")
        viewModel.fieldTextChanged("g 2+3=")
        #expect(viewModel.query == "g 2+3=", "다른 기능의 키워드 질의는 그대로")

        features.calculatorEnabled = false
        viewModel.fieldTextChanged("1+1")
        viewModel.fieldTextChanged("1+1=")
        #expect(viewModel.query == "1+1=")
    }

    @Test func pastingSpellSuggestionSaysPasteToo() async {
        features.spellPastes = true
        let provider = DictionaryProvider(features: features, spellCheck: { _ in DictionaryProvider.SpellCheck(isCorrect: false, suggestions: ["zzqxw"]) })
        let items = await provider.search(QueryParser.parse("spell zzqxv", keywords: provider.keywords), limit: 10)
        // 뜻 미리보기가 없는 제안 줄의 부제도 실제 ↩ 동작(붙여넣기)을 말한다
        #expect(items.first?.title == "zzqxw")
        #expect(items.first?.subtitle == "↩ 붙여넣기 · ⌘↩ 사전에서 보기")
    }

    @Test func scriptEditorTurnsOffSmartSubstitutions() throws {
        let scroll = PlainCodeEditor.makeScrollView()
        let textView = try #require(scroll.documentView as? NSTextView)
        #expect(!textView.isAutomaticQuoteSubstitutionEnabled)
        #expect(!textView.isAutomaticDashSubstitutionEnabled)
        #expect(!textView.isAutomaticTextReplacementEnabled)
        #expect(!textView.isRichText)
    }

    @Test func userAppleScriptRunnerRunsOffTheMainThreadWithATimeout() async throws {
        // 실제 osascript: 짧은 스크립트는 성공, 오래 걸리면 제한 시간에 끝낸다 (화면·앱에 닿지 않는 스크립트만)
        try await UserAppleScriptRunner.run("on alfred_script(q)\nreturn q\nend alfred_script\nalfred_script(\"ok\")", timeout: .seconds(10))
        let started = Date()
        await #expect(throws: SystemControl.Failure.self) {
            try await UserAppleScriptRunner.run("delay 5", timeout: .milliseconds(300))
        }
        #expect(Date().timeIntervalSince(started) < 3)
        await #expect(throws: SystemControl.Failure.self) {
            try await UserAppleScriptRunner.run("error \"nope\" number -1743", timeout: .seconds(10))
        }
    }

    @Test func userAppleScriptErrorsAreReadable() {
        #expect(UserAppleScriptRunner.message(forError: "12:20: execution error: Not authorized to send Apple events to Warp. (-1743)", status: 1) == UserAppleScriptRunner.permissionMessage)
        #expect(!UserAppleScriptRunner.permissionMessage.contains("사용자 스크립트 을(를)"))
        #expect(UserAppleScriptRunner.message(forError: "0:5: syntax error: 문법 오류 (-2741)", status: 1).hasPrefix("사용자 스크립트 실행 실패: "))
        #expect(UserAppleScriptRunner.message(forError: "", status: 3) == "사용자 스크립트 실행 실패 (종료 코드 3)")
    }

}
