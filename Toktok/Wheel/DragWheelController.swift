import AppKit
import Observation
import ToktokCore

/// F-30 드래그 휠의 조립 지점. 드래그 감시 → 드래그 중 수정키 탭 → 휠 표시 → 드롭/클릭으로 액션 실행 → 진행 HUD.
///
/// 규칙 (SPEC 3.7, F-30):
/// - 파일 드래그 중 설정된 수정키(기본 ⇧ 변환, ⌘ 도구, ⌃ 액션)를 탭하면 커서 자리에 휠. 키를 떼도 드롭하거나 취소할 때까지 유지.
/// - 같은 키를 다시 탭하면 닫고, 다른 분류의 키를 탭하면 그 분류로 바꾼다. Esc 도 닫는다.
/// - 휠 칸 위에 드롭하면 그 액션 실행. 휠 밖에서 버튼을 떼면(드롭/취소) 닫는다.
/// - "더 보기" 칸은 호버 0.6초에 다음 쪽으로 넘어간다. 거기에 드롭하면 드래그는 끝나지만 휠이 메뉴로 남아 클릭으로 고를 수 있다 (Esc/바깥 클릭으로 닫힘).
///   메뉴로 남은 휠은 키보드로도 고른다: ←↑/→↓·Tab 으로 칸을 옮기고 ↩ 로 실행 (tangerine-7).
@MainActor
final class DragWheelController {
    private let registry: ActionRegistry
    private let settings: DragWheelSettings

    private let dragMonitor: DragMonitor
    private let tapMonitor: DragModifierTapMonitor
    /// 실제 이벤트를 다루는지 (테스트는 false: 클릭 메뉴 모드의 전역·로컬 모니터와 휠의 커서 추적도 걸지 않는다)
    private let installsEventMonitors: Bool
    /// 클릭 메뉴 모드에서 휠이 키 창이 되어 화살표·↩ 를 받는지 (기본은 `installsEventMonitors` 와 같다. 테스트는 거짓: 사용자의 키 입력을 가져가지 않는다)
    private let takesKeyboard: Bool
    private let model = WheelModel()
    private lazy var panel: WheelPanel = {
        let panel = WheelPanel(
            model: model,
            tracksPointer: installsEventMonitors,
            onDrop: { [weak self] slot in self?.dropped(onSlot: slot) },
            onClick: { [weak self] slot in self?.clicked(onSlot: slot) }
        )
        panel.onResignKey = { [weak self] in self?.wheelResignedKey() }
        return panel
    }()

    private(set) var isRunning = false
    /// 밖에서 `start()` 를 부른 적이 있는지. 설정을 껐다 켤 때 스스로 다시 시작하는 것은 이것이 참일 때만이다
    /// (전역 입력을 맡지 않은 인스턴스·테스트 host 의 컨트롤러가 설정 변경만으로 감시를 시작하지 않게, G-10·13).
    private(set) var startAllowed = false
    /// `connectLauncherSuppression` 으로 이은 런처 더블 탭 감시 (테스트가 실제 AppDelegate 의 연결을 확인한다)
    private(set) weak var suppressedLauncherMonitor: ModifierTapMonitor?
    private(set) var isWheelVisible = false
    /// 지금 드래그 중인 파일들 (드래그가 끝나면 비운다. 휠이 메뉴로 남아 있을 때는 유지)
    private var files: [URL] = []
    /// 드래그가 끝나고 휠이 클릭 메뉴로 남아 있는 상태
    private var isClickMode = false
    private var clickModeTokens: [Any] = []
    /// mouseUp 뒤 드롭 콜백을 기다리는 지연 닫기
    private var pendingHide: Task<Void, Never>?
    /// "더 보기" 호버 체류 타이머
    private var moreDwell: Task<Void, Never>?
    private var hoverObservation: Task<Void, Never>?
    /// 칸 이동(묶음·뒤로·더 보기) 직후의 첫 호버는 머무르기로 치지 않는다
    private var ignoreNextHover = false
    /// 키보드로 고른 칸. 여기 머무르는 것은 '더 보기'·묶음 자동 이동으로 치지 않는다 (↩ 로 들어간다)
    private var keyboardSlot: Int?

