import Foundation
import Observation
import ToktokCore

/// 설치된 워크플로 하나 (폴더 + 파싱한 info.plist)
struct InstalledWorkflow: Identifiable, Equatable {
    enum Source: String, Equatable {
        /// Alfred 환경설정 폴더(`Alfred.alfredpreferences/workflows/`)에서 읽음. 파일은 건드리지 않는다.
        case alfred
        /// `.alfredworkflow` 를 톡톡 폴더(`~/Library/Application Support/Toktok/Workflows/`)에 풀어 설치함
        case toktok
    }

    /// "alfred:user.workflow.XXXX" / "toktok:폴더이름". 설정 저장 키.
    let id: String
    let folder: URL
    let source: Source
    let workflow: AlfredWorkflow
    /// 워크플로 폴더의 icon.png (있을 때)
    let iconPath: String?

    var name: String { workflow.name.isEmpty ? folder.lastPathComponent : workflow.name }

    /// 캐시·데이터 폴더 이름. 번들 ID 를 `WorkflowFolderName.sanitize` 로 거르고, 비었거나 쓸 수 없으면(`..` 등) 폴더 이름.
    var dataFolderName: String {
        WorkflowFolderName.sanitize(workflow.bundleID)
            ?? WorkflowFolderName.sanitize(folder.lastPathComponent)
            ?? WorkflowStore.fallbackDataFolderName
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.folder == rhs.folder && lhs.workflow == rhs.workflow && lhs.iconPath == rhs.iconPath
    }
}

/// 키워드 하나가 가리키는 워크플로 객체
struct WorkflowKeywordBinding: Equatable {
    let workflow: InstalledWorkflow
    let object: AlfredObject
    let keyword: String
}

/// 워크플로 저장소: Alfred 환경설정 폴더와 톡톡 폴더에서 워크플로를 찾아 읽고, 활성화 여부·사용자 설정 변수를 UserDefaults 에 둔다.
///
/// - 새로 발견된 워크플로는 꺼져 있다 (보안: 설정 창에서 켜야 돌아간다).
/// - Alfred 폴더는 `~/Library/Application Support/Alfred/prefs.json` 의 `current` → `~/Documents/Alfred.alfredpreferences`
///   → `~/Library/Application Support/Alfred/Alfred.alfredpreferences` 순으로 찾는다. 설정에서 직접 지정할 수도 있다.
/// - 캐시·데이터 폴더는 톡톡 자체 경로를 쓰고, 처음 만들 때 Alfred 의 같은 번들 ID 폴더가 있으면 한 번 복사한다.
@MainActor
@Observable
final class WorkflowStore {
    /// 앱이 쓰는 저장소. 워크플로 폴더를 지켜본다 (테스트가 만드는 저장소는 `startWatchingFolders` 를 부를 때만).
    static let shared: WorkflowStore = {
        let store = WorkflowStore()
        store.startWatchingFolders()
        return store
    }()

    private(set) var workflows: [InstalledWorkflow] = [] {
        didSet { revision += 1 }
    }
    /// 목록을 다시 읽을 때마다(설치·삭제·경로 변경 포함) 1 씩 는다. WorkflowProvider 가 아이콘 캐시를 비우는 데 쓴다.
    private(set) var revision = 0
    /// 마지막으로 찾은 Alfred 워크플로 폴더 (없으면 nil)
    private(set) var alfredWorkflowsFolder: URL?
    /// 읽기 실패 등 마지막 문제 (설정 창 표시용)
    private(set) var lastError: String?
    /// info.plist 를 읽지 못한 폴더들
    private(set) var unreadableFolders: [String] = []

    let toktokWorkflowsFolder: URL

    private let defaults: UserDefaults
    private let alfredFolderOverride: URL?

