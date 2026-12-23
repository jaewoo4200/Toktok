import AppKit
import SwiftUI
import ToktokCore

/// 설정 창의 "클립보드" 섹션 (F-13): 켜기, 뷰어 핫키·키워드, 종류별 기록, 민감 항목 제외, 보관 개수·기간, 제외 앱 편집, 현재 기록 크기와 전체 삭제.
struct ClipboardSettingsSection: View {
    let history: ClipboardHistory
    @Bindable private var settings: ClipboardSettings
    private let hotkeys: ClipboardHotkeyController
    /// 다른 키워드 기능들의 (이름, 키워드). 뷰어 키워드가 겹치면 경고한다.
    private let otherKeywordOwners: @MainActor () -> [(name: String, keywords: Set<String>)]

    @State private var usage = ""
    /// 키워드 칸의 원문. 입력 중에는 다듬지 않고 ↩·포커스 이탈 때 `ClipboardSettings.setKeywords(fromText:)` 로 넣는다 (커서가 튀지 않게).
    @State private var keywordText = ""
    @FocusState private var keywordFieldFocused: Bool
    /// 지우기 키워드 칸의 원문 (뷰어 키워드 칸과 같은 방식으로 ↩·포커스 이탈 때 넣는다)
    @State private var clearKeywordText = ""
    @FocusState private var clearKeywordFieldFocused: Bool

    /// 테스트는 별도 설정을 쓰는 핫키 컨트롤러와 고정한 키워드 목록을 넘긴다.
    init(
        history: ClipboardHistory,
        hotkeys: ClipboardHotkeyController = .shared,
        otherKeywordOwners: @escaping @MainActor () -> [(name: String, keywords: Set<String>)] = { AppDelegate.otherKeywordOwners() }
    ) {
        self.history = history
        settings = history.settings
        self.hotkeys = hotkeys
        self.otherKeywordOwners = otherKeywordOwners
    }