    /// 휠 안에서 버튼을 뗀 뒤 드롭 콜백이 올 때까지 기다리는 시간
    private static let dropGrace: Duration = .milliseconds(450)
    /// "더 보기" 칸에 머무르면 다음 쪽으로 넘어가는 시간 (internal: 테스트가 짧게 바꾼다)
    var moreDwellDuration: Duration = .milliseconds(600)
    /// 묶음 칸·뒤로 칸에 머무르면 들어가거나 나오는 시간 (internal: 테스트가 짧게 바꾼다)
    var groupDwellDuration: Duration = .milliseconds(450)

    /// `installsEventMonitors: false` 는 테스트용이다: 드래그 감시·드래그 중 수정키 감시·클릭 메뉴 모드의 모니터가 실제 이벤트를 보지 않고
    /// 휠이 커서를 따라 칸을 고르지도 않아, 테스트가 기다리는 동안 사용자의 실제 클릭·드래그·수정키·커서가 섞이지 않는다.
    /// 상태는 테스트 진입점(`dragBegan`·`tapped`·`dragEnded`·`handleClickModeLocalEvent`, `dragTapMonitor.feed`)으로만 만든다.
    /// `takesKeyboard` 를 주지 않으면 `installsEventMonitors` 를 따른다.
    init(registry: ActionRegistry, settings: DragWheelSettings, installsEventMonitors: Bool = true, takesKeyboard: Bool? = nil) {
        self.registry = registry
        self.settings = settings
        self.installsEventMonitors = installsEventMonitors
        self.takesKeyboard = takesKeyboard ?? installsEventMonitors
        dragMonitor = DragMonitor(installsEventMonitors: installsEventMonitors)
        tapMonitor = DragModifierTapMonitor(tapConfig: settings.tapConfig, installsEventMonitors: installsEventMonitors)
        dragMonitor.onDragBegan = { [weak self] session in self?.dragBegan(session) }
        dragMonitor.onDragEnded = { [weak self] point in self?.dragEnded(at: point) }
        tapMonitor.onTap = { [weak self] key in self?.tapped(key) }
        tapMonitor.onEscape = { [weak self] in self?.escapePressed() }
        observeEnabled()
    }

    /// 설정이 켜져 있으면 드래그 감시를 시작한다. 여러 번 불러도 안전. 이 뒤로는 설정을 껐다 켜면 스스로 멈췄다 다시 시작한다.
    func start() {
        startAllowed = true
        resume()
    }

    /// 멈춘다 (앱 종료 등). 그 뒤로는 설정을 다시 켜도 밖에서 `start()` 를 부르기 전까지 시작하지 않는다.
    func stop() {
        startAllowed = false
        pause()
    }

    private func resume() {
        guard settings.isEnabled, !isRunning else { return }
        isRunning = true
        dragMonitor.start()
        DebugLog.log("dragwheel start")
    }

    private func pause() {
        guard isRunning else { return }
        isRunning = false
        hideWheel()
        exitClickMode()
        tapMonitor.disarm()
        dragMonitor.stop()
        files = []
        DebugLog.log("dragwheel stop")
    }

