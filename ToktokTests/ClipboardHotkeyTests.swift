import AppKit
import Carbon.HIToolbox
import Foundation
import Observation
import SwiftUI
import Testing
import ToktokCore
@testable import Toktok

// 클립보드 뷰어 핫키·키워드 (F-13, 백로그 clipboard-snippets-ui-1 / alfred-3).
// 실제 전역 핫키는 등록하지 않는다 (가짜 registrar `FakeHotkeyRegistrar`). 설정은 `TestSupport.makeDefaults` 의 메모리 도메인만 쓴다.

private let optionCommandC = HotkeyCombo(keyCode: 8, modifiers: [.option, .command])
private let controlOptionV = HotkeyCombo(keyCode: 9, modifiers: [.control, .option])

// MARK: - 설정

@Suite("ClipboardSettings 뷰어 핫키·키워드")
@MainActor
struct ClipboardViewerSettingsTests {
    @Test func defaultsAreOptionCommandCAndThreeKeywords() {
        let settings = ClipboardFixture.makeSettings()
        #expect(settings.viewerHotkey == optionCommandC)
        #expect(settings.viewerHotkey == ClipboardSettings.defaultViewerHotkey)
        #expect(settings.keywords == ["clip", "cb", "clipboard"])
        #expect(settings.keywordsText == "clip, cb, clipboard")
    }

    @Test func hotkeyPersistsAsKeyCodeAndModifiers() {
        let suite = TestSupport.makeDefaults("clipboard-hotkey")
        let first = ClipboardSettings(defaults: suite.defaults)
        first.viewerHotkey = controlOptionV
        #expect(suite.defaults.integer(forKey: "clipboard.viewerHotkey.keyCode") == 9)
        #expect(suite.defaults.integer(forKey: "clipboard.viewerHotkey.modifiers") == AlfredModifiers([.control, .option]).rawValue)
        #expect(ClipboardSettings(defaults: suite.defaults).viewerHotkey == controlOptionV)

        // 끄면 nil 로 되살아난다 (기본값으로 돌아가지 않는다)
        first.viewerHotkey = nil
        #expect(suite.defaults.integer(forKey: "clipboard.viewerHotkey.keyCode") == -1)
        #expect(ClipboardSettings(defaults: suite.defaults).viewerHotkey == nil)

        first.viewerHotkey = ClipboardSettings.defaultViewerHotkey
        #expect(ClipboardSettings(defaults: suite.defaults).viewerHotkey == optionCommandC)
        suite.cleanup()
    }

    @Test func storedHotkeyDecoding() {
        #expect(ClipboardSettings.storedHotkey(keyCode: nil, modifiers: nil) == optionCommandC, "저장한 적 없으면 기본값")
        #expect(ClipboardSettings.storedHotkey(keyCode: -1, modifiers: 0) == nil, "끔")
        #expect(ClipboardSettings.storedHotkey(keyCode: 122, modifiers: nil) == HotkeyCombo(keyCode: 122, modifiers: []), "F1 단독")
        // 저장된 수정키의 쓸데없는 비트(장치 의존 비트)는 버린다
        let noisy = AlfredModifiers([.command]).rawValue | 0x100
        #expect(ClipboardSettings.storedHotkey(keyCode: 8, modifiers: noisy) == HotkeyCombo(keyCode: 8, modifiers: .command))
    }

    @Test func keywordsAreNormalizedAndPersisted() {
        let suite = TestSupport.makeDefaults("clipboard-keywords")
        let settings = ClipboardSettings(defaults: suite.defaults)
        settings.keywords = [" Clip ", "CB", "clip", "", "two words", "붙여"]
        #expect(settings.keywords == ["clip", "cb", "붙여"], "소문자·공백 든 값과 빈 값 제외·중복 제거, 순서 유지")
        #expect(ClipboardSettings(defaults: suite.defaults).keywords == ["clip", "cb", "붙여"])

        settings.keywords = ["", "  "]
        #expect(settings.keywords == ClipboardSettings.defaultKeywords, "비면 기본값")

        settings.setKeywords(fromText: "kb,  Clips , kb\tpaste")
        #expect(settings.keywords == ["kb", "clips", "paste"], "쉼표·공백 모두 구분자")
        #expect(settings.keywordsText == "kb, clips, paste")
        settings.setKeywords(fromText: " , ")
        #expect(settings.keywords == ClipboardSettings.defaultKeywords)
        suite.cleanup()
    }