    var body: some View {
        Section {
            // 설정 검색·show(section:) 으로 스크롤할 자리. 한 줄짜리 첫 행에만 붙인다 (SettingsView 주석 참고).
            Toggle("클립보드 기록", isOn: $settings.isEnabled)
                .id(SettingsSection.clipboard)
            // 같은 번들 ID 의 톡톡이 먼저 떠 있으면 기록(감시)은 그쪽이 맡는다 (InstanceOwnership). 여기서는 검색·붙여넣기만 된다.
            if let ownership = InstanceOwnership.shared.statusText {
                Label(ownership, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
            // 뷰어 핫키: 녹화하는 동안은 뷰어·워크플로 핫키를 잠시 풀어 그 키가 런처·워크플로 대신 녹화 칸으로 오게 한다
            LabeledContent("뷰어 핫키") {
                HotkeyRecorderField(hotkey: $settings.viewerHotkey, defaultHotkey: ClipboardSettings.defaultViewerHotkey) { recording in
                    hotkeys.setRecording(recording)
                }
            }
            ForEach(hotkeyWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            LabeledContent("뷰어 키워드") {
                TextField("뷰어 키워드", text: $keywordText, prompt: Text(ClipboardSettings.defaultKeywords.joined(separator: ", ")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .multilineTextAlignment(.leading)
                    .focused($keywordFieldFocused)
                    .onSubmit(commitKeywords)
            }
            .help("쉼표로 여러 개. 소문자로 바뀌고, open·find·in, ' 로 시작하는 값, 기호만 있는 값, 백틱이 든 값은 빠집니다. 비우면 기본값(\(ClipboardSettings.defaultKeywords.joined(separator: ", ")))으로 돌아갑니다")
            ForEach(keywordWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            Toggle("↩ 로 앞 앱에 바로 붙여넣기 (끄면 ↩ 는 복사만, ⌘↩ 가 붙여넣기)", isOn: $settings.autoPaste)
            Toggle(isOn: $settings.mergeEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("⌘C 를 빠르게 두 번 누르면 직전 클립 뒤에 이어 붙이기")
                    Text("아무 앱에서나 ⌘ 를 누른 채 C 를 두 번 누르면 선택한 텍스트를 직전 텍스트 클립 뒤에 줄을 바꿔 붙이고 짧은 소리(Purr)를 냅니다. 손쉬운 사용 권한이 필요합니다.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .disabled(!settings.isEnabled)
            LabeledContent("기록할 종류") {
                HStack(spacing: 14) {
                    Toggle("텍스트", isOn: $settings.recordsText)
                    Toggle("이미지", isOn: $settings.recordsImages)
                    Toggle("파일", isOn: $settings.recordsFiles)
                }
                .toggleStyle(.checkbox)
            }
            .disabled(!settings.isEnabled)
            Toggle("비밀번호 관리자 등이 숨김 표시한 항목 제외", isOn: $settings.skipsConcealed)
                .disabled(!settings.isEnabled)
            Picker("최대 보관 개수", selection: $settings.maxEntries) {
                ForEach(Self.choices(ClipboardSettings.maxEntriesChoices, current: settings.maxEntries), id: \.self) { count in
                    Text("\(count)개").tag(count)
                }
            }
            retentionPicker("텍스트 보관 기간", selection: $settings.retentionDays)
            retentionPicker("이미지 보관 기간", selection: $settings.imageRetentionDays)
            retentionPicker("파일 보관 기간", selection: $settings.fileRetentionDays)
            Picker("최대 텍스트 크기", selection: $settings.maxTextBytes) {
                ForEach(Self.choices(ClipboardSettings.maxTextByteChoices, current: settings.maxTextBytes), id: \.self) { bytes in
                    Text(ClipboardFormatter.byteCount(bytes)).tag(bytes)
                }
            }
            .help("이보다 큰 텍스트는 기록하지 않습니다 (서식은 이 크기의 4배까지)")
            .disabled(!settings.isEnabled)
            ExcludedAppsEditor(
                title: "기록하지 않을 앱",
                panelMessage: "클립보드 기록에서 뺄 앱을 고르세요",
                bundleIDs: $settings.excludedBundleIDs
            ) {
                settings.restoreDefaultExcludedApps()
            }
            LabeledContent("저장된 기록") {
                HStack(spacing: 10) {
                    Text(usage)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("전체 삭제…") {
                        if ClipboardClearConfirmation.run(count: history.entries.count) {
                            history.deleteAll()
                            refreshUsage()
                        }
                    }
                    .buttonStyle(.glass)
                    .disabled(history.entries.isEmpty)
                }
            }
            LabeledContent("지우기 키워드") {
                TextField("지우기 키워드", text: $clearKeywordText, prompt: Text(ClipboardSettings.defaultClearKeywords.joined(separator: ", ")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                    .focused($clearKeywordFieldFocused)
                    .onSubmit(commitClearKeywords)
            }
            .help("런처에 이 키워드를 치면 최근 5분·최근 15분·전체 기록 지우기 줄이 나옵니다. 규칙은 뷰어 키워드와 같습니다")
            ForEach(clearKeywordWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            Text(LocalizedStringKey(helpText))
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            // 설정 검색·show(section:) 으로 이동해 오면 잠깐 강조색
            SettingsSectionHeader(section: .clipboard)
        }
        .onAppear {
            refreshUsage()
            keywordText = settings.keywordsText
            clearKeywordText = settings.clearKeywordsText
        }
        .onDisappear {
            commitKeywords()
            commitClearKeywords()
        }
        .onChange(of: keywordFieldFocused) { _, focused in
            if !focused { commitKeywords() }
        }
        .onChange(of: clearKeywordFieldFocused) { _, focused in
            if !focused { commitClearKeywords() }
        }
        .onChange(of: settings.maxEntries) { applyRetention() }
        .onChange(of: settings.retentionDays) { applyRetention() }
        .onChange(of: settings.imageRetentionDays) { applyRetention() }
        .onChange(of: settings.fileRetentionDays) { applyRetention() }
    }

    /// 종류 하나의 보관 기간 Picker (24시간·1주·1개월·3개월·1년)
    private func retentionPicker(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Self.choices(ClipboardSettings.retentionDayChoices, current: selection.wrappedValue), id: \.self) { days in
                Text(Self.retentionTitle(days)).tag(days)
            }
        }
    }

    /// 핫키 경고: 등록 실패(OS 거절), 워크플로·시스템 단축키와 겹침
    private var hotkeyWarnings: [String] {
        guard let combo = settings.viewerHotkey else { return [] }
        var result: [String] = []
        if let failure = hotkeys.failureText { result.append(failure) }
        result += hotkeys.warnings(for: combo)
        return result
    }

    /// 뷰어 키워드가 다른 키워드 기능과 겹칠 때
    private var keywordWarnings: [String] {
        ClipboardSettings.keywordConflicts(settings.keywords, others: otherKeywordOwners()).map {
            "‘\($0.keyword)’ 는 \($0.owner) 키워드이기도 해서 두 기능의 결과가 함께 나옵니다"
        }
    }

    /// 지우기 키워드가 다른 키워드 기능·뷰어 키워드와 겹칠 때 (그 줄은 ↩ 한 번에 되돌릴 수 없게 지운다, 리뷰 D 31)
    private var clearKeywordWarnings: [String] {
        Self.clearKeywordWarnings(clearKeywords: settings.clearKeywords, viewerKeywords: settings.keywords, others: otherKeywordOwners())
    }

    static func clearKeywordWarnings(clearKeywords: [String], viewerKeywords: [String], others: [(name: String, keywords: Set<String>)]) -> [String] {
        // 지우기 기능 자신은 뺀다: 표시 이름은 키워드 소유자 목록과 같은 곳(AppDelegate.keywordFeatureName)에서 받는다
        let ownName = AppDelegate.keywordFeatureName(ClipboardClearProvider.providerID)
        let owners = others.filter { $0.name != ownName } + [(name: "클립보드 뷰어", keywords: Set(viewerKeywords))]
        return ClipboardSettings.keywordConflicts(clearKeywords, others: owners).map {
            "‘\($0.keyword)’ 는 \($0.owner) 키워드이기도 해서 지우기 줄이 함께 나옵니다 (최근 5분·15분 줄은 ↩ 한 번에 지웁니다)"
        }
    }

    /// 사용법 한 줄 (키워드·핫키는 지금 설정으로)
    private var helpText: String {
        Self.helpText(keywords: settings.keywords, hotkey: settings.viewerHotkey, autoPaste: settings.autoPaste)
    }

    static func helpText(keywords: [String], hotkey: HotkeyCombo?, autoPaste: Bool = true) -> String {
        let keywordList = keywords.map { "`\($0)`" }.joined(separator: " · ")
        let opening = hotkey.map { "\(keywordList) 또는 \($0.displayString()) 로 기록을 엽니다 (열린 채로 핫키를 다시 누르면 닫힘)." }
            ?? "\(keywordList) 로 기록을 엽니다."
        let returnKeys = autoPaste ? "↩ 붙여넣기, ⌘↩ 복사만" : "↩ 복사만, ⌘↩ 붙여넣기"
        return opening + " 뒤에 검색어를 쓰면 내용·파일 이름·앱 이름으로 거릅니다. \(returnKeys), ⌥↩ 서식 없이 붙여넣기, ⌘L 크게 보기(앞 3,000자), ⌘Y 미리보기(전체). 붙여넣기에는 손쉬운 사용 권한이 필요합니다."
    }

    /// 키워드 칸 원문을 다듬어 넣고, 다듬은 결과를 칸에 다시 보인다
    private func commitKeywords() {
        settings.setKeywords(fromText: keywordText)
        keywordText = settings.keywordsText
    }

    private func commitClearKeywords() {
        settings.setClearKeywords(fromText: clearKeywordText)
        clearKeywordText = settings.clearKeywordsText
    }

    private func applyRetention() {
        history.applyRetention()
        refreshUsage()
    }

    private func refreshUsage() {
        let count = history.entries.count
        let bytes = history.store?.diskUsage() ?? 0
        usage = "\(count)개 · \(ClipboardFormatter.byteCount(Int(bytes)))"
    }

    /// 기본 선택지에 지금 값이 없으면(직접 바꾼 값) 함께 보여준다
    private static func choices(_ base: [Int], current: Int) -> [Int] {
        base.contains(current) ? base : (base + [current]).sorted()
    }

    private static func retentionTitle(_ days: Int) -> String {
        switch days {
        case 1: return "24시간"
        case 7: return "1주"
        case 30: return "1개월"
        case 90: return "3개월"
        case 365: return "1년"
        default: return "\(days)일"
        }
    }
}