    /// 켜진 워크플로 ID 들
    private(set) var enabledIDs: Set<String> {
        didSet { defaults.set(enabledIDs.sorted(), forKey: Keys.enabled) }
    }
    /// 워크플로 ID → 사용자 설정 변수 덮어쓰기
    private(set) var variableOverrides: [String: [String: String]] {
        didSet {
            if let data = try? JSONEncoder().encode(variableOverrides) { defaults.set(data, forKey: Keys.variables) }
        }
    }
    /// 사용자가 직접 지정한 Alfred 환경설정(.alfredpreferences) 경로. nil 이면 자동 감지.
    var alfredPreferencesPath: String? {
        didSet {
            defaults.set(alfredPreferencesPath, forKey: Keys.alfredPreferences)
            reload()
        }
    }
    /// 스크립트 실행 제한 시간(초)
    var scriptTimeout: Double {
        didSet { defaults.set(scriptTimeout, forKey: Keys.timeout) }
    }
    /// 켜진 워크플로의 핫키를 전역 단축키로 등록할지 (전체 스위치, 기본 켜짐)
    var hotkeysEnabled: Bool {
        didSet { defaults.set(hotkeysEnabled, forKey: Keys.hotkeysEnabled) }
    }
    /// 사용자가 설정 창에서 끈 핫키 (`HotkeyCandidate.id`: "<워크플로 ID>#<객체 uid>")
    private(set) var disabledHotkeyIDs: Set<String> {
        didSet { defaults.set(disabledHotkeyIDs.sorted(), forKey: Keys.disabledHotkeys) }
    }
    /// 사용자가 설정 창에서 정한 핫키 조합 (`HotkeyCandidate.id` → 조합, nil 이면 "키 없음"). info.plist 는 고치지 않는다 (workflows-9).
    private(set) var hotkeyOverrides: [String: HotkeyCombo?] {
        didSet { defaults.set(Self.encodeOverrides(hotkeyOverrides), forKey: Keys.hotkeyOverrides) }
    }
    /// 폴더 감시 (Alfred 쪽에서 워크플로를 고치거나 설치하면 다시 읽는다, leftovers-10)
    @ObservationIgnored private var folderWatcher: WorkflowFolderWatcher?
    @ObservationIgnored private var watchDebounce: Duration = .seconds(1)

    private enum Keys {
        static let enabled = "workflows.enabled"
        static let variables = "workflows.variables"
        static let alfredPreferences = "workflows.alfredPreferencesPath"
        static let timeout = "workflows.scriptTimeout"
        static let hotkeysEnabled = "workflows.hotkeys.enabled"
        static let disabledHotkeys = "workflows.hotkeys.disabled"
        static let hotkeyOverrides = "workflows.hotkeys.overrides"
    }

    /// - Parameters:
    ///   - defaults: 설정 저장소. 테스트는 별도 suite 를 준다.
    ///   - toktokWorkflowsFolder: `.alfredworkflow` 설치 폴더. 기본 `~/Library/Application Support/Toktok/Workflows`.
    ///   - alfredWorkflowsFolder: 지정하면 자동 감지 대신 이 폴더(`…/workflows`)를 읽는다. 테스트용.
    /// 톡톡 설치분을 지울 때 휴지통으로 보내는 함수 (테스트는 임시 폴더로 옮기는 가짜: 사용자 휴지통에 닿지 않게)
    private let moveToTrash: (URL) throws -> Void