    @Test func keywordsTheLauncherWouldInterceptAreDropped() {
        // 예약어(open·find·in), ' 로 시작(이름 부분 일치), 기호만(> =), 백틱
        #expect(ClipboardSettings.normalizedKeywords(["open", "Find", "in", "'clip", ">", "=>", "c`b", "kb"]) == ["kb"])
        #expect(ClipboardSettings.normalizedKeywords(["open"]) == ClipboardSettings.defaultKeywords)
        #expect(ClipboardSettings.isUsableKeyword("붙여"))
        #expect(ClipboardSettings.isUsableKeyword("c2"))
        #expect(ClipboardSettings.isUsableKeyword("in2"), "예약어와 같을 때만 뺀다")
        #expect(!ClipboardSettings.isUsableKeyword("`"))
    }

    @Test func keywordConflictsWithOtherFeatures() {
        let others: [(name: String, keywords: Set<String>)] = [("웹 검색", ["g", "cb"]), ("Caffeinate", ["caf"])]
        let conflicts = ClipboardSettings.keywordConflicts(["clip", "cb", "caf"], others: others)
        #expect(conflicts.map(\.keyword) == ["cb", "caf"])
        #expect(conflicts.map(\.owner) == ["웹 검색", "Caffeinate"])
        #expect(ClipboardSettings.keywordConflicts(["clip"], others: others).isEmpty)
    }

    @Test func helpAndOnboardingTextFollowSettings() {
        let withHotkey = ClipboardSettingsSection.helpText(keywords: ["kb"], hotkey: optionCommandC)
        #expect(withHotkey.hasPrefix("`kb` 또는 ⌥⌘C 로 기록을 엽니다 (열린 채로 핫키를 다시 누르면 닫힘)."))
        #expect(withHotkey.contains("앞 3,000자"))
        let withoutHotkey = ClipboardSettingsSection.helpText(keywords: ["clip", "cb"], hotkey: nil)
        #expect(withoutHotkey.hasPrefix("`clip` · `cb` 로 기록을 엽니다."))
        #expect(!withoutHotkey.contains("다시 누르면 닫힘"), "핫키가 꺼져 있으면 닫힘 안내도 없다")

        #expect(ClipboardSettings.onboardingHint(keyword: "kb", hotkey: optionCommandC).hasPrefix("`kb` 또는 ⌥⌘C 로 찾기"))
        #expect(ClipboardSettings.onboardingHint(keyword: nil, hotkey: nil).hasPrefix("`clip` 로 찾기"))
    }

    @Test func storedGarbageKeywordsAreCleanedOnLoad() {
        let suite = TestSupport.makeDefaults("clipboard-keywords-load")
        suite.defaults.set(["A B", ""], forKey: "clipboard.keywords")
        #expect(ClipboardSettings(defaults: suite.defaults).keywords == ClipboardSettings.defaultKeywords)
        suite.defaults.set(["Hist", "hist"], forKey: "clipboard.keywords")
        #expect(ClipboardSettings(defaults: suite.defaults).keywords == ["hist"])
        suite.cleanup()
    }

    /// 프로바이더 키워드는 설정을 따라가고, 코디네이터는 질의마다 키워드를 다시 모은다 (캐시하지 않는다)
    @Test func providerAndCoordinatorFollowKeywordSetting() async throws {
        let history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(),
            currentSource: { nil }
        )
        try #require(history.store).add(ClipboardFixture.textEntry("회의록"), at: Date())
        let provider = ClipboardProvider(history: history)
        #expect(provider.keywords == ["clip", "cb", "clipboard"])
        let coordinator = SearchCoordinator(
            providers: [provider],
            usageStore: TestSupport.makeUsageStore(in: try TestSupport.makeTemporaryDirectory()),
            settings: TestSupport.makeSettings()
        )
        coordinator.search("clipboard")
        await TestSupport.waitUntil("clipboard 키워드 결과") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.query.mode == .keyword("clipboard"))

        history.settings.keywords = ["kb"]
        #expect(provider.keywords == ["kb"])
        #expect(coordinator.allKeywords.contains("kb"))
        #expect(!coordinator.allKeywords.contains("clip"))
        coordinator.search("kb 회의")
        await TestSupport.waitUntil("바꾼 키워드 결과") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.query.mode == .keyword("kb"))
        #expect(coordinator.results.map(\.item.title) == ["회의록"])
        #expect(coordinator.keywordProviderID(for: "kb") == "clipboard", "입력 기록에 남기지 않는 비공개 키워드 판정도 바꾼 키워드를 따른다")
    }
}

