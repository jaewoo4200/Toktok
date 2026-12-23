import AppKit
import ToktokCore

/// 이름으로 찾는 시스템 명령 하나 (F-11, Alfred System 대응)
enum SystemCommand: String, CaseIterable {
    case sleep
    case sleepDisplays
    case lockScreen
    case screenSaver
    case restart
    case shutDown
    case logOut
    case showTrash
    case emptyTrash
    case ejectAll
    case quitAll
    case toggleDarkMode
    case toggleMute
    case volumeUp
    case volumeDown

    var title: String {
        switch self {
        case .sleep: return "잠자기"
        case .sleepDisplays: return "디스플레이 끄기"
        case .lockScreen: return "화면 잠금"
        case .screenSaver: return "화면 보호기"
        case .restart: return "재시작"
        case .shutDown: return "시스템 종료"
        case .logOut: return "로그아웃"
        case .showTrash: return "휴지통 열기"
        case .emptyTrash: return "휴지통 비우기"
        case .ejectAll: return "모든 디스크 추출"
        case .quitAll: return "모든 앱 종료"
        case .toggleDarkMode: return "다크 모드 전환"
        case .toggleMute: return "음소거 전환"
        case .volumeUp: return "볼륨 올리기"
        case .volumeDown: return "볼륨 내리기"
        }
    }

    /// 매칭 이름들 (한국어, 영어, Alfred 명령 이름)
    var names: [String] {
        switch self {
        case .sleep: return ["잠자기", "잠자기 모드", "sleep"]
        case .sleepDisplays: return ["디스플레이 끄기", "화면 끄기", "sleep displays", "display sleep", "sleepdisplays"]
        case .lockScreen: return ["화면 잠금", "잠금", "lock", "lock screen"]
        case .screenSaver: return ["화면 보호기", "screen saver", "screensaver"]
        case .restart: return ["재시작", "다시 시동", "restart", "reboot"]
        case .shutDown: return ["시스템 종료", "전원 끄기", "shut down", "shutdown"]
        case .logOut: return ["로그아웃", "log out", "logout"]
        // "휴지통"·"trash" 는 휴지통 열기 (Alfred 의 trash). 비우기는 "휴지통 비우기"·"emptytrash" 로만 (되돌릴 수 없는 명령이 짧은 말에 먼저 걸리지 않게)
        case .showTrash: return ["휴지통 열기", "휴지통", "trash", "show trash", "showtrash"]
        case .emptyTrash: return ["휴지통 비우기", "empty trash", "emptytrash"]
        case .ejectAll: return ["모든 디스크 추출", "디스크 추출", "추출", "eject all", "ejectall", "eject"]
        case .quitAll: return ["모든 앱 종료", "모두 종료", "quit all", "quitall"]
        case .toggleDarkMode: return ["다크 모드 전환", "다크 모드", "라이트 모드", "dark mode", "light mode", "appearance"]
        case .toggleMute: return ["음소거 전환", "음소거", "음소거 해제", "mute", "unmute"]
        case .volumeUp: return ["볼륨 올리기", "소리 크게", "volume up", "volup"]
        case .volumeDown: return ["볼륨 내리기", "소리 작게", "volume down", "voldown"]
        }
    }

    var symbol: String {
        switch self {
        case .sleep: return "powersleep"
        case .sleepDisplays: return "display"
        case .lockScreen: return "lock.fill"
        case .screenSaver: return "sparkles.tv"
        case .restart: return "restart.circle"
        case .shutDown: return "power"
        case .logOut: return "rectangle.portrait.and.arrow.right"
        case .showTrash: return "trash.circle"
        case .emptyTrash: return "trash"
        case .ejectAll: return "eject.fill"
        case .quitAll: return "xmark.circle"
        case .toggleDarkMode: return "circle.lefthalf.filled"
        case .toggleMute: return "speaker.slash"
        case .volumeUp: return "speaker.wave.3"
        case .volumeDown: return "speaker.wave.1"
        }
    }

    /// 기본으로 실행 전에 확인 창을 띄우는 명령 (명령별로 설정에서 바꿀 수 있다: `SystemCommandSettings.needsConfirmation`)
    var needsConfirmation: Bool {
        switch self {
        case .restart, .shutDown, .logOut, .emptyTrash, .quitAll: return true
        default: return false
        }
    }
}