    init(
        defaults: UserDefaults = .standard, toktokWorkflowsFolder: URL? = nil, alfredWorkflowsFolder: URL? = nil,
        moveToTrash: ((URL) throws -> Void)? = nil
    ) {
        self.moveToTrash = moveToTrash ?? { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
        self.defaults = defaults
        self.toktokWorkflowsFolder = toktokWorkflowsFolder ?? Self.applicationSupportFolder.appendingPathComponent("Workflows", isDirectory: true)
        self.alfredFolderOverride = alfredWorkflowsFolder
        enabledIDs = Set(defaults.stringArray(forKey: Keys.enabled) ?? [])
        if let data = defaults.data(forKey: Keys.variables), let decoded = try? JSONDecoder().decode([String: [String: String]].self, from: data) {
            variableOverrides = decoded
        } else {
            variableOverrides = [:]
        }
        alfredPreferencesPath = defaults.string(forKey: Keys.alfredPreferences)
        scriptTimeout = defaults.object(forKey: Keys.timeout) as? Double ?? 10
        hotkeysEnabled = defaults.object(forKey: Keys.hotkeysEnabled) as? Bool ?? true
        disabledHotkeyIDs = Set(defaults.stringArray(forKey: Keys.disabledHotkeys) ?? [])
        hotkeyOverrides = Self.decodeOverrides(defaults.dictionary(forKey: Keys.hotkeyOverrides))
        reload()
    }

    // MARK: - 경로

    nonisolated static var applicationSupportFolder: URL {
        AppDataLocation.applicationSupport
    }

    nonisolated static var cachesFolder: URL {
        AppDataLocation.caches
    }

    /// Alfred 의 환경설정 폴더(.alfredpreferences)를 찾는다. 없으면 nil.
    static func detectAlfredPreferences(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        let prefsJSON = home.appendingPathComponent("Library/Application Support/Alfred/prefs.json")
        if let data = try? Data(contentsOf: prefsJSON),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let current = json["current"] as? String {
            candidates.append(URL(fileURLWithPath: (current as NSString).expandingTildeInPath, isDirectory: true))
        }
        candidates.append(home.appendingPathComponent("Documents/Alfred.alfredpreferences", isDirectory: true))
        candidates.append(home.appendingPathComponent("Library/Application Support/Alfred/Alfred.alfredpreferences", isDirectory: true))
        return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("workflows").path) }
    }

    /// 워크플로의 캐시 폴더 (`alfred_workflow_cache` 에 해당). 없으면 만들고, Alfred 폴더가 있으면 처음 한 번 복사한다.
    func cacheFolder(for workflow: InstalledWorkflow) -> URL {
        provisionedFolder(
            base: Self.cachesFolder.appendingPathComponent("Workflow Data", isDirectory: true),
            alfredBase: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches/com.runningwithcrayons.Alfred/Workflow Data", isDirectory: true),
            name: workflow.dataFolderName
        )
    }

    /// 워크플로의 데이터 폴더 (`alfred_workflow_data` 에 해당)
    func dataFolder(for workflow: InstalledWorkflow) -> URL {
        provisionedFolder(
            base: Self.applicationSupportFolder.appendingPathComponent("Workflow Data", isDirectory: true),
            alfredBase: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Alfred/Workflow Data", isDirectory: true),
            name: workflow.dataFolderName
        )
    }

    /// 캐시·데이터 폴더 이름을 끝내 정하지 못했을 때 쓰는 이름 (`dataFolderName` 이 이미 거르므로 보통은 쓰이지 않는다)
    nonisolated static let fallbackDataFolderName = "_unnamed"

    private func provisionedFolder(base: URL, alfredBase: URL, name: String) -> URL {
        let fm = FileManager.default
        var name = name
        // name 은 dataFolderName 에서 걸렀지만, 만들거나 Alfred 폴더에서 복사하기 전에 base 바로 아래인지 한 번 더 본다
        if !WorkflowFolderName.isDirectChild(base.appendingPathComponent(name, isDirectory: true), of: base)
            || !WorkflowFolderName.isDirectChild(alfredBase.appendingPathComponent(name, isDirectory: true), of: alfredBase) {
            DebugLog.log("workflow data: unsafe folder name \(name.debugDescription) → \(Self.fallbackDataFolderName)")
            name = Self.fallbackDataFolderName
        }
        let folder = base.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: folder.path) { return folder }
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        let alfredFolder = alfredBase.appendingPathComponent(name, isDirectory: true)
        if fm.fileExists(atPath: alfredFolder.path), (try? fm.copyItem(at: alfredFolder, to: folder)) != nil {
            DebugLog.log("workflow data: copied Alfred folder \(alfredFolder.path) → \(folder.path)")
            return folder
        }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // MARK: - 읽기

    /// 두 폴더를 다시 훑는다. 설정 창의 "다시 읽기", 설치 뒤, 경로 변경 뒤에 부른다.
    func reload() {
        var found: [InstalledWorkflow] = []
        var unreadable: [String] = []
        let alfredFolder: URL?
        if let override = alfredFolderOverride {
            alfredFolder = override
        } else if let path = alfredPreferencesPath, !path.isEmpty {
            alfredFolder = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).appendingPathComponent("workflows", isDirectory: true)
        } else {
            alfredFolder = Self.detectAlfredPreferences()?.appendingPathComponent("workflows", isDirectory: true)
        }
        alfredWorkflowsFolder = alfredFolder
        if let alfredFolder {
            found += scan(alfredFolder, source: .alfred, unreadable: &unreadable)
        }
        found += scan(toktokWorkflowsFolder, source: .toktok, unreadable: &unreadable)
        found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        workflows = found
        unreadableFolders = unreadable
        lastError = nil
        DebugLog.log("workflows: loaded \(found.count) (alfred=\(alfredFolder?.path ?? "-") toktok=\(toktokWorkflowsFolder.path)) enabled=\(enabledIDs.count)")
        rewatchIfNeeded()
    }

    private func scan(_ root: URL, source: InstalledWorkflow.Source, unreadable: inout [String]) -> [InstalledWorkflow] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return [] }
        var result: [InstalledWorkflow] = []
        for folder in entries {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let plist = folder.appendingPathComponent("info.plist")
            guard fm.fileExists(atPath: plist.path) else { continue }
            do {
                let workflow = try AlfredWorkflowParser.parse(data: Data(contentsOf: plist))
                let icon = folder.appendingPathComponent("icon.png").path
                result.append(InstalledWorkflow(
                    id: "\(source.rawValue):\(folder.lastPathComponent)",
                    folder: folder,
                    source: source,
                    workflow: workflow,
                    iconPath: fm.fileExists(atPath: icon) ? icon : nil
                ))
            } catch {
                unreadable.append(folder.lastPathComponent)
                DebugLog.log("workflows: cannot read \(plist.path): \(error.localizedDescription)")
            }
        }
        return result
    }

    // MARK: - 활성화

    func isEnabled(_ workflow: InstalledWorkflow) -> Bool {
        enabledIDs.contains(workflow.id) && !workflow.workflow.isDisabled
    }

    func setEnabled(_ enabled: Bool, for workflow: InstalledWorkflow) {
        if enabled { enabledIDs.insert(workflow.id) } else { enabledIDs.remove(workflow.id) }
        DebugLog.log("workflows: \(workflow.id) enabled=\(enabled)")
    }

    var enabledWorkflows: [InstalledWorkflow] {
        workflows.filter(isEnabled)
    }

    func workflow(id: String) -> InstalledWorkflow? {
        workflows.first { $0.id == id }
    }

    /// 워크플로의 키워드 바인딩. 키워드 안의 `{var:name}` 을 `resolvedVariables(for:)` 로 치환한다 (plist 순).
    /// Alfred 워크플로는 키워드를 `{var:keyword}` 로 두고 사용자 설정 항목의 기본값("gh")으로 정하는 경우가 흔하다.
    /// 치환 결과가 비면(변수가 없거나 사용자가 비워 둠) 그 바인딩은 뺀다.
    /// `first||second` 처럼 키워드를 여럿 쓴 객체는 키워드마다 바인딩이다 (workflows-16). 변수 값에 `||` 가 든 경우도 치환 뒤 한 번 더 나눈다.
    func keywordBindings(of workflow: InstalledWorkflow) -> [AlfredKeywordBinding] {
        let bindings = workflow.workflow.keywordBindings
        guard bindings.contains(where: { $0.keyword.contains("{") }) else { return bindings }
        let variables = resolvedVariables(for: workflow)
        return bindings.flatMap { binding -> [AlfredKeywordBinding] in
            let keyword = AlfredTemplate.substitute(binding.keyword, query: "", variables: variables)
            return AlfredKeywordList.split(keyword).map { AlfredKeywordBinding(keyword: $0, objectUID: binding.objectUID) }
        }
    }

    /// 켜진 워크플로들의 키워드 (`{var:…}` 치환 뒤, 소문자). SearchCoordinator 가 QueryParser 에 넘긴다.
    var enabledKeywords: Set<String> {
        Set(enabledWorkflows.flatMap { keywordBindings(of: $0).map { $0.keyword.lowercased() } })
    }

    /// 키워드(소문자)로 부를 수 있는 객체들 (워크플로 이름순, 같은 워크플로 안에서는 plist 순).
    /// 바인딩의 `keyword` 는 `{var:…}` 를 치환한 값이다 (WorkflowProvider 가 자동완성 접두와 `alfred_workflow_keyword` 에 쓴다).
    func bindings(for keyword: String) -> [WorkflowKeywordBinding] {
        let key = keyword.lowercased()
        var result: [WorkflowKeywordBinding] = []
        for installed in enabledWorkflows {
            for binding in keywordBindings(of: installed) where binding.keyword.lowercased() == key {
                if let object = installed.workflow.object(uid: binding.objectUID) {
                    result.append(WorkflowKeywordBinding(workflow: installed, object: object, keyword: binding.keyword))
                }
            }
        }
        return result
    }

    // MARK: - 폴더 감시 (leftovers-10)

    /// Alfred 워크플로 폴더와 톡톡 설치 폴더를 지켜보다가 info.plist 가 바뀌거나 워크플로 폴더가 생기고 없어지면 다시 읽는다.
    /// 스크립트가 워크플로 폴더 안에 쓰는 캐시 파일 같은 변화는 무시한다. 폴더 경로가 바뀌면(설정·자동 감지) 새 경로로 다시 건다.
    /// - Parameter debounce: 변화가 잦아든 뒤 이만큼 기다렸다 한 번 읽는다
    func startWatchingFolders(debounce: Duration = .seconds(1)) {
        watchDebounce = debounce
        let roots = [alfredWorkflowsFolder, toktokWorkflowsFolder].compactMap { $0 }
        // 같은 뿌리를 같은 경로로 보고 있으면 그대로 (없던 뿌리가 생겼으면 경로가 달라져 다시 건다)
        if let folderWatcher, folderWatcher.roots == roots, folderWatcher.watchedPaths == WorkflowFolderWatcher.watchablePaths(for: roots) { return }
        folderWatcher?.stop()
        let watcher = WorkflowFolderWatcher(roots: roots, debounce: debounce) { [weak self] in
            guard let self else { return }
            DebugLog.log("workflows: folder changed, reloading")
            self.reload() // reload 가 경로가 바뀌었으면 감시를 다시 건다
        }
        watcher.start()
        folderWatcher = watcher
    }

    /// 감시 중이면 지금 경로로 다시 건다 (reload·경로 변경·설치 뒤)
    private func rewatchIfNeeded() {
        guard folderWatcher != nil else { return }
        startWatchingFolders(debounce: watchDebounce)
    }

    func stopWatchingFolders() {
        folderWatcher?.stop()
        folderWatcher = nil
    }

    var isWatchingFolders: Bool { folderWatcher != nil }

    // MARK: - 핫키

    /// 핫키의 실제 조합: 사용자가 정한 것(있으면, "키 없음" 포함) → info.plist 의 것
    func effectiveHotkeyCombo(id: String, trigger: AlfredHotkeyTrigger) -> HotkeyCombo? {
        if let override = hotkeyOverrides[id] { return override }
        return trigger.combo
    }

    /// 사용자가 정한 조합이 있는지 (있으면 설정 창에 "기본값" 이 보인다)
    func hasHotkeyOverride(id: String) -> Bool {
        hotkeyOverrides[id] != nil
    }

    /// 조합을 정한다. info.plist 의 조합과 같으면 덮어쓰기를 지운다. `nil` 은 "키 없음" (plist 에 키가 있어도 등록하지 않는다).
    func setHotkeyOverride(_ combo: HotkeyCombo?, id: String, trigger: AlfredHotkeyTrigger) {
        if combo == trigger.combo {
            hotkeyOverrides[id] = nil
        } else {
            hotkeyOverrides[id] = .some(combo)
        }
        DebugLog.log("workflows: hotkey \(id) override=\(combo?.displayString() ?? "none")")
    }

    func resetHotkeyOverride(id: String) {
        hotkeyOverrides[id] = nil
    }

    /// 덮어쓴 조합을 트리거에 넣는다 (키 이름은 키 코드 표로 다시 만든다)
    static func applying(_ override: HotkeyCombo??, to trigger: AlfredHotkeyTrigger) -> AlfredHotkeyTrigger {
        guard let override else { return trigger }
        var trigger = trigger
        if let combo = override {
            trigger.keyCode = combo.keyCode
            trigger.modifiers = combo.modifiers
            trigger.keyString = KeyCodeNames.name(for: combo.keyCode) ?? "key\(combo.keyCode)"
        } else {
            trigger.keyCode = 0
            trigger.keyString = ""
            trigger.modifiers = []
        }
        return trigger
    }

    /// UserDefaults 모양: {id: {"keyCode": n, "modifiers": n}} ("키 없음" 은 keyCode -1)
    private static func encodeOverrides(_ overrides: [String: HotkeyCombo?]) -> [String: [String: Int]] {
        overrides.mapValues { combo in ["keyCode": combo?.keyCode ?? -1, "modifiers": combo?.modifiers.rawValue ?? 0] }
    }

    private static func decodeOverrides(_ raw: [String: Any]?) -> [String: HotkeyCombo?] {
        var result: [String: HotkeyCombo?] = [:]
        for (id, value) in raw ?? [:] {
            guard let entry = value as? [String: Int], let keyCode = entry["keyCode"] else { continue }
            result[id] = keyCode < 0 ? .some(nil) : .some(HotkeyCombo(keyCode: keyCode, modifiers: AlfredModifiers(rawValue: entry["modifiers"] ?? 0)))
        }
        return result
    }

    func isHotkeyEnabled(id: String) -> Bool {
        !disabledHotkeyIDs.contains(id)
    }

    func setHotkeyEnabled(_ enabled: Bool, id: String) {
        if enabled { disabledHotkeyIDs.remove(id) } else { disabledHotkeyIDs.insert(id) }
        DebugLog.log("workflows: hotkey \(id) enabled=\(enabled)")
    }

    /// 등록 후보: 켜진 워크플로의 핫키 객체 전부 (워크플로 이름순, 같은 워크플로 안에서는 plist 순).
    /// 전체 스위치와 사용자 끄기는 `isEnabled` 에 반영한다. 계획은 `HotkeyPlanner` (ToktokCore), 등록은 WorkflowHotkeyController.
    var hotkeyCandidates: [HotkeyCandidate] {
        enabledWorkflows.flatMap { installed in
            installed.workflow.hotkeyTriggers.compactMap { object -> HotkeyCandidate? in
                guard case .hotkey(let trigger) = object.config else { return nil }
                let id = HotkeyCandidate.id(workflowID: installed.id, objectUID: object.uid)
                return HotkeyCandidate(
                    workflowID: installed.id,
                    workflowName: installed.name,
                    objectUID: object.uid,
                    trigger: Self.applying(hotkeyOverrides[id], to: trigger),
                    isEnabled: hotkeysEnabled && !disabledHotkeyIDs.contains(id)
                )
            }
        }
    }

    // MARK: - 변수

    /// 실행에 넘길 변수: 워크플로 변수 ← 사용자 설정 기본값 ← 사용자가 설정 창에서 바꾼 값
    func resolvedVariables(for workflow: InstalledWorkflow) -> [String: String] {
        workflow.workflow.resolvedVariables(overrides: variableOverrides[workflow.id] ?? [:])
    }

    func overrides(for workflow: InstalledWorkflow) -> [String: String] {
        variableOverrides[workflow.id] ?? [:]
    }

    func setVariable(_ name: String, value: String?, for workflow: InstalledWorkflow) {
        var bucket = variableOverrides[workflow.id] ?? [:]
        bucket[name] = value
        if bucket.isEmpty { variableOverrides[workflow.id] = nil } else { variableOverrides[workflow.id] = bucket }
    }

    func resetVariables(for workflow: InstalledWorkflow) {
        variableOverrides[workflow.id] = nil
    }

    // MARK: - 설치

    enum InstallError: LocalizedError {
        case notAnArchive(String)
        case missingInfoPlist
        case extractionFailed(String)
        /// 폴더 이름이 설치 폴더 바로 아래를 가리키지 않는다 (아무것도 지우거나 옮기지 않았다)
        case unsafeFolderName(String)

        var errorDescription: String? {
            switch self {
            case .notAnArchive(let name): return "\(name) 은(는) .alfredworkflow 파일이 아닙니다"
            case .missingInfoPlist: return "압축 안에 info.plist 가 없습니다"
            case .extractionFailed(let reason): return "압축을 풀지 못했습니다: \(reason)"
            case .unsafeFolderName(let name): return "설치 폴더 이름 \"\(name)\" 이(가) 워크플로 폴더 밖을 가리켜 설치하지 않았습니다"
            }
        }
    }

    /// `.alfredworkflow`(zip) 를 톡톡 폴더에 푼다. 폴더 이름은 번들 ID(없거나 쓸 수 없으면 파일 이름, 그것도 안 되면 임의 이름)를
    /// `WorkflowFolderName.sanitize` 로 거른 것. 같은 이름이 있으면 덮어쓴다.
    ///
    /// 새로 설치된 워크플로는 꺼진 상태다. 켜 둔 워크플로를 덮어쓸 때 info.plist(값 비교)나 다른 파일 내용이 바뀌었으면 끈다
    /// (다른 출처의 새 스크립트가 검토 없이 켜진 채 들어오지 않도록). 내용이 같으면 켜 둔 채로 둔다.
    /// 사용자 설정 변수(API 키 등)는 어느 경우든 지우지 않는다.
    @discardableResult
    func install(archive: URL) throws -> InstalledWorkflow {
        let fm = FileManager.default
        guard ["alfredworkflow", "zip"].contains(archive.pathExtension.lowercased()) else {
            throw InstallError.notAnArchive(archive.lastPathComponent)
        }
        let staging = fm.temporaryDirectory.appendingPathComponent("toktok-workflow-install-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        // ditto 는 zip 안의 상대 경로 탈출(../)을 막고 리소스 포크도 알아서 처리한다.
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, staging.path]
        let errorPipe = Pipe()
        ditto.standardError = errorPipe
        ditto.standardOutput = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            let message = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw InstallError.extractionFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // info.plist 가 최상위에 있거나 폴더 하나 아래에 있을 수 있다
        var root = staging
        if !fm.fileExists(atPath: root.appendingPathComponent("info.plist").path) {
            let subfolders = (try? fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            if let only = subfolders.first(where: { fm.fileExists(atPath: $0.appendingPathComponent("info.plist").path) }) {
                root = only
            } else {
                throw InstallError.missingInfoPlist
            }
        }
        let workflow = try AlfredWorkflowParser.parse(data: Data(contentsOf: root.appendingPathComponent("info.plist")))
        // bundleid 는 작성자가 마음대로 쓰는 값이다. ".." 를 그대로 쓰면 아래의 덮어쓰기가 톡톡 폴더 전체를 지운다.
        let folderName = WorkflowFolderName.sanitize(workflow.bundleID)
            ?? WorkflowFolderName.sanitize(archive.deletingPathExtension().lastPathComponent)
            ?? "workflow-\(UUID().uuidString)"
        try fm.createDirectory(at: toktokWorkflowsFolder, withIntermediateDirectories: true)
        let destination = toktokWorkflowsFolder.appendingPathComponent(folderName, isDirectory: true)
        // 지우기 전 마지막 확인: 설치 폴더 바로 아래가 아니면 아무것도 건드리지 않는다
        guard WorkflowFolderName.isDirectChild(destination, of: toktokWorkflowsFolder) else {
            DebugLog.log("workflows: refused install of \(archive.lastPathComponent): unsafe folder name \(folderName.debugDescription)")
            throw InstallError.unsafeFolderName(folderName)
        }
        let id = "\(InstalledWorkflow.Source.toktok.rawValue):\(folderName)"
        // 켜 둔 id 인데 폴더가 없으면(직접 지움) 새 설치로 보고 끈다. 폴더가 있으면 내용이 같을 때만 켜 둔다.
        var keepsEnabled = false
        let replacesExisting = fm.fileExists(atPath: destination.path)
        if replacesExisting {
            if enabledIDs.contains(id) {
                let previous = self.workflow(id: id)?.workflow
                    ?? (try? AlfredWorkflowParser.parse(data: Data(contentsOf: destination.appendingPathComponent("info.plist"))))
                keepsEnabled = previous == workflow && Self.filesMatch(new: root, existing: destination)
            }
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: root, to: destination)
        DebugLog.log("workflows: installed \(archive.lastPathComponent) → \(destination.path)")
        if enabledIDs.contains(id) && !keepsEnabled {
            enabledIDs.remove(id)
            DebugLog.log("workflows: \(id) \(replacesExisting ? "reinstalled with different contents" : "installed without a previous folder") → disabled (variables kept)")
        }
        reload()
        guard let installed = workflows.first(where: { $0.source == .toktok && $0.folder.lastPathComponent == folderName }) else {
            throw InstallError.missingInfoPlist
        }
        return installed
    }

    /// 새로 푼 폴더의 파일(맨 위 info.plist 제외)이 모두 기존 폴더에 같은 내용으로 있는지.
    /// 스크립트를 별도 파일(`scriptfile`, `python3 main.py`)로 두는 워크플로는 info.plist 가 같아도 코드가 바뀔 수 있어 함께 본다.
    /// 기존 폴더에만 있는 파일(실행 중 생긴 `__pycache__` 등)은 보지 않는다. 심볼릭 링크는 따라가지 않고 링크 자체를 비교한다.
    private static func filesMatch(new newRoot: URL, existing oldRoot: URL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: newRoot.path) else { return false }
        while let relative = enumerator.nextObject() as? String {
            if relative == "info.plist" { continue }
            if enumerator.fileAttributes?[.type] as? FileAttributeType == .typeDirectory { continue }
            let newPath = newRoot.appendingPathComponent(relative).path
            let oldPath = oldRoot.appendingPathComponent(relative).path
            guard fm.contentsEqual(atPath: newPath, andPath: oldPath) else { return false }
        }
        return true
    }

    /// 톡톡 폴더에 설치한 워크플로를 휴지통으로 보낸다. Alfred 폴더의 것은 지우지 않는다 (목록에서 끄기만 한다).
    func uninstall(_ workflow: InstalledWorkflow) throws {
        guard workflow.source == .toktok else { return }
        try moveToTrash(workflow.folder)
        enabledIDs.remove(workflow.id)
        variableOverrides[workflow.id] = nil
        reload()
    }
}