// MARK: - 핫키 컨트롤러

/// 가짜 런처: 보이는지·질의를 흉내 내고 불린 것을 남긴다
@MainActor
final class FakeClipboardViewerPresenter: ClipboardViewerPresenting {
    var isVisible = false
    var currentQuery = ""
    private(set) var shown: [(source: LauncherController.Invocation, query: String?)] = []
    private(set) var hideCount = 0

    func show(source: LauncherController.Invocation, query: String?) {
        shown.append((source, query))
        isVisible = true
        if let query { currentQuery = query }
    }

    func hide() {
        hideCount += 1
        isVisible = false
        currentQuery = ""
    }
}

/// 테스트가 바꾸는 워크플로 핫키 계획 (Observation 으로 컨트롤러가 따라간다)
@MainActor
@Observable
final class WorkflowPlanBox {
    var plan = HotkeyPlan()
}

@Suite("ClipboardHotkeyController")
@MainActor
struct ClipboardHotkeyControllerTests {
    let settings = ClipboardFixture.makeSettings()
    let registrar = FakeHotkeyRegistrar()
    let planBox = WorkflowPlanBox()
    let presenter = FakeClipboardViewerPresenter()
    let controller: ClipboardHotkeyController
    let retries = RetryCounter()

    @MainActor
    final class RetryCounter {
        var count = 0
        var workflowSuspensions: [Bool] = []
    }

    init() {
        let box = planBox
        let retries = retries
        controller = ClipboardHotkeyController(
            settings: settings, registrar: registrar, workflowPlan: { box.plan },
            retryWorkflowHotkeys: { retries.count += 1 },
            suspendWorkflowHotkeys: { retries.workflowSuspensions.append($0) }
        )
        controller.presenter = presenter
    }

    private func workflowPlan(_ combo: HotkeyCombo, status: HotkeyStatus = .registered, name: String = "번역") -> HotkeyPlan {
        let trigger = AlfredHotkeyTrigger(keyCode: combo.keyCode, modifiers: combo.modifiers)
        let candidate = HotkeyCandidate(workflowID: "wf", workflowName: name, objectUID: "obj", trigger: trigger)
        return HotkeyPlan(entries: [HotkeyPlanEntry(candidate: candidate, status: status)])
    }

    @Test func registersOnlyAfterStartAndReleasesOnStop() {
        #expect(registrar.combos.isEmpty)
        #expect(controller.status == .stopped)
        controller.start()
        #expect(registrar.combos == [optionCommandC])
        #expect(controller.status == .registered(optionCommandC))
        #expect(controller.registeredHotkey == optionCommandC)
        controller.start()
        #expect(registrar.registerCalls == 1, "두 번 시작해도 한 번만 등록")
        controller.stop()
        #expect(registrar.combos.isEmpty)
        #expect(controller.status == .stopped)
    }

    @Test func followsSettingChanges() async {
        controller.start()
        settings.viewerHotkey = controlOptionV
        await TestSupport.waitUntil("새 조합으로 다시 등록") { registrar.combos == [controlOptionV] }
        #expect(controller.status == .registered(controlOptionV))

        settings.viewerHotkey = nil
        await TestSupport.waitUntil("끄면 해제") { registrar.combos.isEmpty }
        #expect(controller.status == .off)

        settings.viewerHotkey = optionCommandC
        await TestSupport.waitUntil("다시 켜면 등록") { registrar.combos == [optionCommandC] }
        let calls = registrar.registerCalls
        let rebuilds = controller.rebuildCount
        // 관계없는 설정(키워드·보관 개수)은 관찰 범위 밖이라 다시 맞추기를 깨우지 않는다.
        // 깨웠다면 onChange 가 메인 액터에 refresh 를 먼저 넣었으므로, 뒤에 넣은 이 양보가 돌아오기 전에 그 rebuild 가 돈다 (FIFO).
        settings.keywords = ["kb"]
        settings.maxEntries = 100
        await Task.yield()
        await Task.yield()
        #expect(controller.rebuildCount == rebuilds, "관계없는 변경은 rebuild 를 깨우지 않는다")
        #expect(registrar.registerCalls == calls)
        // 관련 설정은 한 번 깨워 한 번 등록한다
        settings.viewerHotkey = controlOptionV
        await TestSupport.waitUntil("관련 변경 반영") { registrar.combos == [controlOptionV] }
        #expect(controller.rebuildCount == rebuilds + 1)
        #expect(registrar.registerCalls == calls + 1)
        // 깨어나기 전에 여러 번 바뀌면 마지막 값으로 한 번만 맞춘다
        settings.viewerHotkey = optionCommandC
        settings.viewerHotkey = controlOptionV
        settings.viewerHotkey = optionCommandC
        await TestSupport.waitUntil("다시 바꾼 조합") { registrar.combos == [optionCommandC] }
        #expect(controller.rebuildCount == rebuilds + 2)
        #expect(registrar.registerCalls == calls + 2)
    }