/// 시스템 명령 항목의 payload 키
enum SystemCommandPayload {
    /// SystemCommand.rawValue
    static let command = "system.command"
    /// 앱 종료 대상 pid
    static let quitPID = "system.quit.pid"
    static let quitName = "system.quit.name"
    /// 가릴 앱 pid (`hide` 항목)
    static let hidePID = "system.hide.pid"
    /// 추출할 볼륨 경로
    static let ejectPath = "system.eject.path"
    /// 볼륨 설정 값 (0...100)
    static let volumeLevel = "system.volume.level"
}

/// F-11 시스템 명령. 키워드 없이 이름으로 찾는 명령(잠자기, 화면 잠금, 재시작, 휴지통 열기…)과 키워드 명령들:
/// - `quit [앱 이름]`: 실행 중인 앱 목록 (↩ 종료, ⌘↩ 강제 종료). 인자가 없으면 목록 끝에 "모든 앱 종료".
/// - `forcequit [앱 이름]`: 같은 목록, ↩ 가 강제 종료.
/// - `hide [앱 이름]`: 같은 목록, ↩ 가리기, ⌥↩ 그 앱만 남기고 다른 앱 모두 가리기.
/// 명령마다 끄기·추가 키워드·확인 창 여부를 설정에서 바꾼다 (`SystemCommandSettings`). 끈 명령은 이름으로 찾아지지 않는다.
/// - `eject [이름]`: 추출할 수 있는 볼륨 목록. 두 개 이상이면 맨 위에 "모든 디스크 추출".
/// - `vol [0~100 | up | down | mute]`: 볼륨 설정.
///
/// 기본 모드 매칭은 단어 시작 이상(접두·단어 시작·정확)만 받는다 (퍼지만 맞는 명령은 소음). 초성·자모 분해·한영 오타 변형 포함.
/// 볼륨 항목(‘USB’ 추출)도 기본 모드에서 "eject"/"추출" + 이름으로 찾을 수 있다.
/// 기본 모드는 2글자 이상 모든 질의에 불리므로 매칭 키로 먼저 거른 뒤 맞은 명령만 항목(부제)을 만들고, 볼륨 목록은 마운트 알림으로 무효화되는 캐시를 쓴다.
@MainActor
final class SystemCommandProvider: KeywordSearchProvider {
    let id = "system"
    private let features: FeatureSettings
    private let commandSettings: SystemCommandSettings
    private let runningApps: @MainActor () -> [SystemControl.RunningApp]
    private let volumes: @MainActor () -> [SystemControl.Volume]
    /// 추출할 수 있는 볼륨과 그 항목. 처음 필요할 때 `volumes()` 로 한 번 만들고, 볼륨이 붙거나 떨어지거나 이름이 바뀌었다는
    /// NSWorkspace 알림이 오면 버려 다음 검색에서 다시 만든다 (키 입력마다 마운트 목록·resourceValues 를 읽지 않도록).
    /// 실행 시점(SystemCommandAction 의 모든 디스크 추출, EjectVolumeAction)은 이 캐시를 쓰지 않는다.
    private var volumeCache: (volumes: [SystemControl.Volume], items: [SearchItem])?
    /// 캐시를 만들 때의 추출 범위·제외 목록. 설정이 바뀌면 캐시를 버린다.
    private var volumeCacheSettings: (scope: EjectScope, exclusions: [String])?
    /// 볼륨 알림을 받는 곳 (기본 NSWorkspace.shared.notificationCenter, 테스트는 따로 만든 센터를 넘긴다)
    private let volumeNotificationCenter: NotificationCenter
    /// 볼륨 알림 관찰 토큰 (deinit 에서 해제)
    nonisolated(unsafe) private var volumeObservers: [any NSObjectProtocol] = []

    init(
        features: FeatureSettings,
        commandSettings: SystemCommandSettings = .shared,
        runningApps: @escaping @MainActor () -> [SystemControl.RunningApp] = SystemControl.runningApps,
        volumes: (@MainActor () -> [SystemControl.Volume])? = nil,
        volumeNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.features = features
        self.commandSettings = commandSettings
        self.runningApps = runningApps
        // 기본: 이 프로바이더가 받은 설정의 추출 범위·제외로 고른 볼륨 (캐시 키와 같은 설정을 읽는다)
        self.volumes = volumes ?? { [commandSettings] in
            SystemControl.ejectableVolumes(scope: commandSettings.ejectScope, exclusions: commandSettings.ejectExclusions)
        }
        self.volumeNotificationCenter = volumeNotificationCenter
        observeVolumeChanges()
    }

