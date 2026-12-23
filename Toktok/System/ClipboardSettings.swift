import Foundation
import Observation
import ToktokCore

/// 클립보드 기록 설정 (F-13). SettingsStore 와 같은 방식(UserDefaults + @Observable)이지만 키가 많아 따로 둔다.
@MainActor
@Observable
final class ClipboardSettings {
    private let defaults: UserDefaults

    /// 기록 켜기/끄기. 끄면 감시는 멈추지만 이미 쌓인 기록은 `clip` 으로 계속 볼 수 있다.
    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.isEnabled) }
    }
    var recordsText: Bool {
        didSet { defaults.set(recordsText, forKey: Keys.recordsText) }
    }
    var recordsImages: Bool {
        didSet { defaults.set(recordsImages, forKey: Keys.recordsImages) }
    }
    var recordsFiles: Bool {
        didSet { defaults.set(recordsFiles, forKey: Keys.recordsFiles) }
    }
    /// 비밀번호 관리자 표식(org.nspasteboard.ConcealedType 등)이 붙은 항목 건너뛰기
    var skipsConcealed: Bool {
        didSet { defaults.set(skipsConcealed, forKey: Keys.skipsConcealed) }
    }
    /// 최대 보관 개수
    var maxEntries: Int {
        didSet { defaults.set(maxEntries, forKey: Keys.maxEntries) }
    }
    /// 텍스트 보관 기간 (일). 예전에는 모든 종류에 함께 쓰던 값이라 이미지·파일 기간을 따로 저장한 적이 없으면 그 기본값이 된다.
    var retentionDays: Int {
        didSet { defaults.set(retentionDays, forKey: Keys.retentionDays) }
    }
    /// 이미지 보관 기간 (일). 이미지만 짧게 보관하는 데 쓴다 (Alfred 의 종류별 'Persist for').
    /// 사용자가 따로 고르기 전까지는 텍스트 기간을 따라가는 값이고(저장값 없음), 고른 뒤에만 저장한다 — 세션 안과 다음 실행의 값이 같다 (리뷰 D 5).
    var imageRetentionDays: Int {
        get { storedImageRetentionDays ?? retentionDays }
        set {
            storedImageRetentionDays = newValue
            defaults.set(newValue, forKey: Keys.imageRetentionDays)
        }
    }
    /// 파일 보관 기간 (일). 따로 고르기 전까지 텍스트 기간을 따라간다.
    var fileRetentionDays: Int {
        get { storedFileRetentionDays ?? retentionDays }
        set {
            storedFileRetentionDays = newValue
            defaults.set(newValue, forKey: Keys.fileRetentionDays)
        }
    }
    private var storedImageRetentionDays: Int?
    private var storedFileRetentionDays: Int?
    /// 뷰어에서 ↩ 를 누르면 앞 앱에 바로 붙여넣는다 (기본 켬, Alfred 의 'Pasting on Return'). 끄면 ↩ 는 복사만 하고 ⌘↩ 가 붙여넣기다.
    var autoPaste: Bool {
        didSet { defaults.set(autoPaste, forKey: Keys.autoPaste) }
    }
    /// ⌘C⌘C 로 지금 선택한 텍스트를 직전 클립 뒤에 이어 붙인다 (Alfred 의 Merging — 공개 도움말상 따로 켜야 하는 기능이라 기본 끔).
    /// 전역 키 입력을 보므로 손쉬운 사용 권한이 필요하고, 전역 입력을 맡은 인스턴스만 감시한다 (`ClipboardMergeMonitor`).
    var mergeEnabled: Bool {
        didSet { defaults.set(mergeEnabled, forKey: Keys.mergeEnabled) }
    }
    /// 기록할 텍스트의 최대 크기 (평문 UTF-8 바이트). 넘는 텍스트는 기록하지 않는다 (서식 RTF 상한은 이 값의 4배).
    var maxTextBytes: Int {
        didSet { defaults.set(maxTextBytes, forKey: Keys.maxTextBytes) }
    }
    /// 기록하지 않을 앱 (번들 ID)
    var excludedBundleIDs: [String] {
        didSet { defaults.set(excludedBundleIDs, forKey: Keys.excludedBundleIDs) }
    }

    /// 클립보드 뷰어를 바로 여는 전역 핫키 (Alfred 의 Clipboard History 뷰어 핫키 대응). nil 이면 끈다.
    /// 등록·충돌 판단은 `ClipboardHotkeyController`. 저장은 키 코드와 수정키 rawValue 를 따로 (끔은 키 코드 -1).
    var viewerHotkey: HotkeyCombo? {
        didSet {
            defaults.set(viewerHotkey?.keyCode ?? -1, forKey: Keys.viewerHotkeyKeyCode)
            defaults.set(viewerHotkey?.modifiers.rawValue ?? 0, forKey: Keys.viewerHotkeyModifiers)
        }
    }

    /// 뷰어를 여는 키워드들 (런처에 쳐서 연다). 넣을 때 `normalizedKeywords` 로 다듬는다: 소문자, 쓸 수 없는 값 제외(`isUsableKeyword`), 중복 제거, 비면 기본값.
    var keywords: [String] {
        get { storedKeywords }
        set {
            let normalized = Self.normalizedKeywords(newValue)
            storedKeywords = normalized
            defaults.set(normalized, forKey: Keys.keywords)
        }
    }
    private var storedKeywords: [String]

    /// 키워드 칸 원문(쉼표·공백 구분) → 다듬은 키워드
    func setKeywords(fromText text: String) {
        keywords = Self.keywords(fromText: text)
    }

    /// 키워드 칸에 보일 글자
    var keywordsText: String { keywords.joined(separator: ", ") }

    /// 기록을 지우는 키워드들 (런처에 `clear` 를 치면 최근 5분·15분·전체 지우기 줄). 다듬는 규칙은 뷰어 키워드와 같고, 비면 기본값.
    var clearKeywords: [String] {
        get { storedClearKeywords }
        set {
            let normalized = Self.normalizedKeywords(newValue, fallback: Self.defaultClearKeywords)
            storedClearKeywords = normalized
            defaults.set(normalized, forKey: Keys.clearKeywords)
        }
    }
    private var storedClearKeywords: [String]

    /// 지우기 키워드 칸 원문(쉼표·공백 구분) → 다듬은 키워드
    func setClearKeywords(fromText text: String) {
        clearKeywords = text.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }

    var clearKeywordsText: String { clearKeywords.joined(separator: ", ") }

    var recordingOptions: ClipboardRecordingOptions {
        var kinds: Set<ClipboardContentKind> = []
        if recordsText { kinds.insert(.text) }
        if recordsImages { kinds.insert(.image) }
        if recordsFiles { kinds.insert(.files) }
        return ClipboardRecordingOptions(enabledKinds: kinds, skipsConcealed: skipsConcealed, excludedBundleIDs: Set(excludedBundleIDs))
    }

    var maxAge: TimeInterval { TimeInterval(retentionDays) * 86_400 }

    /// 종류별 보관 기간 (초)
    func maxAge(for kind: ClipboardContentKind) -> TimeInterval {
        switch kind {
        case .text: return TimeInterval(retentionDays) * 86_400
        case .image: return TimeInterval(imageRetentionDays) * 86_400
        case .files: return TimeInterval(fileRetentionDays) * 86_400
        }
    }

    func restoreDefaultExcludedApps() {
        excludedBundleIDs = ClipboardPolicy.defaultExcludedBundleIDs
    }

    /// Alfred 클립보드 뷰어의 기본 핫키와 같은 ⌥⌘C (공개 도움말의 치트시트·⌘⌥C 문제 해결 문서 기준)
    nonisolated static let defaultViewerHotkey = HotkeyCombo(keyCode: 8, modifiers: [.option, .command])
    nonisolated static let defaultKeywords = ["clip", "cb", "clipboard"]
    /// Alfred 의 `clear` 와 같은 지우기 키워드 (공개 도움말 features/clipboard)
    nonisolated static let defaultClearKeywords = ["clear"]

    /// 키워드 다듬기: 앞뒤 공백 제거, 소문자, 쓸 수 없는 값 제외, 처음 나온 순서로 중복 제거. 남는 것이 없으면 기본값(`fallback`, 주지 않으면 뷰어 기본 키워드).
    nonisolated static func normalizedKeywords(_ raw: [String], fallback: [String] = defaultKeywords) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in raw {
            let keyword = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard isUsableKeyword(keyword), seen.insert(keyword).inserted else { continue }
            result.append(keyword)
        }
        return result.isEmpty ? fallback : result
    }

    /// 뷰어 키워드로 쓸 수 있는 값 (소문자로 바꾼 뒤): 비지 않고 공백·백틱(`)이 없으며, 런처가 먼저 가로채는 것이 아니다 —
    /// 예약어 `open`·`find`·`in`(`QueryParser.reservedKeywords`), `'` 로 시작(이름 부분 일치 파일 검색),
    /// 글자·숫자 없는 기호 키워드(`>`·`=` 처럼 붙여 쓰는 키워드는 내장 기능 몫). 백틱은 설정 도움말의 코드 표시를 깨뜨린다.
    nonisolated static func isUsableKeyword(_ keyword: String) -> Bool {
        !keyword.isEmpty
            && !keyword.contains(where: \.isWhitespace)
            && !keyword.contains("`")
            && !keyword.hasPrefix("'")
            && !QueryParser.isSymbolKeyword(keyword)
            && !QueryParser.reservedKeywords.contains(keyword)
    }

    /// 시작 안내 창의 한 줄: 지금 첫 키워드와 핫키로 ("`clip` 또는 ⌥⌘C 로 찾기 · …")
    nonisolated static func onboardingHint(keyword: String?, hotkey: HotkeyCombo?) -> String {
        let keyword = "`\(keyword ?? defaultKeywords[0])`"
        let opening = hotkey.map { "\(keyword) 또는 \($0.displayString()) 로 찾기" } ?? "\(keyword) 로 찾기"
        return opening + " · Alfred 의 클립보드 기록·뷰어 핫키는 Alfred 쪽에서 끕니다"
    }

    /// 뷰어 키워드 가운데 다른 키워드 기능도 쓰는 것 → (키워드, 그 기능 이름). 같은 키워드면 두 기능의 결과가 함께 나온다 (설정 칸 경고용).
    nonisolated static func keywordConflicts(_ keywords: [String], others: [(name: String, keywords: Set<String>)]) -> [(keyword: String, owner: String)] {
        keywords.compactMap { keyword in
            others.first { $0.keywords.contains(keyword) }.map { (keyword, $0.name) }
        }
    }

    /// "clip, cb  clipboard" → ["clip", "cb", "clipboard"] (쉼표와 공백 모두 구분자)
    nonisolated static func keywords(fromText text: String) -> [String] {
        normalizedKeywords(text.split { $0 == "," || $0.isWhitespace }.map(String.init))
    }

    static let maxEntriesChoices = [100, 200, 500, 1000, 2000, 5000]
    /// 24시간·1주·1개월·3개월(Alfred 의 선택지)과 1년
    static let retentionDayChoices = [1, 7, 30, 90, 365]
    /// 기본 2MB (예전 고정 상한과 같다)
    nonisolated static let defaultMaxTextBytes = 2 * 1024 * 1024
    static let maxTextByteChoices = [256 * 1024, 1024 * 1024, 2 * 1024 * 1024, 8 * 1024 * 1024]

    private enum Keys {
        static let isEnabled = "clipboard.enabled"
        static let recordsText = "clipboard.recordsText"
        static let recordsImages = "clipboard.recordsImages"
        static let recordsFiles = "clipboard.recordsFiles"
        static let skipsConcealed = "clipboard.skipsConcealed"
        static let maxEntries = "clipboard.maxEntries"
        static let retentionDays = "clipboard.retentionDays"
        static let imageRetentionDays = "clipboard.retentionDays.images"
        static let fileRetentionDays = "clipboard.retentionDays.files"
        static let maxTextBytes = "clipboard.maxTextBytes"
        static let autoPaste = "clipboard.autoPaste"
        static let mergeEnabled = "clipboard.mergeEnabled"
        static let excludedBundleIDs = "clipboard.excludedApps"
        static let viewerHotkeyKeyCode = "clipboard.viewerHotkey.keyCode"
        static let viewerHotkeyModifiers = "clipboard.viewerHotkey.modifiers"
        static let keywords = "clipboard.keywords"
        static let clearKeywords = "clipboard.clearKeywords"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Keys.isEnabled) as? Bool ?? true
        recordsText = defaults.object(forKey: Keys.recordsText) as? Bool ?? true
        recordsImages = defaults.object(forKey: Keys.recordsImages) as? Bool ?? true
        recordsFiles = defaults.object(forKey: Keys.recordsFiles) as? Bool ?? true
        skipsConcealed = defaults.object(forKey: Keys.skipsConcealed) as? Bool ?? true
        maxEntries = defaults.object(forKey: Keys.maxEntries) as? Int ?? 500
        let textRetention = defaults.object(forKey: Keys.retentionDays) as? Int ?? 30
        retentionDays = textRetention
        // 종류별 기간을 저장한 적이 없으면 텍스트 기간을 따라간다 (계산값)
        storedImageRetentionDays = defaults.object(forKey: Keys.imageRetentionDays) as? Int
        storedFileRetentionDays = defaults.object(forKey: Keys.fileRetentionDays) as? Int
        maxTextBytes = max(defaults.object(forKey: Keys.maxTextBytes) as? Int ?? Self.defaultMaxTextBytes, 1024)
        autoPaste = defaults.object(forKey: Keys.autoPaste) as? Bool ?? true
        mergeEnabled = defaults.object(forKey: Keys.mergeEnabled) as? Bool ?? false
        excludedBundleIDs = defaults.stringArray(forKey: Keys.excludedBundleIDs) ?? ClipboardPolicy.defaultExcludedBundleIDs
        viewerHotkey = Self.storedHotkey(
            keyCode: defaults.object(forKey: Keys.viewerHotkeyKeyCode) as? Int,
            modifiers: defaults.object(forKey: Keys.viewerHotkeyModifiers) as? Int
        )
        storedKeywords = defaults.stringArray(forKey: Keys.keywords).map { Self.normalizedKeywords($0) } ?? Self.defaultKeywords
        storedClearKeywords = defaults.stringArray(forKey: Keys.clearKeywords).map { Self.normalizedKeywords($0, fallback: Self.defaultClearKeywords) }
            ?? Self.defaultClearKeywords
    }

    /// 저장된 값 → 핫키. 저장한 적이 없으면 기본값, 키 코드가 음수면 끔.
    nonisolated static func storedHotkey(keyCode: Int?, modifiers: Int?) -> HotkeyCombo? {
        guard let keyCode else { return defaultViewerHotkey }
        guard keyCode >= 0 else { return nil }
        return HotkeyCombo(keyCode: keyCode, modifiers: AlfredModifiers(rawValue: modifiers ?? 0))
    }
}