    @Test func workflowHotkeyWithSameComboWins() async {
        planBox.plan = workflowPlan(optionCommandC)
        controller.start()
        #expect(registrar.combos.isEmpty, "같은 조합의 워크플로 핫키가 있으면 등록하지 않는다")
        #expect(controller.status == .workflowConflict(optionCommandC, workflowName: "번역"))

        // 워크플로 쪽이 다른 조합으로 바뀌면 이어서 등록
        planBox.plan = workflowPlan(controlOptionV)
        await TestSupport.waitUntil("충돌이 풀리면 등록") { registrar.combos == [optionCommandC] }
        #expect(controller.status == .registered(optionCommandC))

        // 뷰어 핫키를 워크플로와 같은 조합으로 바꾸면 풀고 이유를 남긴다
        #expect(retries.count == 0, "처음부터 충돌이면 풀 것이 없어 워크플로를 다시 맞추지 않는다")
        settings.viewerHotkey = controlOptionV
        await TestSupport.waitUntil("충돌 → 해제") { registrar.combos.isEmpty }
        #expect(controller.status == .workflowConflict(controlOptionV, workflowName: "번역"))
        // 먼저 등록돼 있던 것을 풀었으므로 거절됐을 수 있는 워크플로 등록을 다시 시도하게 한다
        await TestSupport.waitUntil("워크플로 핫키 다시 맞춤") { retries.count == 1 }
    }

    /// 뷰어 핫키가 먼저 쥐고 있던 조합을 워크플로가 새로 켜면: 뷰어 쪽을 풀고 워크플로를 다시 맞춘다
    @Test func workflowEnabledLaterTakesOverTheCombo() async {
        controller.start()
        #expect(registrar.combos == [optionCommandC])
        planBox.plan = workflowPlan(optionCommandC)
        await TestSupport.waitUntil("뷰어 핫키 해제") { registrar.combos.isEmpty }
        await TestSupport.waitUntil("워크플로 다시 맞춤") { retries.count == 1 }
        #expect(controller.status == .workflowConflict(optionCommandC, workflowName: "번역"))
    }

    @Test func onlyArmedWorkflowHotkeysConflict() {
        // 꺼진 워크플로 핫키, 등록할 수 없는 핫키는 조합을 차지하지 않는다
        #expect(ClipboardHotkeyController.conflictingWorkflowName(for: optionCommandC, in: workflowPlan(optionCommandC, status: .disabled)) == nil)
        #expect(ClipboardHotkeyController.conflictingWorkflowName(for: optionCommandC, in: workflowPlan(optionCommandC, status: .unsupported("x"))) == nil)
        // 지금 앞 앱에서만 쉬는 것은 차지한다 (앱을 바꿀 때마다 뷰어 핫키가 붙었다 떨어지지 않게)
        #expect(ClipboardHotkeyController.conflictingWorkflowName(for: optionCommandC, in: workflowPlan(optionCommandC, status: .inactiveInFrontmostApp)) == "번역")
        #expect(ClipboardHotkeyController.conflictingWorkflowName(for: controlOptionV, in: workflowPlan(optionCommandC)) == nil)
    }

