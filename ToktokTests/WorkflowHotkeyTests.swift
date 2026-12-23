import AppKit
import Carbon.HIToolbox
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// Carbon 대신 등록만 기록하는 가짜. `press(_:)` 로 눌림을 흉내 낸다.
@MainActor
final class FakeHotkeyRegistrar: HotkeyRegistrar {
    var onPress: ((UInt32) -> Void)?
    private(set) var registered: [UInt32: HotkeyCombo] = [:]
    /// OS 가 거절하는 조합 (다른 앱이 이미 가진 경우 흉내)
    var refused: Set<HotkeyCombo> = []
    private(set) var registerCalls = 0

    struct Refused: LocalizedError {
        var errorDescription: String? { "다른 앱이 쓰는 조합" }
    }

    func register(_ combo: HotkeyCombo, id: UInt32) throws {
        registerCalls += 1
        if refused.contains(combo) { throw Refused() }
        registered[id] = combo
    }

    func unregister(id: UInt32) {
        registered[id] = nil
    }

    var combos: Set<HotkeyCombo> { Set(registered.values) }

    func id(of combo: HotkeyCombo) -> UInt32? {
        registered.first(where: { $0.value == combo })?.key
    }

    func press(_ combo: HotkeyCombo) {
        guard let id = registered.first(where: { $0.value == combo })?.key else {
            Issue.record("등록되지 않은 조합: \(combo.displayString())")
            return
        }
        onPress?(id)
    }
}

/// 테스트가 바꾸는 "맨 앞 앱"
@MainActor
final class FrontmostBox {
    var bundleID: String?

    init(_ bundleID: String?) {
        self.bundleID = bundleID
    }
}

/// WorkflowHotkeyController: 켜진 워크플로의 핫키를 계획대로 등록·해제하고, 눌리면 인자를 정해 체인을 돌린다. Carbon 은 가짜로 바꾼다.
/// 앞 앱은 `front` 로 주입하고, 앱 활성화 알림은 이 테스트 전용 알림 센터(`workspace`)로 보낸다.
@Suite("WorkflowHotkeys")
@MainActor
final class WorkflowHotkeyTests {
    private let env: WorkflowTestEnvironment
    private let store: WorkflowStore
    private let registrar = FakeHotkeyRegistrar()
    private let controller: WorkflowHotkeyController
    private let alpha: InstalledWorkflow
    private let beta: InstalledWorkflow
    private let gamma: InstalledWorkflow
    private let output: URL
    private let front: FrontmostBox
    private let workspace = NotificationCenter()

    private let optionCommandK = HotkeyCombo(keyCode: 40, modifiers: [.command, .option])
    private let commandSpace = HotkeyCombo(keyCode: 49, modifiers: .command)
    private let controlOptionB = HotkeyCombo(keyCode: 11, modifiers: [.control, .option])
    private let optionCommandG = HotkeyCombo(keyCode: 5, modifiers: [.command, .option])
    private let bareSpace = HotkeyCombo(keyCode: 49, modifiers: [])
    private let shiftCommandD = HotkeyCombo(keyCode: 2, modifiers: [.command, .shift])
    /// 어느 픽스처의 관련 앱도 아닌 앞 앱
    private static let elsewhere = "com.example.elsewhere"

