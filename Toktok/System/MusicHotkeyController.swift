import AppKit
import Observation
import ToktokCore

extension CarbonHotkeyRegistrar {
    /// Music 핫키의 서명 ('TOKM'). 워크플로('TOKH')·클립보드 뷰어('TOKC') 핫키와 눌림을 섞지 않는다.
    static let musicSignature: OSType = 0x544F_4B4D
}

/// Music 전역 핫키 (SPEC F-15, Alfred Music 의 ⌃⌘ 화살표 대응).
///
/// 계약:
/// - 설정 `musicHotkeysEnabled`(기본 꺼짐)가 켜지면 ⌃⌘↓ 재생·일시정지, ⌃⌘→ 다음 곡, ⌃⌘← 이전 곡을 등록한다.
/// - 설정 `musicPlayerHotkey` 가 있으면 그 조합으로 런처를 `music ` 으로 연다 (이미 `music` 질의로 보이면 숨긴다).
/// - Music 기능(`musicEnabled`)을 끄면 모두 푼다. 설정이 바뀌면 Observation 으로 다시 맞춘다.
/// - 전역 입력을 맡은 인스턴스만 켠다 (`startWhenOwner`: `InstanceOwnership.ownsGlobalInput` 을 따라간다). 테스트 host 에서는 켜지 않는다.
/// - OS 가 거절한 조합은 `failures` 에 남긴다 (설정 창이 보인다). 다른 앱이 같은 조합을 가져도 OS 는 알려 주지 않는다.
/// - 설정 창이 새 핫키를 녹화하는 동안(`setRecording`)은 Music 핫키와 클립보드 뷰어·워크플로 핫키를 함께 잠시 푼다 (지금 조합을 다시 눌러도 녹화 칸이 받게).
@MainActor
@Observable
final class MusicHotkeyController {
    static let shared = MusicHotkeyController(settings: .shared)

    /// 눌렀을 때 할 일
    enum Press: Equatable {
        case command(MusicCommand)
        case openPlayer
    }

    /// 고정 재생 제어 조합 (⌃⌘ + 아래·오른쪽·왼쪽 화살표)
    nonisolated static let mediaHotkeys: [(combo: HotkeyCombo, command: MusicCommand)] = [
        (HotkeyCombo(keyCode: 125, modifiers: [.control, .command]), .playPause),
        (HotkeyCombo(keyCode: 124, modifiers: [.control, .command]), .next),
        (HotkeyCombo(keyCode: 123, modifiers: [.control, .command]), .previous),
    ]

    /// 등록하지 못한 조합과 이유 (설정 창 표시용)
    private(set) var failures: [String] = []
    /// 녹화 중이라 잠시 풀었는지 (바뀌면 Observation 으로 다시 맞춘다)
    var isSuspended = false
    /// 지금 등록된 조합 수 (설정 창·테스트)
    private(set) var registeredCount = 0

    @ObservationIgnored weak var presenter: ClipboardViewerPresenting?
    @ObservationIgnored private let settings: IntegrationSettings
    @ObservationIgnored private let registrar: HotkeyRegistrar
    @ObservationIgnored private let controller: MusicController
    @ObservationIgnored private var registered: [UInt32: Press] = [:]
    @ObservationIgnored private var registeredCombos: [HotkeyCombo: Press] = [:]
    @ObservationIgnored private var nextID: UInt32 = 1
    @ObservationIgnored private(set) var isRunning = false
    @ObservationIgnored private var waitingForOwnership = false
    /// 마지막 눌림과 눌림 수 (테스트·진단용. 상주하는 동안 쌓이지 않게 하나만 둔다)
    @ObservationIgnored private(set) var lastPress: Press?
    @ObservationIgnored private(set) var pressCount = 0
    /// 녹화하는 동안 다른 톡톡 핫키(클립보드 뷰어·워크플로)도 잠시 푼다
    @ObservationIgnored private let suspendOtherHotkeys: @MainActor (Bool) -> Void

    init(
        settings: IntegrationSettings,
        registrar: HotkeyRegistrar? = nil,
        controller: MusicController = .shared,
        suspendOtherHotkeys: @escaping @MainActor (Bool) -> Void = { ToktokHotkeys.setRecording($0) }
    ) {
        self.settings = settings
        self.registrar = registrar ?? CarbonHotkeyRegistrar(signature: CarbonHotkeyRegistrar.musicSignature)
        self.controller = controller
        self.suspendOtherHotkeys = suspendOtherHotkeys
    }

    /// 설정 창 녹화 칸이 녹화를 시작·끝낼 때
    func setRecording(_ recording: Bool) {
        isSuspended = recording
        suspendOtherHotkeys(recording)
    }