    @Test func osRefusalIsReported() async {
        registrar.refused = [optionCommandC]
        controller.start()
        #expect(registrar.combos.isEmpty)
        guard case .failed(let combo, let message) = controller.status else {
            Issue.record("거절은 실패 상태여야 한다: \(controller.status)")
            return
        }
        #expect(combo == optionCommandC)
        #expect(message == "다른 앱이 쓰는 조합")
        #expect(controller.failureText?.contains("다른 앱이 쓰는 조합") == true)

        settings.viewerHotkey = controlOptionV
        await TestSupport.waitUntil("다른 조합은 등록") { registrar.combos == [controlOptionV] }
        #expect(controller.failureText == nil)
    }

    @Test func unregistrableCombosAreNotSentToTheOS() {
        settings.viewerHotkey = HotkeyCombo(keyCode: 8, modifiers: [.function, .command])
        controller.start()
        #expect(registrar.registerCalls == 0)
        if case .failed = controller.status {} else { Issue.record("fn 조합은 실패 상태: \(controller.status)") }

        #expect(ClipboardHotkeyController.desiredStatus(hotkey: HotkeyCombo(keyCode: 8, modifiers: .shift), suspended: false, workflowPlan: HotkeyPlan())
            == .failed(HotkeyCombo(keyCode: 8, modifiers: .shift), message: CarbonHotkeyRegistrar.RegistrationError.needsModifier.errorDescription!))
        #expect(ClipboardHotkeyController.desiredStatus(hotkey: HotkeyCombo(keyCode: 122, modifiers: []), suspended: false, workflowPlan: HotkeyPlan())
            == .registered(HotkeyCombo(keyCode: 122, modifiers: [])), "F1 단독은 된다")
        #expect(ClipboardHotkeyController.desiredStatus(hotkey: nil, suspended: true, workflowPlan: HotkeyPlan()) == .off)
    }

    @Test func suspendsWhileRecording() async {
        controller.start()
        controller.setRecording(true)
        await TestSupport.waitUntil("녹화 중에는 해제") { registrar.combos.isEmpty }
        #expect(controller.status == .suspended)
        #expect(retries.workflowSuspensions == [true], "워크플로 핫키도 함께 푼다")
        controller.setRecording(false)
        await TestSupport.waitUntil("녹화가 끝나면 다시 등록") { registrar.combos == [optionCommandC] }
        #expect(retries.workflowSuspensions == [true, false])
    }

    @Test func pressOpensViewerAndPressAgainHides() {
        controller.start()
        registrar.press(optionCommandC)
        #expect(presenter.shown.count == 1)
        #expect(presenter.shown.first?.source == .clipboardHotkey)
        #expect(presenter.shown.first?.query == "clip ")
        #expect(controller.pressCount == 1)

        // 뷰어가 열린 채로(검색어를 더 쳐도) 다시 누르면 닫는다
        presenter.currentQuery = "clip 회의"
        registrar.press(optionCommandC)
        #expect(presenter.hideCount == 1)
        #expect(presenter.shown.count == 1)

        // 다른 검색 중에 누르면 뷰어로 바꾼다
        presenter.isVisible = true
        presenter.currentQuery = "safari"
        registrar.press(optionCommandC)
        #expect(presenter.shown.count == 2)
        #expect(presenter.hideCount == 1)

        // 첫 키워드를 바꾸면 그것으로 연다
        presenter.hide()
        settings.keywords = ["kb", "clip"]
        registrar.press(optionCommandC)
        #expect(presenter.shown.last?.query == "kb ")
    }

    @Test func pressWithForeignIDIsIgnored() {
        controller.start()
        registrar.onPress?(9999)
        #expect(presenter.shown.isEmpty)
        #expect(controller.pressCount == 0)
    }

    @Test func pressActionRules() {
        let keywords = ["clip", "cb", "clipboard"]
        #expect(ClipboardHotkeyController.pressAction(isVisible: false, query: "", keywords: keywords) == .open(query: "clip "))
        #expect(ClipboardHotkeyController.pressAction(isVisible: false, query: "clip", keywords: keywords) == .open(query: "clip "), "숨은 런처의 남은 글자는 보지 않는다")
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "clip", keywords: keywords) == .hide)
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "CB 사진", keywords: keywords) == .hide)
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "clipboard ", keywords: keywords) == .hide)
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "clipx", keywords: keywords) == .open(query: "clip "))
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "", keywords: keywords) == .open(query: "clip "))
        #expect(ClipboardHotkeyController.pressAction(isVisible: false, query: "", keywords: []) == .open(query: "clip "), "키워드가 비면 기본값")
        // 런처와 같은 파서로 판정: 앞 공백(파일 검색)·예약어 뒤의 키워드는 뷰어가 아니다
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: " clip", keywords: keywords) == .open(query: "clip "))
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "open clip", keywords: keywords) == .open(query: "clip "))
        #expect(ClipboardHotkeyController.pressAction(isVisible: true, query: "'clip", keywords: keywords) == .open(query: "clip "))
        #expect(ClipboardHotkeyController.isViewerQuery("Clip  회의", keywords: keywords))
        #expect(!ClipboardHotkeyController.isViewerQuery("", keywords: keywords))
    }

    @Test func clipboardHotkeyIsItsOwnUsageCategory() {
        #expect(LauncherController.Invocation.clipboardHotkey.usageCategory == .panelClipboardHotkey)
        #expect(UsageCategory.panelClipboardHotkey.rawValue == "panel.clipboardHotkey")
    }

    @Test func carbonRegistrarsUseDistinctSignatures() {
        #expect(CarbonHotkeyRegistrar().signature == CarbonHotkeyRegistrar.workflowSignature)
        #expect(CarbonHotkeyRegistrar(signature: CarbonHotkeyRegistrar.clipboardSignature).signature != CarbonHotkeyRegistrar.workflowSignature)
        // 핸들러 분기: ID 가 같아도 서명이 다르면 받지 않는다 (다음 핸들러로 넘긴다)
        let clipboardPress = EventHotKeyID(signature: CarbonHotkeyRegistrar.clipboardSignature, id: 1)
        let workflowPress = EventHotKeyID(signature: CarbonHotkeyRegistrar.workflowSignature, id: 1)
        #expect(CarbonHotkeyRegistrar.handles(clipboardPress, signature: CarbonHotkeyRegistrar.clipboardSignature))
        #expect(!CarbonHotkeyRegistrar.handles(clipboardPress, signature: CarbonHotkeyRegistrar.workflowSignature))
        #expect(CarbonHotkeyRegistrar.handles(workflowPress, signature: CarbonHotkeyRegistrar.workflowSignature))
        #expect(!CarbonHotkeyRegistrar.handles(workflowPress, signature: CarbonHotkeyRegistrar.clipboardSignature))
        #expect(!CarbonHotkeyRegistrar.handles(EventHotKeyID(signature: 0x4142_4344, id: 1), signature: CarbonHotkeyRegistrar.workflowSignature), "남의 앱 서명")
    }

    /// 종료 때 정리: 뷰어 핫키 해제 + 미리보기 임시 폴더 삭제 (applicationWillTerminate 가 부르는 함수)
    @Test func terminationReleasesHotkeyAndPreviewFiles() throws {
        controller.start()
        let history = ClipboardHistory(
            settings: settings, directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(), currentSource: { nil }
        )
        let folder = try TestSupport.makeTemporaryDirectory().appending(path: "ql", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ClipboardPreviewFiles(history: history, directory: folder)
        AppDelegate.releaseClipboardResources(hotkeys: controller, previewFiles: files)
        #expect(registrar.combos.isEmpty)
        #expect(controller.status == .stopped)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}

// MARK: - 녹화 칸

@Suite("HotkeyRecorder")
@MainActor
struct HotkeyRecorderTests {
    @Test(arguments: [
        // (키 코드, 수정키, 받아들인 조합 또는 nil)
        (8, AlfredModifiers([.option, .command]), Optional(HotkeyCombo(keyCode: 8, modifiers: [.option, .command]))),
        (9, AlfredModifiers([.control, .shift]), Optional(HotkeyCombo(keyCode: 9, modifiers: [.control, .shift]))),
        (49, AlfredModifiers.control, Optional(HotkeyCombo(keyCode: 49, modifiers: .control))),
        // F1 은 단독으로, NSEvent 가 저절로 붙이는 fn 표식은 지운다
        (122, AlfredModifiers.function, Optional(HotkeyCombo(keyCode: 122, modifiers: []))),
        (123, AlfredModifiers([.function, .command, .option]), Optional(HotkeyCombo(keyCode: 123, modifiers: [.command, .option]))),
        // ⌘Esc 는 수정키가 있어 조합으로 받는다
        (53, AlfredModifiers.command, Optional(HotkeyCombo(keyCode: 53, modifiers: .command))),
    ])
    func accepts(keyCode: Int, modifiers: AlfredModifiers, expected: HotkeyCombo?) {
        #expect(HotkeyRecorderRules.evaluate(keyCode: keyCode, modifiers: modifiers) == .accept(expected!))
    }

    @Test func rejectsAndCancels() {
        #expect(HotkeyRecorderRules.evaluate(keyCode: 53, modifiers: []) == .cancel, "Esc 는 취소")
        #expect(HotkeyRecorderRules.evaluate(keyCode: 8, modifiers: []) == .reject(HotkeyRecorderRules.modifierMessage), "C 단독")
        #expect(HotkeyRecorderRules.evaluate(keyCode: 8, modifiers: .shift) == .reject(HotkeyRecorderRules.modifierMessage), "⇧C")
        #expect(HotkeyRecorderRules.evaluate(keyCode: 125, modifiers: .function) == .reject(HotkeyRecorderRules.modifierMessage), "↓ 단독")
        #expect(HotkeyRecorderRules.evaluate(keyCode: 8, modifiers: [.function, .command]) == .reject(HotkeyRecorderRules.functionMessage), "fn⌘C")
        #expect(HotkeyRecorderRules.evaluate(keyCode: 0, modifiers: .function) == .reject(HotkeyRecorderRules.functionMessage), "fnA")
    }

    @Test func warningsForWorkflowAndSystemShortcuts() {
        let trigger = AlfredHotkeyTrigger(keyCode: 8, modifiers: [.option, .command])
        let plan = HotkeyPlan(entries: [HotkeyPlanEntry(
            candidate: HotkeyCandidate(workflowID: "w", workflowName: "색 고르기", objectUID: "o", trigger: trigger), status: .registered
        )])
        let warnings = HotkeyRecorderRules.warnings(for: optionCommandC, workflowPlan: plan)
        #expect(warnings.count == 1)
        #expect(warnings.first?.contains("색 고르기") == true)
        #expect(HotkeyRecorderRules.warnings(for: optionCommandC, workflowPlan: HotkeyPlan()).isEmpty)
        // ⌘Space(Spotlight) 같은 시스템 단축키는 경고만 (막지 않는다)
        let spotlight = HotkeyCombo(keyCode: 49, modifiers: .command)
        let spotlightWarnings = HotkeyRecorderRules.warnings(for: spotlight, workflowPlan: HotkeyPlan())
        #expect(spotlightWarnings.count == 1)
        #expect(spotlightWarnings.first?.contains("Spotlight") == true)
        #expect(HotkeyRecorderRules.evaluate(keyCode: 49, modifiers: .command) == .accept(spotlight))
    }

    @Test func recorderStopsOnAcceptAndCancelKeepsGoingOnReject() {
        let recorder = HotkeyRecorder()
        var recorded: [HotkeyCombo] = []
        var transitions: [Bool] = []
        recorder.onRecord = { recorded.append($0) }
        recorder.onRecordingChange = { transitions.append($0) }

        recorder.start()
        #expect(recorder.isRecording)
        recorder.handle(keyCode: 8, modifiers: [])
        #expect(recorder.isRecording, "거부한 키 뒤에도 녹화는 계속")
        #expect(recorder.message == HotkeyRecorderRules.modifierMessage)
        recorder.handle(keyCode: 9, modifiers: [.control, .option])
        #expect(!recorder.isRecording)
        #expect(recorder.message == nil)
        #expect(recorded == [controlOptionV])

        recorder.start()
        recorder.handle(keyCode: 53, modifiers: [])
        #expect(!recorder.isRecording)
        #expect(recorded.count == 1, "Esc 는 저장하지 않는다")
        #expect(transitions == [true, false, true, false])
        recorder.stop()
        #expect(transitions.count == 4, "이미 멈췄으면 알리지 않는다")
    }

    /// 녹화가 창 key 상실·창 닫힘·앱 비활성화로 끝난다 (뷰어·워크플로 핫키가 죽은 채 남지 않게)
    @Test(arguments: ["resignKey", "close", "appResign"])
    func recordingEndsWhenFocusIsLost(trigger: String) {
        let center = NotificationCenter()
        let recorder = HotkeyRecorder(notificationCenter: center)
        var transitions: [Bool] = []
        recorder.onRecordingChange = { transitions.append($0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false

        recorder.start(in: window)
        #expect(recorder.recordingWindow === window)
        // 다른 창의 알림은 녹화를 끝내지 않는다
        center.post(name: NSWindow.didResignKeyNotification, object: other)
        center.post(name: NSWindow.willCloseNotification, object: other)
        #expect(recorder.isRecording)

        switch trigger {
        case "resignKey": center.post(name: NSWindow.didResignKeyNotification, object: window)
        case "close": center.post(name: NSWindow.willCloseNotification, object: window)
        default: center.post(name: NSApplication.didResignActiveNotification, object: nil)
        }
        #expect(!recorder.isRecording)
        #expect(recorder.recordingWindow == nil)
        #expect(transitions == [true, false])
        // 관찰을 풀었으므로 같은 알림이 다시 와도 아무 일도 없다
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        #expect(transitions == [true, false])
    }

    /// 녹화 칸 줄(녹화·취소 버튼) 안의 마우스 누름은 녹화를 끝내지 않는다 (버튼 동작이 끄고 켠다). 밖이면 끝낸다.
    @Test func clicksInsideTheRecorderRowAreLeftToTheButtons() {
        let recorder = HotkeyRecorder(notificationCenter: NotificationCenter())
        var transitions: [Bool] = []
        recorder.onRecordingChange = { transitions.append($0) }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 200, y: 100, width: 150, height: 24))
        window.contentView?.addSubview(anchor)
        recorder.anchorView = anchor
        let other = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false

        recorder.start(in: window)
        recorder.handleMouseDown(in: window, at: NSPoint(x: 250, y: 110))
        #expect(recorder.isRecording, "녹화 칸 줄 안: 버튼 동작에 맡긴다")
        recorder.handleMouseDown(in: other, at: NSPoint(x: 250, y: 110))
        #expect(!recorder.isRecording, "다른 창의 같은 좌표는 줄 밖이다")

        recorder.start(in: window)
        recorder.handleMouseDown(in: window, at: NSPoint(x: 20, y: 20))
        #expect(!recorder.isRecording, "같은 창의 다른 칸")
        // 녹화 중이 아니면 아무 일도 하지 않는다
        recorder.handleMouseDown(in: window, at: NSPoint(x: 20, y: 20))
        #expect(transitions == [true, false, true, false])
    }

    @Test func keyRoutingWhileRecording() {
        #expect(HotkeyRecorderRouting.keyAction(eventWindowNumber: 7, recordingWindowNumber: 7, isRepeat: false) == .record)
        #expect(HotkeyRecorderRouting.keyAction(eventWindowNumber: 7, recordingWindowNumber: 7, isRepeat: true) == .swallow)
        #expect(HotkeyRecorderRouting.keyAction(eventWindowNumber: 9, recordingWindowNumber: 7, isRepeat: false) == .passThrough, "런처 패널 등 다른 창의 입력")
        #expect(HotkeyRecorderRouting.keyAction(eventWindowNumber: nil, recordingWindowNumber: 7, isRepeat: false) == .passThrough)
        #expect(HotkeyRecorderRouting.keyAction(eventWindowNumber: 9, recordingWindowNumber: nil, isRepeat: false) == .record, "시작할 때 key 창이 없었으면 앱의 키를 모두 받는다")
    }

    /// 녹화 칸이 든 설정 섹션이 창 없이 배치된다 (가짜 registrar 컨트롤러)
    @Test func clipboardSectionWithRecorderLaysOut() throws {
        let history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(),
            currentSource: { nil }
        )
        let controller = ClipboardHotkeyController(
            settings: history.settings, registrar: FakeHotkeyRegistrar(), workflowPlan: { HotkeyPlan() },
            retryWorkflowHotkeys: {}, suspendWorkflowHotkeys: { _ in }
        )
        history.settings.keywords = ["clip", "g"]
        let view = NSHostingView(rootView: Form {
            ClipboardSettingsSection(history: history, hotkeys: controller, otherKeywordOwners: { [("웹 검색", ["g"])] })
        }.formStyle(.grouped))
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 900)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.height > 0)
    }
}