    init() throws {
        let env = try WorkflowTestEnvironment()
        try env.write(WorkflowFixtures.hotkeyAlpha(env))
        try env.write(WorkflowFixtures.hotkeyBeta(env), to: .toktok)
        try env.write(WorkflowFixtures.hotkeyGamma(env))
        let store = env.makeStore()
        let alpha = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.hotkeyAlphaDir)"))
        let beta = try #require(store.workflow(id: "toktok:\(WorkflowFixtures.hotkeyBetaDir)"))
        let gamma = try #require(store.workflow(id: "alfred:\(WorkflowFixtures.hotkeyGammaDir)"))
        let output = env.outputFile("hotkeys.txt")
        for workflow in [alpha, beta, gamma] {
            store.setVariable("OUT", value: output.path, for: workflow)
        }
        let front = FrontmostBox(Self.elsewhere)
        self.env = env
        self.store = store
        self.alpha = alpha
        self.beta = beta
        self.gamma = gamma
        self.output = output
        self.front = front
        controller = WorkflowHotkeyController(
            store: store, engine: WorkflowEngine(store: store), registrar: registrar,
            frontmostBundleID: { front.bundleID }, workspaceCenter: workspace
        )
        controller.start()
    }

    deinit {
        env.cleanup()
    }

    private var lines: [String]? { env.lines(of: output) }

    private func alphaID(_ uid: String) -> String { HotkeyCandidate.id(workflowID: alpha.id, objectUID: uid) }
    private func betaID(_ uid: String) -> String { HotkeyCandidate.id(workflowID: beta.id, objectUID: uid) }
    private func gammaID(_ uid: String) -> String { HotkeyCandidate.id(workflowID: gamma.id, objectUID: uid) }

    /// 앞 앱을 바꾸고 활성화 알림을 보낸다 (실제 NSWorkspace 알림 대신 이 테스트의 알림 센터로)
    private func activate(_ bundleID: String?) {
        front.bundleID = bundleID
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    private func enableGamma() async {
        store.setEnabled(true, for: gamma)
        await TestSupport.waitUntil("gamma 계획") { self.controller.plan.entries(workflowID: self.gamma.id).count == 4 }
    }

    private func enable(_ workflow: InstalledWorkflow, expectedCombos: Set<HotkeyCombo>) async {
        store.setEnabled(true, for: workflow)
        await TestSupport.waitUntil("\(workflow.name) 핫키 등록") { self.registrar.combos == expectedCombos }
    }

    // MARK: - 등록

    @Test func nothingIsRegisteredWhileWorkflowsAreOff() {
        #expect(controller.isRunning)
        #expect(controller.plan.entries.isEmpty)
        #expect(registrar.registered.isEmpty)
    }

    @Test func enablingWorkflowRegistersItsConfiguredHotkeys() async throws {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        #expect(controller.plan.entries.map(\.id) == [alphaID("hk1"), alphaID("hk2")])
        #expect(controller.plan.entries.allSatisfy { $0.isRegistered })
        #expect(controller.registeredCombos.count == 2)

        // ⌘Space 는 Spotlight 와 겹친다고 경고하되 등록은 한다
        let space = try #require(controller.plan.entry(id: alphaID("hk2")))
        #expect(space.systemConflict?.name == "Spotlight")
        #expect(space.hasConflict)
        #expect(controller.plan.entry(id: alphaID("hk1"))?.hasConflict == false)
        #expect(controller.registrationFailures.isEmpty)

        store.setEnabled(false, for: alpha)
        await TestSupport.waitUntil("해제") { self.registrar.registered.isEmpty }
        #expect(controller.plan.entries.isEmpty)
    }

    @Test func duplicateComboRegistersFirstWorkflowOnly() async throws {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        store.setEnabled(true, for: beta)
        await TestSupport.waitUntil("beta 계획") { self.controller.plan.entries.count == 5 }
        // Alpha 가 이름순으로 먼저라 ⌥⌘K 는 Alpha 것만 등록된다. Beta 의 ⌃⌥B 는 관련 앱이 앞에 없어 빠지고, 미설정 hk4 는 제외.
        #expect(registrar.combos == [optionCommandK, commandSpace])
        #expect(controller.plan.entry(id: betaID("hk3"))?.status == .inactiveInFrontmostApp)
        let betaK = try #require(controller.plan.entry(id: betaID("hk1")))
        #expect(betaK.status == .duplicate(candidateID: alphaID("hk1"), workflowName: "Hotkey Alpha"))
        #expect(betaK.sharedWith == ["Hotkey Alpha"])
        #expect(controller.plan.entry(id: alphaID("hk1"))?.sharedWith == ["Hotkey Beta"])
        #expect(controller.plan.entry(id: betaID("hk4"))?.status == .unconfigured)
        #expect(controller.plan.entries(workflowID: beta.id).count == 3)

        // Alpha 의 ⌥⌘K 를 끄면 Beta 것이 등록된다
        store.setHotkeyEnabled(false, id: alphaID("hk1"))
        await TestSupport.waitUntil("beta ⌥⌘K 등록") { self.controller.plan.entry(id: self.betaID("hk1"))?.status == .registered }
        #expect(controller.plan.entry(id: alphaID("hk1"))?.status == .disabled)
        #expect(controller.plan.entry(id: betaID("hk1"))?.sharedWith.isEmpty == true, "꺼진 것은 중복에 세지 않는다")
        #expect(registrar.combos == [optionCommandK, commandSpace])
        #expect(!store.isHotkeyEnabled(id: alphaID("hk1")))
        #expect(env.defaults.stringArray(forKey: "workflows.hotkeys.disabled") == [alphaID("hk1")])
        #expect(controller.registeredCombos.count == 2, "⌥⌘K 는 Beta 것으로 바뀌어 한 번만 등록된다")

        store.setHotkeyEnabled(true, id: alphaID("hk1"))
        await TestSupport.waitUntil("alpha ⌥⌘K 복귀") { self.controller.plan.entry(id: self.alphaID("hk1"))?.status == .registered }
    }

    @Test func globalSwitchUnregistersEverything() async {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        store.hotkeysEnabled = false
        await TestSupport.waitUntil("전체 끄기") { self.registrar.registered.isEmpty }
        #expect(controller.plan.entries.allSatisfy { $0.status == .disabled })
        #expect(env.defaults.bool(forKey: "workflows.hotkeys.enabled") == false)
        #expect(env.makeStore().hotkeysEnabled == false, "설정이 저장된다")

        store.hotkeysEnabled = true
        await TestSupport.waitUntil("전체 켜기") { self.registrar.combos == [self.optionCommandK, self.commandSpace] }
    }

    /// 설정 창이 핫키를 녹화하는 동안(클립보드 뷰어 핫키 녹화 칸): 계획은 두고 등록만 모두 풀었다가 끝나면 다시 등록
    @Test func suspensionWhileRecordingReleasesAndRestoresRegistrations() async {
        registrar.refused = [commandSpace]
        await enable(alpha, expectedCombos: [optionCommandK])
        let plan = controller.plan
        let failures = controller.registrationFailures
        #expect(failures[alphaID("hk2")] == "다른 앱이 쓰는 조합")
        controller.isSuspended = true
        await TestSupport.waitUntil("녹화 중 해제") { self.registrar.registered.isEmpty }
        #expect(controller.plan == plan, "계획(설정 창 상태)은 그대로")
        #expect(controller.registrationFailures == failures, "등록 실패 기록도 그대로 (재개 때 새 실패로 다시 알리지 않게)")
        // 녹화 중 앞 앱이 바뀌어도 등록하지 않는다
        activate("com.apple.Safari")
        #expect(registrar.registered.isEmpty)

        registrar.refused = []
        controller.isSuspended = false
        await TestSupport.waitUntil("녹화 끝 → 다시 등록") { self.registrar.combos == [self.optionCommandK, self.commandSpace] }
        #expect(controller.registrationFailures.isEmpty, "재개 때 다시 시도해 이번엔 받아들여졌다")
    }

    @Test func refusedRegistrationIsReported() async {
        registrar.refused = [commandSpace]
        await enable(alpha, expectedCombos: [optionCommandK])
        #expect(controller.registrationFailures[alphaID("hk2")] == "다른 앱이 쓰는 조합")
        #expect(controller.plan.entry(id: alphaID("hk2"))?.status == .registered, "계획상으로는 등록 대상이었다")
    }

    @Test func stopUnregistersAndClearsPlan() async {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        controller.stop()
        #expect(registrar.registered.isEmpty)
        #expect(controller.plan.entries.isEmpty)
        #expect(!controller.isRunning)
    }

    // MARK: - 눌림

    @Test func pressRunsChainWithTextOrEmptyArgument() async {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        registrar.press(optionCommandK)
        await TestSupport.waitUntil(timeout: .seconds(5), "고정 텍스트 체인") { self.lines == ["alpha:alpha"] }
        #expect(controller.lastPressedID == alphaID("hk1"))

        registrar.press(commandSpace)
        await TestSupport.waitUntil(timeout: .seconds(5), "인자 없는 체인") { self.lines == ["alpha:alpha", "alpha:"] }
        #expect(controller.lastPressedID == alphaID("hk2"))
    }

    @Test func pressOfDuplicateGoesToFirstWorkflow() async {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        store.setEnabled(true, for: beta)
        await TestSupport.waitUntil("beta 계획") { self.controller.plan.entries.count == 5 }
        registrar.press(optionCommandK)
        await TestSupport.waitUntil(timeout: .seconds(5), "alpha 체인") { self.lines == ["alpha:alpha"] }
    }

    @Test func relatedAppsGateRegistersOnlyWhileTheAppIsFrontmost() async throws {
        await enable(beta, expectedCombos: [optionCommandK])
        // 관련 앱(com.example.nobody)이 앞에 없으니 ⌃⌥B 는 등록하지 않는다: 다른 앱에서 그 키를 삼키지 않는다
        #expect(!registrar.combos.contains(controlOptionB))
        #expect(controller.plan.entry(id: betaID("hk3"))?.status == .inactiveInFrontmostApp)
        #expect(controller.plan.entry(id: betaID("hk3"))?.isArmed == true)

        activate("com.example.nobody")
        await TestSupport.waitUntil("관련 앱이 앞에 오면 등록") { self.registrar.combos == [self.optionCommandK, self.controlOptionB] }
        registrar.press(controlOptionB)
        await TestSupport.waitUntil(timeout: .seconds(5), "gated 체인") { self.lines == ["beta:gated"] }
        #expect(controller.lastPressedID == betaID("hk3"))

        // 알림이 오기 전에 눌림이 먼저 오는 경쟁: 등록은 남아 있어도 눌림 쪽 가드가 막는다.
        // 막힌 눌림 바로 뒤에 관련 앱 규칙이 없는 ⌥⌘K 를 눌러, 그 체인이 끝난 것(양성 신호)을 본 뒤에 막힌 ⌃⌥B 의 줄이 없는지 확인한다.
        // 두 핫키는 같은 Run Script("save")로 이어지고 Run Script 는 차례로 돌므로, ⌃⌥B 체인이 새어 나갔다면 그 줄이 "beta:beta" 보다 먼저 남는다
        front.bundleID = Self.elsewhere
        registrar.press(controlOptionB)
        registrar.press(optionCommandK)
        #expect(controller.lastPressedID == betaID("hk1"))
        await TestSupport.waitUntil(timeout: .seconds(5), "beta 체인") { self.lines?.contains("beta:beta") == true }
        #expect(lines == ["beta:gated", "beta:beta"], "앞 앱이 관련 앱이 아니면 ⌃⌥B 체인은 돌지 않는다")

        controller.frontmostDidChange()
        #expect(registrar.combos == [optionCommandK], "앱이 바뀌면 다시 빠진다")
        registrar.press(optionCommandK)
        await TestSupport.waitUntil(timeout: .seconds(5), "beta 체인 한 번 더") { self.lines == ["beta:gated", "beta:beta", "beta:beta"] }
    }

    // MARK: - 등록하지 않는 핫키 (HOTKEY-2, HOTKEY-1)

    @Test func openAlfredWindowAndBareKeyHotkeysAreNotRegistered() async throws {
        await enableGamma()
        #expect(!registrar.combos.contains(optionCommandG), "모르는 동작의 핫키는 키를 삼키지 않게 등록하지 않는다")
        #expect(!registrar.combos.contains(bareSpace), "수정키 없는 Space 는 등록하지 않는다")
        #expect(registrar.registered.isEmpty, "⇧⌘D 둘은 관련 앱이 앞에 없어 빠진다")
        for uid in ["hk5", "hk6"] {
            let entry = try #require(controller.plan.entry(id: gammaID(uid)))
            guard case .unsupported = entry.status else {
                Issue.record("\(uid) 는 unsupported 여야 한다: \(entry.status)")
                continue
            }
            #expect(!entry.isArmed)
        }
        #expect(registrar.registerCalls == 0, "registrar 까지 가지도 않는다")
    }

    // MARK: - 같은 조합을 앱별로 나눠 쓰기 (HOTKEY-5)

    @Test func appSplitComboFollowsFrontmostApp() async throws {
        await enableGamma()
        let xcodeEntry = try #require(controller.plan.entry(id: gammaID("hk7")))
        #expect(xcodeEntry.isSplitByApp)
        #expect(!xcodeEntry.hasConflict, "앱별로 나뉜 같은 조합은 충돌이 아니다")

        activate(WorkflowFixtures.gammaSafariApp)
        await TestSupport.waitUntil("Safari 쪽 등록") { self.controller.plan.entry(id: self.gammaID("hk8"))?.status == .registered }
        #expect(registrar.combos == [shiftCommandD])
        #expect(registrar.registered.count == 1, "같은 조합은 한 번만 등록한다")
        registrar.press(shiftCommandD)
        await TestSupport.waitUntil(timeout: .seconds(5), "safari 체인") { self.lines == ["gamma:safari"] }
        #expect(controller.lastPressedID == gammaID("hk8"))

        activate(WorkflowFixtures.gammaXcodeApp)
        await TestSupport.waitUntil("Xcode 쪽 등록") { self.controller.plan.entry(id: self.gammaID("hk7"))?.status == .registered }
        #expect(controller.plan.entry(id: gammaID("hk8"))?.status == .inactiveInFrontmostApp)
        #expect(registrar.registered.count == 1)
        registrar.press(shiftCommandD)
        await TestSupport.waitUntil(timeout: .seconds(5), "xcode 체인") { self.lines == ["gamma:safari", "gamma:xcode"] }
        #expect(controller.lastPressedID == gammaID("hk7"))

        activate("com.other")
        await TestSupport.waitUntil("둘 다 빠짐") { self.registrar.registered.isEmpty }
    }

    @Test func frontmostChangeOnlyTouchesChangedRegistrations() async throws {
        await enable(alpha, expectedCombos: [optionCommandK, commandSpace])
        await enableGamma()
        let alphaIDs = try [#require(registrar.id(of: optionCommandK)), #require(registrar.id(of: commandSpace))]
        let callsBefore = registrar.registerCalls

        activate(WorkflowFixtures.gammaSafariApp)
        await TestSupport.waitUntil("Safari 쪽 등록") { self.registrar.combos.contains(self.shiftCommandD) }
        activate(WorkflowFixtures.gammaXcodeApp)
        await TestSupport.waitUntil("Xcode 쪽 등록") { self.controller.plan.entry(id: self.gammaID("hk7"))?.status == .registered }
        activate(Self.elsewhere)
        activate(Self.elsewhere)
        await TestSupport.waitUntil("다시 빠짐") { !self.registrar.combos.contains(self.shiftCommandD) }

        #expect(registrar.registerCalls - callsBefore == 2, "바뀐 ⇧⌘D 만 두 번 등록했다 (같은 앞 앱 알림은 아무것도 하지 않는다)")
        #expect(registrar.id(of: optionCommandK) == alphaIDs[0], "관련 없는 등록은 풀었다 다시 하지 않는다")
        #expect(registrar.id(of: commandSpace) == alphaIDs[1])
    }

    @Test func stopRemovesActivationObserver() async {
        await enableGamma()
        controller.stop()
        // 양성 신호: 같은 알림 센터·같은 큐(.main)에 건 관찰자가 알림을 받았다. 멈춘 컨트롤러의 관찰자가 남아 있었다면 먼저 걸렸으니 이미 불렸다.
        let delivered = ActivationProbe()
        let probe = workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            delivered.count += 1
        }
        defer { workspace.removeObserver(probe) }
        activate(WorkflowFixtures.gammaSafariApp)
        await TestSupport.waitUntil("활성화 알림 전달") { delivered.count == 1 }
        #expect(registrar.registered.isEmpty)
        #expect(controller.plan.entries.isEmpty)

        controller.start()
        await TestSupport.waitUntil("다시 시작하면 지금 앞 앱 기준") { self.registrar.combos == [self.shiftCommandD] }
    }

    @Test func hotkeyArgumentKindsResolve() async {
        #expect(await HotkeyArgumentResolver.resolve(AlfredHotkeyTrigger(argument: 0)) == "")
        #expect(await HotkeyArgumentResolver.resolve(AlfredHotkeyTrigger(argument: 3, argumentText: "fixed")) == "fixed")
        // 선택 텍스트는 손쉬운 사용 API 가 필요하다. 권한이 없으면 빈 문자열, 있으면 앞 앱의 선택(테스트 환경에서는 보통 없음) — 비어 있는지만 본다
        if !AccessibilityPermission.isTrusted {
            #expect(await HotkeyArgumentResolver.resolve(AlfredHotkeyTrigger(argument: 1)) == "")
        }
    }

    // MARK: - Carbon 등록 방어선·문구 (HOTKEY-1, HOTKEY-3)

    @Test func carbonRegistrarRefusesBareAndFunctionCombosBeforeCallingCarbon() {
        let carbon = CarbonHotkeyRegistrar()
        #expect(throws: CarbonHotkeyRegistrar.RegistrationError.needsModifier) {
            try carbon.register(HotkeyCombo(keyCode: 49, modifiers: []), id: 9_001)
        }
        #expect(throws: CarbonHotkeyRegistrar.RegistrationError.needsModifier) {
            try carbon.register(HotkeyCombo(keyCode: 0, modifiers: .shift), id: 9_002)
        }
        #expect(throws: CarbonHotkeyRegistrar.RegistrationError.functionModifier) {
            try carbon.register(HotkeyCombo(keyCode: 40, modifiers: [.command, .function]), id: 9_003)
        }
    }

    @Test func registrationErrorWordingIsAboutToktokItself() throws {
        // OS 는 같은 프로세스 안의 중복만 거절한다. 다른 앱과의 충돌을 뜻하는 문구면 안 된다.
        let exists = try #require(CarbonHotkeyRegistrar.RegistrationError.osStatus(OSStatus(eventHotKeyExistsErr)).errorDescription)
        #expect(!exists.contains("다른 앱"))
        #expect(!exists.contains("시스템"))
        #expect(exists.contains("톡톡 안에서"))
        #expect(CarbonHotkeyRegistrar.RegistrationError.osStatus(-50).errorDescription == "등록 실패 (OSStatus -50)")
    }

    // MARK: - 로그 (HOTKEY-9)

    @Test func hotkeyLogOmitsArgument() {
        let message = WorkflowHotkeyLog.run(workflowName: "W", objectUID: "ABCDEFGH-1234", arg: "hunter2-secret", connectionCount: 1)
        #expect(!message.contains("hunter2"))
        #expect(message.contains("argLength=14"))
        #expect(message.contains("ABCDEFGH"))
        #expect(!message.contains("-1234"))
    }

    @Test func carbonModifierBitsMapFromNSEventBits() {
        #expect(CarbonHotkeyRegistrar.carbonModifiers([]) == 0)
        #expect(CarbonHotkeyRegistrar.carbonModifiers(.command) == 256)
        #expect(CarbonHotkeyRegistrar.carbonModifiers(.shift) == 512)
        #expect(CarbonHotkeyRegistrar.carbonModifiers(.option) == 2048)
        #expect(CarbonHotkeyRegistrar.carbonModifiers(.control) == 4096)
        #expect(CarbonHotkeyRegistrar.carbonModifiers([.command, .option, .control, .shift]) == 256 + 512 + 2048 + 4096)
        #expect(CarbonHotkeyRegistrar.carbonModifiers(.function) == 0, "fn 은 Carbon 비트가 없다")
    }

    // MARK: - 저장소 후보

    @Test func storeCandidatesFollowEnabledWorkflowsAndSwitches() {
        #expect(store.hotkeyCandidates.isEmpty)
        store.setEnabled(true, for: beta)
        let candidates = store.hotkeyCandidates
        #expect(candidates.map(\.objectUID) == ["hk1", "hk3", "hk4"])
        #expect(candidates.allSatisfy { $0.isEnabled })
        #expect(candidates[1].trigger.relatedApps == ["com.example.nobody"])
        #expect(candidates[1].trigger.relatedAppsMode == 1)
        #expect(candidates[2].trigger.combo == nil)

        store.setHotkeyEnabled(false, id: betaID("hk1"))
        #expect(store.hotkeyCandidates.map(\.isEnabled) == [false, true, true])
        store.hotkeysEnabled = false
        #expect(store.hotkeyCandidates.allSatisfy { !$0.isEnabled })
    }
}