    /// 녹화 칸 경고: 워크플로·macOS·표준 앱 단축키(`HotkeyRecorderRules.warnings`), 클립보드 뷰어 핫키, 켜 둔 ⌃⌘ 화살표 핫키와 겹치는지
    static func warnings(for combo: HotkeyCombo, workflowPlan: HotkeyPlan, clipboardHotkey: HotkeyCombo?, mediaEnabled: Bool) -> [String] {
        var result = HotkeyRecorderRules.warnings(for: combo, workflowPlan: workflowPlan)
        if combo == clipboardHotkey { result.append("클립보드 뷰어 핫키와 같은 조합입니다 (먼저 등록된 쪽만 동작합니다)") }
        if mediaEnabled, mediaHotkeys.contains(where: { $0.combo == combo }) {
            result.append("⌃⌘ 화살표 재생 제어 핫키와 같은 조합입니다 (재생 제어가 이깁니다)")
        }
        return result
    }

    /// AppDelegate 한 줄 훅: 런처를 넘기고, 이 인스턴스가 전역 입력을 맡는 순간 켠다.
    func attach(presenter: ClipboardViewerPresenting) {
        self.presenter = presenter
        guard !ClipboardHistory.isHostingTests else { return }
        startWhenOwner()
    }

    private func startWhenOwner() {
        withObservationTracking {
            if InstanceOwnership.shared.ownsGlobalInput { start() }
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self, !self.isRunning else { return }
                self.startWhenOwner()
            }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        registrar.onPress = { [weak self] id in self?.handlePress(id) }
        refresh()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        unregisterAll()
    }

    private func refresh() {
        guard isRunning else { return }
        withObservationTracking {
            rebuild()
        } onChange: {
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    // MARK: - 판단 (순수)

    /// 설정 → 등록할 조합. 미니 플레이어 조합이 재생 제어 조합과 같으면 재생 제어가 이긴다.
    nonisolated static func desiredHotkeys(musicEnabled: Bool, mediaEnabled: Bool, playerHotkey: HotkeyCombo?) -> [HotkeyCombo: Press] {
        guard musicEnabled else { return [:] }
        var result: [HotkeyCombo: Press] = [:]
        if let playerHotkey, !playerHotkey.usesFunctionModifier, !playerHotkey.requiresModifierToRegister {
            result[playerHotkey] = .openPlayer
        }
        if mediaEnabled {
            for entry in mediaHotkeys { result[entry.combo] = .command(entry.command) }
        }
        return result
    }

    /// 미니 플레이어 핫키를 눌렀을 때: 보이는 런처가 이미 `music` 질의면 숨기고, 아니면 연다
    nonisolated static func shouldHidePlayer(isVisible: Bool, query: String, keywords: Set<String>) -> Bool {
        guard isVisible, let keyword = QueryParser.parse(query, keywords: keywords).keyword else { return false }
        return keywords.contains(keyword)
    }

    // MARK: - 등록

    private func rebuild() {
        let desired = isSuspended ? [:] : Self.desiredHotkeys(
            musicEnabled: settings.musicEnabled,
            mediaEnabled: settings.musicHotkeysEnabled,
            playerHotkey: settings.musicPlayerHotkey
        )
        guard desired != registeredCombos else { return }
        unregisterAll()
        var messages: [String] = []
        for (combo, press) in desired.sorted(by: { $0.key.keyCode < $1.key.keyCode }) {
            let id = nextID
            nextID &+= 1
            do {
                try registrar.register(combo, id: id)
                registered[id] = press
            } catch {
                messages.append("\(combo.displayString()): \(error.localizedDescription)")
            }
        }
        registeredCombos = desired
        registeredCount = registered.count
        failures = messages
        DebugLog.log("music hotkeys: \(registered.count) registered, \(messages.count) failed")
    }

    private func unregisterAll() {
        for id in registered.keys { registrar.unregister(id: id) }
        registered = [:]
        registeredCombos = [:]
        registeredCount = 0
    }

    private func handlePress(_ id: UInt32) {
        guard let press = registered[id] else { return }
        lastPress = press
        pressCount += 1
        switch press {
        case .command(let command):
            Task { [controller] in
                do {
                    try await controller.perform(command)
                } catch {
                    DebugLog.log("music hotkey failed: \(error.localizedDescription)")
                    LargeTypeController.shared.show(error.localizedDescription, autoDismiss: .seconds(3))
                }
            }
        case .openPlayer:
            guard let presenter, let keyword = FeatureSettings.keywords(settings.musicKeyword).sorted().first else { return }
            if Self.shouldHidePlayer(isVisible: presenter.isVisible, query: presenter.currentQuery, keywords: settings.musicKeywords) {
                presenter.hide()
            } else {
                presenter.show(source: .menu, query: keyword + " ")
            }
        }
    }
}