    /// 설정의 켜기/끄기를 따라간다
    private func observeEnabled() {
        withObservationTracking {
            _ = settings.isEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.settings.isEnabled {
                    if self.startAllowed { self.resume() }
                } else {
                    self.pause()
                }
                self.observeEnabled()
            }
        }
    }

    // MARK: - 드래그

    /// (internal: 테스트가 드래그 없이 부른다)
    func dragBegan(_ session: DragMonitor.Session) {
        exitClickMode()
        // 앞 드래그의 지연 닫기(pendingHide)와 아직 떠 있는 옛 휠을 정리한다. 그대로 두면 450 ms 뒤 지연 닫기가 새 드래그의 파일 목록을 지운다.
        hideWheel()
        files = session.files
        // 휠 탭 홀드 한도는 드래그를 시작할 때마다 설정에서 읽는다 (드래그 중에는 설정 창을 만질 수 없으므로 이것으로 바로 따라간다)
        tapMonitor.tapConfig = settings.tapConfig
        tapMonitor.arm()
        DebugLog.log("drag began files=\(session.files.count) first=\(session.files.first?.lastPathComponent ?? "")")
    }

    /// 버튼을 뗐다. `point` 는 뗀 자리의 화면 좌표 (leftMouseUp 이벤트의 위치. 처리 시점의 커서가 아니다).
    /// (internal: 테스트가 좌표를 넣어 부른다)
    func dragEnded(at point: NSPoint) {
        tapMonitor.disarm()
        guard isWheelVisible else {
            files = []
            return
        }
        // 휠 안이면 드롭 콜백(performDragOperation)이 곧 온다 — 잠시 기다린다. 밖이면 취소/다른 곳에 드롭이므로 바로 닫는다.
        // 뗀 자리로 판정한다: 콜백을 처리하는 순간의 커서(NSEvent.mouseLocation)는 던지듯 놓으면 이미 휠 밖이라, 칸 위의 드롭이 오기 전에 휠이 닫혔다.
        let inside = !panel.isOutside(screenPoint: point, margin: 6)
        DebugLog.log("drag ended inside=\(inside)")
        if inside {
            pendingHide?.cancel()
            pendingHide = Task { [weak self] in
                try? await Task.sleep(for: Self.dropGrace)
                guard !Task.isCancelled, let self else { return }
                // 드롭이 오지 않았다 (가운데 구멍에 놓았거나 소스가 드롭을 취소함)
                self.hideWheel()
                self.files = []
            }
        } else {
            hideWheel()
            files = []
        }
    }

    /// (internal: 테스트가 부른다)
    func tapped(_ key: ModifierKey) {
        guard !files.isEmpty, let category = settings.category(for: key) else { return }
        if isWheelVisible, model.category == category {
            hideWheel()
            return
        }
        showWheel(category: category, modifier: key)
    }

    private func escapePressed() {
        guard isWheelVisible else { return }
        hideWheel()
        if isClickMode { exitClickMode() }
    }

    /// 파일을 끄는 중인지 (드래그 중 수정키 감시가 켜져 있다)
    var isDragActive: Bool { tapMonitor.isArmed }

    /// 런처 호출 더블 탭을 지금 막아야 하는지: 파일을 끄는 중이고 런처 키(`key`)가 휠 키 가운데 하나다 (WHEEL-6).
    func suppressesLauncherTap(for key: ModifierKey) -> Bool {
        WheelKeyConflicts.suppressesLauncherTap(isDragging: isDragActive, launcherKey: key, wheelKeys: settings.wheelModifiers)
    }

    /// 런처 호출 더블 탭 감시(`monitor`)를 이 휠에 잇는다: 누를 때마다 `launcher` 의 호출 키로 `suppressesLauncherTap` 을 묻는다.
    /// AppDelegate 는 이 한 줄만 부른다 (리뷰 H 20 — 연결을 테스트가 같은 함수로 지킨다).
    func connectLauncherSuppression(to monitor: ModifierTapMonitor, launcher: SettingsStore) {
        suppressedLauncherMonitor = monitor
        monitor.isSuppressed = { [weak self, weak launcher] in
            guard let self, let launcher else { return false }
            return self.suppressesLauncherTap(for: launcher.triggerModifier)
        }
    }

    // MARK: - 휠

    private func showWheel(category: ActionCategory, modifier: ModifierKey) {
        let targets = files
        // 액션·묶음 멤버·칸마다 같은 파일 판정을 되풀이하지 않게 한 번만 계산한다 (PERF-1)
        let items = FileInspection.scoped(targets) {
            registry.fileActions(for: targets, category: category).map { WheelItem(action: $0, files: targets) }
        }
        model.configure(category: category, modifierSymbol: modifier.symbol, files: files, items: items)
        let point = isWheelVisible ? panel.centerOnScreen : NSEvent.mouseLocation
        panel.present(centeredAt: point, side: model.panelSide)
        isWheelVisible = true
        observeHover()
        DebugLog.log("wheel show \(category) items=\(items.count) files=\(files.count)")
    }

    private func hideWheel() {
        pendingHide?.cancel()
        pendingHide = nil
        moreDwell?.cancel()
        moreDwell = nil
        hoverObservation?.cancel()
        hoverObservation = nil
        guard isWheelVisible else { return }
        isWheelVisible = false
        model.hoveredSlot = nil
        panel.dismiss()
        DebugLog.log("wheel hide")
    }

    /// 호버가 "더 보기" 칸에 머무르면 다음 쪽으로, 묶음 칸이면 그 안으로, "뒤로" 칸이면 한 단 위로
    private func observeHover() {
        hoverObservation?.cancel()
        let hovers = Observations { [weak self] in self?.model.hoveredSlot }
        hoverObservation = Task { [weak self] in
            for await slot in hovers {
                guard let self, !Task.isCancelled else { return }
                self.moreDwell?.cancel()
                self.moreDwell = nil
                // 키보드로 고른 칸만 머무르기에서 뺀다: 커서가 다른 칸으로 가면(또는 휠 밖으로) 그 표시를 지운다 (리뷰 H 15·16)
                if slot != self.keyboardSlot { self.keyboardSlot = nil }
                guard let slot, let item = self.model.item(atSlot: slot) else { continue }
                if slot == self.keyboardSlot { continue }
                // 칸이 바뀐 직후 커서 아래에 새로 온 칸은 한 번 건너뛴다 (가만히 있으면 묶음 ↔ 뒤로 가 번갈아 열리지 않게)
                if self.ignoreNextHover {
                    self.ignoreNextHover = false
                    continue
                }
                guard item.isMore || item.isGroup || item.isBack else { continue }
                let duration = item.isMore ? self.moreDwellDuration : self.groupDwellDuration
                self.moreDwell = Task { [weak self] in
                    try? await Task.sleep(for: duration)
                    guard !Task.isCancelled, let self, self.isWheelVisible else { return }
                    self.navigate(item)
                }
            }
        }
    }

    /// 칸 이동만 하는 항목 (더 보기·묶음·뒤로). 실행할 액션이면 false.
    @discardableResult
    private func navigate(_ item: WheelItem) -> Bool {
        ignoreNextHover = item.isMore || item.isBack || item.isGroup
        keyboardSlot = nil
        if item.isMore {
            model.nextPage()
        } else if item.isBack {
            model.goBack()
        } else if item.isGroup {
            model.enterGroup(item)
        } else {
            return false
        }
        // 묶음은 칸 수가 달라 링이 늘거나 준다: 중심은 그대로 두고 창 크기만 맞춘다
        panel.present(centeredAt: panel.centerOnScreen, side: model.panelSide)
        return true
    }

    // MARK: - 드롭·클릭

    /// (internal: 테스트가 부른다)
    func dropped(onSlot slot: Int?) {
        // 이미 닫힌 휠(밖에서 뗐다고 판정했거나 지연 닫기가 먼저 돈 경우)에 늦게 온 드롭은 버린다.
        // 받으면 "더 보기"·묶음 칸이 창만 다시 띄워 isWheelVisible=false 인 채 Esc·바깥 클릭으로 닫히지 않는 메뉴가 남았다.
        guard isWheelVisible else {
            if !tapMonitor.isArmed { files = [] }   // 새 드래그가 진행 중이면 그 파일 목록은 둔다
            return
        }
        pendingHide?.cancel()
        pendingHide = nil
        guard let item = model.item(atSlot: slot) else {
            hideWheel()
            files = []
            return
        }
        if navigate(item) {
            // 드래그는 여기서 끝난다. 휠을 메뉴로 남겨 클릭으로 고르게 한다.
            enterClickMode()
            return
        }
        activate(item)
    }

    /// (internal: 테스트가 부른다)
    func clicked(onSlot slot: Int?) {
        guard isClickMode else { return }
        guard let item = model.item(atSlot: slot) else { return }
        if navigate(item) { return }
        activate(item)
    }

    private func activate(_ item: WheelItem) {
        let center = panel.centerOnScreen
        let targets = files
        hideWheel()
        exitClickMode()
        files = []
        guard let action = item.action, !targets.isEmpty else { return }
        if let reason = item.unavailableReason {
            ConversionRunner.showFailure(reason, title: item.title, symbol: item.symbol, near: center)
            return
        }
        run(action, on: targets, near: center)
    }

    /// HUD 를 띄우고 실행한다. 취소(HUD 클릭)·종료 때 정리는 ConversionRunner 가 맡는다 (검색창의 → 액션과 같은 경로).
    private func run(_ action: any FileAction, on targets: [URL], near point: NSPoint) {
        DebugLog.log("wheel run \(action.id) files=\(targets.count)")
        ConversionRunner.run(action, on: targets, near: point)
    }

    // MARK: - 개발용 훅 (Debug 빌드만)

    #if DEBUG
    /// 드래그 없이 휠을 확인하는 분산 알림. object = "분류|/경로1|/경로2…" (분류: convert/tool/action). 커서 자리에 클릭 메뉴 모드로 띄운다.
    /// 예) swift tools/toktokctl.swift wheel convert ~/Desktop/a.png
    /// "…wheel.snapshot" (object = PNG 경로) 는 지금 보이는 휠 창을 이미지로 저장하고, "…wheel.hide" 는 닫는다.
    func installDeveloperHooks() {
        // Debug 빌드에서만 등록된다 (DeveloperHooks). 모든 인스턴스용 이름과 `com.jaewoolee.toktok.<pid>.wheel…` 둘 다 받는다.
        DeveloperHooks.observe("wheel") { [weak self] note in
            guard let self, let payload = note.object as? String else { return }
            let parts = payload.components(separatedBy: "|")
            guard parts.count >= 2, let category = ActionCategory(rawValue: parts[0]) else { return }
            self.files = parts.dropFirst().map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            self.showWheel(category: category, modifier: self.settings.modifier(for: category))
            self.enterClickMode()
        }
        // "…wheel.activate" (object = 칸 번호): 보이는 휠의 그 칸을 고른 것처럼 실행한다 (드롭 없이 액션·HUD 확인용)
        DeveloperHooks.observe("wheel.activate") { [weak self] note in
            guard let self, let text = note.object as? String, let slot = Int(text), self.isWheelVisible else { return }
            self.enterClickMode()
            self.clicked(onSlot: slot)
        }
        DeveloperHooks.observe("wheel.hide") { [weak self] _ in
            self?.hideWheel()
            self?.exitClickMode()
            self?.files = []
        }
        // object = "/임시/경로.png" (임시 폴더 밖이면 쓰지 않는다). 옆에 .txt 로 칸 목록
        DeveloperHooks.observe("wheel.snapshot") { [weak self] note in
            guard let self, let path = note.object as? String,
                  let pngURL = DeveloperHooks.checkedOutputURL(path, hook: "wheel.snapshot")
            else { return }
            let ok = self.writeSnapshot(to: pngURL)
            let lines = self.model.slotItems.enumerated().map { "\($0.offset)\t\($0.element.id)\t\($0.element.title)\t\($0.element.unavailableReason ?? "")" }
            let f = self.panel.frame
            let report = "snapshot=\(ok ? "ok" : "failed")\nvisible=\(self.isWheelVisible)\nwindow=\(self.panel.windowNumber)\nframe=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height))\ncategory=\(self.model.category)\npage=\(self.model.page)/\(self.model.paging.pageCount)\nrings=\(self.model.layout.ringCounts)\n" + lines.joined(separator: "\n") + "\n"
            DeveloperHooks.writeReport(report, to: path + ".txt", hook: "wheel.snapshot")
        }
    }

    /// 개발용: 휠 콘텐츠를 PNG 로 저장한다 (뷰 계층 캐시. 유리 효과의 배경 샘플링은 포함되지 않는다).
    @discardableResult
    func writeSnapshot(to url: URL) -> Bool {
        guard isWheelVisible, let contentView = panel.contentView else { return false }
        contentView.layoutSubtreeIfNeeded()
        let bounds = contentView.bounds
        guard let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else { return false }
        contentView.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
    #endif

    // MARK: - 클릭 메뉴 모드

    private static let escapeKeyCode: UInt16 = 53

    private func enterClickMode() {
        guard !isClickMode else { return }
        isClickMode = true
        keyboardSlot = nil
        // 화살표·↩ 를 받도록 휠을 키 창으로 (비활성화 패널이라 앱을 앞으로 가져오지는 않는다)
        if takesKeyboard {
            panel.acceptsKeyboard = true
            panel.makeKey()
        }
        // 테스트는 실제 이벤트 모니터를 걸지 않는다 (사용자의 클릭·Esc 가 휠을 닫지 않게). 이벤트는 handleClickModeLocalEvent 로 넣는다.
        guard installsEventMonitors else { return }
        // 다른 앱을 클릭하면 닫는다 (전역 모니터는 다른 앱으로 가는 이벤트만 본다)
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            self?.closeClickMenu()
        }) {
            clickModeTokens.append(global)
        }
        // Esc 는 tapMonitor 가 꺼진 상태라 따로 본다
        if let keys = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if event.keyCode == Self.escapeKeyCode { self?.closeClickMenu() }
        }) {
            clickModeTokens.append(keys)
        }
        // 톡톡 자신의 창(런처 패널, 설정 창, 메뉴 막대 항목)으로 가는 클릭·Esc 는 로컬 모니터로 본다
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] event in
            guard let self else { return event }
            return self.handleClickModeLocalEvent(event)
        }) {
            clickModeTokens.append(local)
        }
    }

    /// 클릭 메뉴 모드의 로컬 이벤트. nil 을 돌려주면 이벤트를 삼킨다.
    /// - Esc: 휠을 닫고 삼킨다 (첫 Esc 는 맨 위의 휠, 다음 Esc 는 런처 등 그 아래 창).
    /// - ←↑/→↓·Tab·⇧Tab: 고른 칸을 옮기고 삼킨다. ↩·Enter·Space: 고른 칸을 클릭한 것처럼 (고른 칸이 없으면 삐 소리).
    ///   이 키들은 **휠 창으로 온 것이고 ⌘⌥⌃ 가 없을 때만** 받는다. 런처·설정 창으로 가는 키는 그대로 보낸다 (리뷰 H 1·8·9).
    ///   받은 키는 톡톡이 받은 키로 남긴다: 이어 뜨는 도구 시트가 키 입력을 가져간다 (리뷰 H 4·7).
    /// - 클릭: 휠 창 밖이면 닫고 이벤트는 그대로 보낸다. 휠 자신의 클릭은 WheelDropView 가 받아 칸을 고른다.
    /// (internal: 테스트가 합성 이벤트를 넣는다)
    func handleClickModeLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isClickMode else { return event }
        switch event.type {
        case .keyDown:
            guard let command = WheelKeyCommand(keyCode: event.keyCode, modifiers: event.modifierFlags) else { return event }
            if command == .close {
                let wasVisible = isWheelVisible
                closeClickMenu()
                return wasVisible ? nil : event
            }
            guard isWheelVisible, event.window === panel || panel.isKeyWindow else { return event }
            OwnKeyInput.note(event)
            switch command {
            case .close:
                break
            case .previous, .next:
                model.moveSelection(by: command == .next ? 1 : -1)
                keyboardSlot = model.hoveredSlot
            case .choose:
                guard let slot = model.hoveredSlot else {
                    NSSound.beep()
                    return nil
                }
                clicked(onSlot: slot)
            }
            return nil
        case .leftMouseDown, .rightMouseDown:
            if event.window !== panel { closeClickMenu() }
            return event
        default:
            return event
        }
    }

    /// 휠 패널이 키 창을 잃었다 (런처·설정 창이 키를 가져갔다): 메뉴로 남은 휠을 닫는다.
    /// 메뉴가 남은 채 다른 창에서 일하는 상태를 없앤다 (리뷰 H 9). (internal: 테스트가 부른다 — 테스트의 휠은 키 창이 되지 않는다)
    func wheelResignedKey() {
        guard isClickMode else { return }
        DebugLog.log("wheel resigned key")
        closeClickMenu()
    }

    /// 클릭 메뉴로 남은 휠을 닫는다 (바깥 클릭·Esc). 드래그는 이미 끝났으므로 파일 목록도 비운다.
    private func closeClickMenu() {
        guard isClickMode else { return }
        hideWheel()
        exitClickMode()
        files = []
    }

    private func exitClickMode() {
        guard isClickMode else { return }
        isClickMode = false
        keyboardSlot = nil
        panel.acceptsKeyboard = false
        clickModeTokens.forEach(NSEvent.removeMonitor)
        clickModeTokens.removeAll()
    }
}

// MARK: - 테스트 이음매 (@testable import 로 읽는다)

extension DragWheelController {
    var wheelModel: WheelModel { model }
    var wheelWindow: NSWindow { panel }
    var isInClickMode: Bool { isClickMode }
    var clickModeMonitorCount: Int { clickModeTokens.count }
    /// 드래그 감시·드래그 중 수정키 감시가 걸어 둔 이벤트 모니터 수 (클릭 메뉴 모드의 것은 `clickModeMonitorCount`)
    var inputMonitorCount: Int { dragMonitor.monitorCount + tapMonitor.monitorCount }
    /// 드래그 중 수정키 감시 (테스트가 합성 flagsChanged 를 `feed` 로 넣는다)
    var dragTapMonitor: DragModifierTapMonitor { tapMonitor }
    var isDragMonitorRunning: Bool { dragMonitor.isRunning }

    #if DEBUG
    /// 드래그 없이 클릭 메뉴 모드로 휠을 띄운다 (개발용 훅 "wheel" 과 같은 상태)
    func presentClickMenuForTesting(category: ActionCategory, files: [URL]) {
        self.files = files
        showWheel(category: category, modifier: settings.modifier(for: category))
        enterClickMode()
    }
    #endif
}