/// SelectedTextCapture 의 ⌘C 대체 경로: 이름 붙은 보드와 가짜 ⌘C 로 클립보드 복원·직렬화·기록 제외를 본다 (실제 키 이벤트·일반 보드는 쓰지 않는다).
/// 캡처는 전역으로 한 번에 하나씩 돌므로 이 스위트는 차례로 돌린다.
@Suite("SelectedTextCapture", .serialized)
@MainActor
struct SelectedTextCaptureTests {
    let board = ClipboardFixture.makePasteboard()

    init() {
        board.clearContents()
        board.setString("ORIGINAL", forType: .string)
    }

    /// `delay` 뒤에 앞 앱이 선택을 복사한 것처럼 보드에 쓴다
    private func fakeCopy(after delay: Duration, text: String = "SELECTION") -> @MainActor () -> Bool {
        let board = self.board
        return {
            Task { @MainActor in
                try? await Task.sleep(for: delay)
                board.clearContents()
                board.setString(text, forType: .string)
            }
            return true
        }
    }

    private func capture(after delay: Duration, noteSelfWrite: @escaping @MainActor () -> Void = {}) async -> String? {
        await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: fakeCopy(after: delay),
            timeout: .milliseconds(300), lateRestoreWindow: .seconds(1), noteSelfWrite: noteSelfWrite
        )
    }

    private var boardText: String? { board.string(forType: .string) }

    /// 앞 캡처의 늦은 복원 감시가 끝날 때까지 기다린다 (고정 시간 대신 양성 신호). 캡처는 한 번에 하나씩 돌고 다음 캡처는 앞 감시가
    /// 끝난 뒤에 시작하므로, 보드를 건드리지 않는 캡처(⌘C 를 보내지 못한 경우: 스냅샷만 읽고 nil)가 돌아오면 앞 감시는 되돌렸거나,
    /// 건드리지 않기로 했거나, 취소됐거나, 창이 닫혔다. 그 뒤에 보드를 확인한다.
    private func waitForLateRestoreWatchToEnd() async {
        let text = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: { false }, timeout: .milliseconds(100), lateRestoreWindow: .milliseconds(100), noteSelfWrite: {}
        )
        #expect(text == nil, "⌘C 를 보내지 못한 캡처는 보드를 건드리지 않는다")
    }

    @Test func fastCopyReturnsSelectionAndRestoresClipboard() async {
        defer { board.releaseGlobally() }
        #expect(await capture(after: .milliseconds(30)) == "SELECTION")
        #expect(boardText == "ORIGINAL")
        #expect(board.types?.contains(ToktokSelfWrite.type) == true, "되돌린 보드에 자기 쓰기 표식 (다른 톡톡 인스턴스도 기록하지 않게)")
    }

    @Test func lateCopyIsRestoredAfterTimeout() async throws {
        defer { board.releaseGlobally() }
        #expect(await capture(after: .milliseconds(450)) == nil, "시간 안에 안 바뀌면 nil")
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "ORIGINAL", "늦게 처리된 ⌘C 결과를 되돌린다")
    }

    @Test func clipboardChangedTwiceAfterTimeoutIsLeftAlone() async throws {
        defer { board.releaseGlobally() }
        let board = self.board
        let send: @MainActor () -> Bool = {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                board.clearContents()
                board.setString("SELECTION", forType: .string)
                board.clearContents()
                board.setString("USER COPY", forType: .string)
            }
            return true
        }
        let text = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: send, timeout: .milliseconds(300), lateRestoreWindow: .seconds(1), noteSelfWrite: {}
        )
        #expect(text == nil)
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "USER COPY", "그 사이 사용자가 복사했을 수 있으면 건드리지 않는다")
    }

    @Test func backToBackCapturesDoNotSeeEachOther() async throws {
        defer { board.releaseGlobally() }
        let first = Task { await capture(after: .milliseconds(150)) }
        try await Task.sleep(for: .milliseconds(120))
        let second = Task { await capture(after: .milliseconds(150)) }
        let results = [await first.value, await second.value]
        #expect(results == ["SELECTION", "SELECTION"], "두 번째가 첫 복원(원래 내용)을 선택으로 받지 않는다")
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "ORIGINAL")
    }

    @Test func nextCaptureWaitsForLateRestoreWatch() async throws {
        defer { board.releaseGlobally() }
        #expect(await capture(after: .milliseconds(450)) == nil)
        // 늦은 복원 감시 중에 다음 캡처가 오면 그 감시가 끝난 뒤 스냅샷을 찍는다 (원래 내용을 지킨다)
        #expect(await capture(after: .milliseconds(30)) == "SELECTION")
        #expect(boardText == "ORIGINAL")
        // 첫 ⌘C 가 늦게 처리돼도 결국 원래 내용이 남는다
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "ORIGINAL")
    }

    /// E-hotkeys-1: 늦은 복원 감시 중에 톡톡이 보드에 쓰면(같은 눌림의 워크플로 Copy to Clipboard, 기록 붙여넣기 등, 자기 쓰기 알림 동반)
    /// 그 쓰기를 늦게 처리된 ⌘C 로 오인해 원래 내용으로 되돌리지 않는다
    @Test func toktokWriteDuringLateWatchIsKept() async throws {
        defer { board.releaseGlobally() }
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(), directory: directory, pasteboard: board, currentSource: { ClipboardFixture.safari }
        )
        // 선택이 없어 ⌘C 가 보드를 바꾸지 않는다 → 시간 초과 뒤 늦은 복원 감시가 켜진다
        let text = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: { true }, timeout: .milliseconds(300), lateRestoreWindow: .seconds(1), noteSelfWrite: {}
        )
        #expect(text == nil)
        board.clearContents()
        board.setString("WORKFLOW RESULT", forType: .string)
        history.noteSelfWrite()
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "WORKFLOW RESULT", "톡톡이 쓴 내용을 원래 클립보드로 되돌리지 않는다")
    }

    /// E-hotkeys-1: 기록 항목 다시 쓰기·붙여넣기(`ClipboardHistory.write`)도 늦은 복원 감시를 멈춘다
    @Test func historyWriteDuringLateWatchIsKept() async throws {
        defer { board.releaseGlobally() }
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(), directory: directory, pasteboard: board, currentSource: { ClipboardFixture.safari }
        )
        let entry = try #require(history.store?.add(ClipboardFixture.textEntry("FROM HISTORY"), at: Date()))
        let text = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: { true }, timeout: .milliseconds(300), lateRestoreWindow: .seconds(1), noteSelfWrite: {}
        )
        #expect(text == nil)
        try history.write(entryID: entry.id)
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "FROM HISTORY")
    }

    /// 다른 보드에 쓴 것은 이 보드의 감시를 멈추지 않는다 (늦은 ⌘C 는 여전히 되돌린다)
    @Test func writeToAnotherBoardDoesNotStopLateWatch() async throws {
        defer { board.releaseGlobally() }
        let other = ClipboardFixture.makePasteboard()
        defer { other.releaseGlobally() }
        #expect(await capture(after: .milliseconds(450)) == nil)
        SelectedTextCapture.cancelLateRestore(on: other)
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "ORIGINAL", "늦게 처리된 ⌘C 결과는 여전히 되돌린다")
    }

    /// E-hotkeys-1: 손쉬운 사용 API 가 빈 선택을 알려 주면 ⌘C 를 보내지 않고(늦은 복원 감시도 없이) 빈 인자로 실행한다
    @Test func emptyAXSelectionSkipsCopy() async {
        defer { board.releaseGlobally() }
        let sends = SendCopyCounter()
        let before = board.changeCount
        let text = await SelectedTextCapture.capture(
            isTrusted: { true }, readSelection: { .empty }, pasteboard: board,
            sendCopy: { sends.count += 1; return true }, noteSelfWrite: {}
        )
        #expect(text == "")
        #expect(sends.count == 0, "선택이 없으면 ⌘C 를 보내지 않는다")
        #expect(board.changeCount == before)
    }

    @Test func axSelectionIsUsedAndUnavailableFallsBackToCopy() async {
        defer { board.releaseGlobally() }
        let sends = SendCopyCounter()
        let send: @MainActor () -> Bool = { sends.count += 1; return fakeCopy(after: .milliseconds(30))() }
        #expect(await SelectedTextCapture.capture(isTrusted: { true }, readSelection: { .text("AX TEXT") }, pasteboard: board, sendCopy: send, noteSelfWrite: {}) == "AX TEXT")
        #expect(sends.count == 0)
        #expect(await SelectedTextCapture.capture(isTrusted: { true }, readSelection: { .unavailable }, pasteboard: board, sendCopy: send, noteSelfWrite: {}) == "SELECTION",
                "선택 속성을 읽지 못하면 예전처럼 ⌘C 로 받는다")
        #expect(sends.count == 1)
        #expect(boardText == "ORIGINAL")
        #expect(await SelectedTextCapture.capture(
            allowsCopyFallback: false, isTrusted: { true }, readSelection: { .unavailable }, pasteboard: board, sendCopy: send, noteSelfWrite: {}
        ) == nil)
        #expect(sends.count == 1, "⌘C 핫키는 ⌘C 를 합성하지 않는다")
        #expect(await SelectedTextCapture.capture(isTrusted: { false }, readSelection: { .text("x") }, pasteboard: board, sendCopy: send, noteSelfWrite: {}) == nil)
    }

    @Test func emptySelectionIsTrustedOnlyWhenRangeIsEmptyToo() {
        #expect(SelectedTextCapture.selection(text: "abc", rangeLength: nil) == .text("abc"))
        #expect(SelectedTextCapture.selection(text: "", rangeLength: 0) == .empty)
        #expect(SelectedTextCapture.selection(text: "", rangeLength: nil) == .unavailable, "선택 범위를 못 읽으면 ⌘C 로 받는다")
        #expect(SelectedTextCapture.selection(text: "", rangeLength: 4) == .unavailable, "범위는 있는데 글자가 비면 앱을 믿지 않는다")
        #expect(SelectedTextCapture.selection(text: nil, rangeLength: 0) == .unavailable)
    }

    @Test func failedSendLeavesClipboardUntouched() async {
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let text = await SelectedTextCapture.copySelection(
            pasteboard: board, sendCopy: { false }, timeout: .milliseconds(100), lateRestoreWindow: .milliseconds(100), noteSelfWrite: {}
        )
        #expect(text == nil)
        #expect(board.changeCount == before)
    }

    @Test func restoredClipboardIsNotRecordedAsNewCopy() async throws {
        defer { board.releaseGlobally() }
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ClipboardStore(directory: directory)
        let monitor = ClipboardMonitor(pasteboard: board, store: store, settings: ClipboardFixture.makeSettings(), currentSource: { ClipboardFixture.safari })

        // 자기 쓰기를 알리면 감시는 복원된 원래 내용을 새 복사로 세지 않는다
        #expect(await capture(after: .milliseconds(30), noteSelfWrite: { monitor.skipCurrentContents() }) == "SELECTION")
        monitor.poll()
        #expect(store.entries.isEmpty)

        // 늦은 복원도 같다
        #expect(await capture(after: .milliseconds(450), noteSelfWrite: { monitor.skipCurrentContents() }) == nil)
        await waitForLateRestoreWatchToEnd()
        #expect(boardText == "ORIGINAL")
        monitor.poll()
        #expect(store.entries.isEmpty)

        // 알리지 않는 감시(다른 톡톡 인스턴스)도 보드의 자기 쓰기 표식으로 되돌린 원래 내용을 기록하지 않는다
        #expect(await capture(after: .milliseconds(30)) == "SELECTION")
        monitor.poll()
        #expect(store.entries.isEmpty)

        // 대조: 사용자의 복사(표식 없음)는 기록한다
        board.clearContents()
        board.setString("USER COPY", forType: .string)
        monitor.poll()
        #expect(store.entries.map(\.textPreview) == ["USER COPY"])
    }
}

@MainActor
final class SendCopyCounter {
    var count = 0
}

/// 테스트 알림 센터의 앱 활성화 알림을 받은 횟수 (관찰 블록은 .main 큐에서만 불린다)
final class ActivationProbe: @unchecked Sendable {
    var count = 0
}