    deinit {
        for observer in volumeObservers { volumeNotificationCenter.removeObserver(observer) }
    }

    private var quitKeywords: Set<String> { FeatureSettings.keywords(features.quitKeyword) }
    private var ejectKeywords: Set<String> { FeatureSettings.keywords(features.ejectKeyword) }
    private var volumeKeywords: Set<String> { FeatureSettings.keywords(features.volumeKeyword) }
    private var hideKeywords: Set<String> { FeatureSettings.keywords(commandSettings.hideKeyword) }
    private var forceQuitKeywords: Set<String> { FeatureSettings.keywords(commandSettings.forceQuitKeyword) }

    var keywords: Set<String> {
        guard features.systemCommandsEnabled else { return [] }
        return quitKeywords.union(ejectKeywords).union(volumeKeywords).union(hideKeywords).union(forceQuitKeywords)
    }

    var respondsOutsideKeywordMode: Bool { true }

    /// quit·eject·hide·forcequit 같은 낱말 키워드 뒤에 글자가 붙어도("hide and seek.mp4") 원문 전체로 보통 검색을 함께 돌린다
    func sharesQueryWithPlainSearch(keyword: String) -> Bool {
        WordKeyword.matches(keyword)
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int {
        if case .keyword = mode { return 0 }
        return 2
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard features.systemCommandsEnabled else { return [] }
        switch query.mode {
        case .keyword(let keyword) where quitKeywords.contains(keyword):
            return appItems(filter: query.text, purpose: .quit, keyword: keyword)
        case .keyword(let keyword) where forceQuitKeywords.contains(keyword):
            return appItems(filter: query.text, purpose: .forceQuit, keyword: keyword)
        case .keyword(let keyword) where hideKeywords.contains(keyword):
            return appItems(filter: query.text, purpose: .hide, keyword: keyword)
        case .keyword(let keyword) where ejectKeywords.contains(keyword):
            return ejectItems(filter: query.text, includeAll: true)
        case .keyword(let keyword) where volumeKeywords.contains(keyword):
            return volumeItems(argument: query.text, keyword: keyword)
        case .default:
            return defaultItems(for: query.text)
        default:
            return []
        }
    }

    // MARK: - 기본 모드

    /// 이름이 맞은 명령만 항목을 만든다. 부제(휴지통 항목 수, 오디오 상태, 다크 모드, 볼륨 이름)는 만드는 데 비용이 들기 때문이다.
    private func defaultItems(for text: String) -> [SearchItem] {
        let variants = QueryVariants.expand(text).all
        var items: [SearchItem] = []
        let trashWordOnly = Self.isTrashWordOnly(variants)
        for command in SystemCommand.allCases where commandSettings.isEnabled(command) && Self.matchesStrongly(variants, keys: matchKeys(for: command)) {
            // 사용자가 비우기의 키워드를 직접 정했으면(예: 'trash') 그 선택을 따른다. 기본 이름일 때만 '휴지통'·'trash' 낱말에서 뺀다.
            if command == .emptyTrash, trashWordOnly, commandSettings.customKeywords(for: .emptyTrash) == nil { continue }
            if command == .ejectAll {
                let volumes = cachedVolumes.volumes
                guard !volumes.isEmpty else { continue }
                items.append(commandItem(command, volumes: volumes))
            } else {
                items.append(commandItem(command, volumes: []))
            }
        }
        for item in cachedVolumes.items where Self.matchesStrongly(variants, keys: item.matchKeys) {
            items.append(item)
        }
        return items
    }

    static func matchesStrongly(_ variants: [String], keys: [String]) -> Bool {
        variants.contains { variant in
            guard let match = FuzzyMatcher.bestMatch(variant, keys: keys) else { return false }
            return match.kind >= .wordStart
        }
    }

    static func matchKeys(for names: [String]) -> [String] {
        names + names.flatMap(QueryVariants.hangulAuxiliaryKeys(for:))
    }

    /// 명령의 매칭 키 (이름 + 한글 초성·자모 분해 보조 키). 명령별로 한 번만 계산해 둔다.
    static func matchKeys(for command: SystemCommand) -> [String] {
        commandMatchKeys[command] ?? matchKeys(for: command.names)
    }

    /// 사용자가 바꾼 키워드로 만든 매칭 키 (바꾸지 않았으면 미리 계산한 키)
    func matchKeys(for command: SystemCommand) -> [String] {
        guard let custom = commandSettings.customKeywords(for: command) else { return Self.matchKeys(for: command) }
        return Self.matchKeys(for: custom)
    }

    /// '휴지통'·'trash' 낱말(또는 그 앞부분)만 친 질의인지. 이때는 되돌릴 수 없는 휴지통 비우기를 내지 않는다:
    /// 예전 버전에서 '휴지통' 으로 비우기를 고른 학습·래치가 있어도 '휴지통 열기' 가 맨 위에 오도록 (비우기는 '휴지통 비우기'·'emptytrash'·'empty trash').
    static func isTrashWordOnly(_ variants: [String]) -> Bool {
        variants.contains { variant in
            let typed = variant.lowercased().trimmingCharacters(in: .whitespaces)
            return !typed.isEmpty && trashWordKeys.contains { $0.hasPrefix(typed) }
        }
    }

    private static let trashWordKeys = matchKeys(for: ["휴지통", "trash"]).map { $0.lowercased() }

    private static let commandMatchKeys: [SystemCommand: [String]] = Dictionary(
        uniqueKeysWithValues: SystemCommand.allCases.map { ($0, matchKeys(for: $0.names)) }
    )

    // MARK: - 볼륨 캐시

    private var cachedVolumes: (volumes: [SystemControl.Volume], items: [SearchItem]) {
        let settings = (scope: commandSettings.ejectScope, exclusions: commandSettings.ejectExclusions)
        if let volumeCache, let volumeCacheSettings, volumeCacheSettings == settings { return volumeCache }
        volumeCacheSettings = settings
        let volumes = self.volumes()
        let cache = (volumes: volumes, items: volumes.map(Self.volumeItem))
        volumeCache = cache
        return cache
    }

    /// 볼륨을 붙이거나(디스크 이미지 열기, USB 꽂기) 떼거나 이름을 바꾸면 캐시를 버린다
    static let volumeChangeNotifications = [
        NSWorkspace.didMountNotification,
        NSWorkspace.didUnmountNotification,
        NSWorkspace.didRenameVolumeNotification,
    ]

    private func observeVolumeChanges() {
        for name in Self.volumeChangeNotifications {
            volumeObservers.append(volumeNotificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.volumeCache = nil }
            })
        }
    }

    // MARK: - 명령 항목

    private func commandItem(_ command: SystemCommand, volumes: [SystemControl.Volume]) -> SearchItem {
        SearchItem(
            id: "system:\(command.rawValue)",
            title: command.title,
            subtitle: subtitle(for: command, volumes: volumes),
            kind: .command,
            matchKeys: matchKeys(for: command),
            icon: .systemSymbol(command.symbol),
            payload: [
                SystemCommandPayload.command: command.rawValue,
                ActionRegistry.defaultActionPayloadKey: SystemCommandAction.actionID,
            ],
            kindPriority: 85
        )
    }

    private func subtitle(for command: SystemCommand, volumes: [SystemControl.Volume]) -> String {
        switch command {
        case .sleep: return "Mac 을 잠재웁니다"
        case .sleepDisplays: return "디스플레이를 끕니다 (암호 설정에 따라 잠김)"
        case .lockScreen: return "바로 잠금 화면으로 갑니다"
        case .screenSaver: return "화면 보호기를 시작합니다"
        case .restart: return confirmPrefix(command) + "재시작합니다"
        case .shutDown: return confirmPrefix(command) + "전원을 끕니다"
        case .logOut: return confirmPrefix(command) + "로그아웃합니다"
        case .showTrash: return "Finder 에서 휴지통을 엽니다"
        case .emptyTrash:
            if let count = SystemControl.trashItemCount() {
                return count == 0 ? "휴지통이 비어 있습니다" : confirmPrefix(command) + "휴지통의 항목 \(count)개를 영구히 지웁니다"
            }
            return confirmPrefix(command) + "휴지통을 영구히 비웁니다"
        case .ejectAll: return volumes.map(\.name).joined(separator: ", ")
        case .quitAll: return confirmPrefix(command) + "Finder 를 뺀 모든 앱을 종료합니다"
        case .toggleDarkMode: return SystemControl.isDarkMode ? "지금 다크 모드 → 라이트 모드" : "지금 라이트 모드 → 다크 모드"
        case .toggleMute, .volumeUp, .volumeDown: return AudioOutput.statusText
        }
    }

    /// 부제 머리: 확인 창을 띄우는 명령이면 "확인 후 "
    private func confirmPrefix(_ command: SystemCommand) -> String {
        commandSettings.needsConfirmation(command) ? "확인 후 " : ""
    }

    // MARK: - quit · forcequit · hide

    /// 실행 중인 앱 목록을 무엇에 쓰는지
    enum AppPurpose {
        case quit, forceQuit, hide

        var keywordHint: String {
            switch self {
            case .quit: return "quit"
            case .forceQuit: return "forcequit"
            case .hide: return "hide"
            }
        }
    }

    /// - Parameter keyword: 사용자가 친 키워드 (안내 줄 문구에 그대로 쓴다)
    private func appItems(filter text: String, purpose: AppPurpose, keyword: String) -> [SearchItem] {
        let apps = runningApps()
        var items: [SearchItem]
        if text.isEmpty {
            items = apps.map { Self.appItem($0, purpose: purpose) }
        } else {
            let variants = QueryVariants.expand(text).all
            var scored: [(item: SearchItem, score: Double)] = []
            for app in apps {
                let item = Self.appItem(app, purpose: purpose)
                var best: Double?
                for variant in variants {
                    if let match = FuzzyMatcher.bestMatch(variant, keys: item.matchKeys), match.score > (best ?? -1) { best = match.score }
                }
                if let best { scored.append((item, best)) }
            }
            items = scored.sorted { $0.score > $1.score }.map(\.item)
        }
        if purpose == .quit, Self.wantsAll(text), apps.count > 1, commandSettings.isEnabled(.quitAll) {
            items.append(commandItem(.quitAll, volumes: []))
        }
        if items.isEmpty {
            let verb = purpose == .hide ? "가릴" : "종료할"
            let message = text.isEmpty ? "\(verb) 수 있는 앱이 없습니다" : "실행 중인 앱 중 ‘\(text)’ 와(과) 맞는 앱이 없습니다"
            items.append(Self.hintItem(id: "system:\(purpose.keywordHint):none", title: message, subtitle: "\(keyword) 뒤에 실행 중인 앱 이름을 적으세요", symbol: "xmark.app"))
        }
        return items
    }

    static func quitItem(_ app: SystemControl.RunningApp) -> SearchItem {
        appItem(app, purpose: .quit)
    }

    static func appItem(_ app: SystemControl.RunningApp, purpose: AppPurpose) -> SearchItem {
        let key = app.bundleIdentifier ?? "pid\(app.pid)"
        let title: String
        let subtitle: String
        var payload: [String: String]
        switch purpose {
        case .quit:
            title = "‘\(app.name)’ 종료"
            subtitle = "↩ 종료 · ⌘↩ 강제 종료"
            payload = [SystemCommandPayload.quitPID: String(app.pid), ActionRegistry.defaultActionPayloadKey: QuitAppAction.actionID]
        case .forceQuit:
            title = "‘\(app.name)’ 강제 종료"
            subtitle = "↩ 강제 종료 (저장하지 않은 작업은 사라집니다)"
            payload = [SystemCommandPayload.quitPID: String(app.pid), ActionRegistry.defaultActionPayloadKey: ForceQuitAppAction.actionID]
        case .hide:
            title = "‘\(app.name)’ 가리기"
            subtitle = "↩ 가리기 · ⌥↩ 이 앱만 남기고 모두 가리기"
            payload = [SystemCommandPayload.hidePID: String(app.pid), ActionRegistry.defaultActionPayloadKey: HideAppAction.actionID]
        }
        payload[SystemCommandPayload.quitName] = app.name
        return SearchItem(
            id: "system:\(purpose.keywordHint):\(key)",
            title: title,
            subtitle: subtitle,
            kind: .command,
            matchKeys: matchKeys(for: [app.name] + (app.bundlePath.map { [URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent] } ?? [])),
            icon: app.bundlePath.map(IconHint.fileAtPath) ?? .systemSymbol("app"),
            payload: payload,
            kindPriority: 85
        )
    }

    // MARK: - eject

    private func ejectItems(filter text: String, includeAll: Bool) -> [SearchItem] {
        let (volumes, volumeItems) = cachedVolumes
        guard !volumes.isEmpty else {
            return [Self.hintItem(id: "system:eject:none", title: "추출할 디스크가 없습니다", subtitle: "외장 디스크, 디스크 이미지, 네트워크 볼륨이 여기에 나옵니다", symbol: "eject")]
        }
        var items: [SearchItem] = []
        if includeAll, commandSettings.isEnabled(.ejectAll), Self.wantsAll(text), volumes.count > 1 || !text.isEmpty {
            items.append(commandItem(.ejectAll, volumes: volumes))
        }
        let variants = QueryVariants.expand(text).all
        for (volume, item) in zip(volumes, volumeItems) {
            if text.isEmpty || variants.contains(where: { FuzzyMatcher.match($0, in: volume.name) != nil }) {
                items.append(item)
            }
        }
        return items
    }

    static func volumeItem(_ volume: SystemControl.Volume) -> SearchItem {
        SearchItem(
            id: "system:eject:\(volume.url.path)",
            title: "‘\(volume.name)’ 추출",
            subtitle: volume.url.path,
            kind: .command,
            matchKeys: matchKeys(for: ["eject \(volume.name)", "추출 \(volume.name)", "\(volume.name) 추출"]),
            icon: .fileAtPath(volume.url.path),
            payload: [
                SystemCommandPayload.ejectPath: volume.url.path,
                ActionRegistry.defaultActionPayloadKey: EjectVolumeAction.actionID,
            ],
            kindPriority: 85
        )
    }

    // MARK: - vol

    private func volumeItems(argument text: String, keyword: String) -> [SearchItem] {
        let lowered = text.lowercased()
        let status = AudioOutput.statusText
        if let level = Int(lowered.trimmingCharacters(in: CharacterSet(charactersIn: "% "))), (0...100).contains(level) {
            return [SearchItem(
                id: "system:volume:set",
                title: "볼륨을 \(level)%로",
                subtitle: status,
                kind: .command,
                icon: .systemSymbol(level == 0 ? "speaker.slash" : "speaker.wave.2"),
                payload: [
                    SystemCommandPayload.volumeLevel: String(level),
                    ActionRegistry.defaultActionPayloadKey: SetVolumeAction.actionID,
                ],
                kindPriority: 85
            )]
        }
        let commands: [SystemCommand]
        switch lowered {
        case "": commands = [.volumeUp, .volumeDown, .toggleMute]
        case "up", "+", "올리기", "크게": commands = [.volumeUp]
        case "down", "-", "내리기", "작게": commands = [.volumeDown]
        case "mute", "unmute", "음소거": commands = [.toggleMute]
        default:
            return [Self.hintItem(id: "system:volume:usage", title: "\(keyword) [0~100 | up | down | mute]", subtitle: "“\(text)” 을(를) 이해하지 못했습니다 · \(status)", symbol: "speaker.wave.2")]
        }
        return commands.map { commandItem($0, volumes: []) }
    }

    // MARK: -

    /// 인자가 없거나 "all"/"모두"/"전부" 면 "모두 …" 항목을 붙인다
    private static func wantsAll(_ text: String) -> Bool {
        text.isEmpty || matchesStrongly(QueryVariants.expand(text).all, keys: allKeys)
    }

    private static let allKeys = matchKeys(for: ["all", "모두", "전부"])

    static func hintItem(id: String, title: String, subtitle: String, symbol: String) -> SearchItem {
        SearchItem(
            id: id,
            title: title,
            subtitle: subtitle,
            kind: .command,
            icon: .systemSymbol(symbol),
            payload: HintPayload.payload(subtitle),
            kindPriority: 85
        )
    }
}
