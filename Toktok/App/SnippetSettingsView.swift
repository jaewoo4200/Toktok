import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 "스니펫" 페이지:
/// 1. 스니펫 섹션 — 왼쪽 목록(모음 보기 고르기, 여러 개 골라 우클릭: 자동 확장 켜기/끄기·모음으로 옮기기·삭제, + 추가, − 삭제, 끌어서 순서 바꾸기),
///    오른쪽 편집기(하나만 골랐을 때 `SnippetEditorView`, 여럿이면 한꺼번에 바꾸기), 그 아래 스니펫 뷰어 핫키 줄과 전역 자동 확장 설정
///    (켜기, 접두 문자, 제외 앱, 문장 중간 확장, 소리, 느린 앱용 키 입력 지연)과 클립보드 되돌리기 시점.
/// 2. 스니펫 모음 섹션 (`SnippetCollectionsSection`).
/// 고친 내용은 SnippetStore 가 0.5초 뒤 snippets.json·snippet-collections.json 에, 세부 설정은 SnippetSettings 가 UserDefaults 에 쓴다.
/// 바깥에서 새 스니펫을 열면(`SnippetStore.requestedSelectionID`, 클립보드 뷰어 ⌘S) 그 스니펫과 그 모음을 골라 보이고 요청을 비운다.
struct SnippetSettingsView: View {
    @Bindable var store: SnippetStore
    @Bindable var features: FeatureSettings
    @Bindable var settings: SnippetSettings

    @State private var selection: Set<Snippet.ID> = []
    @State private var filter: SnippetListFilter = .all
    /// AXIsProcessTrusted 는 관찰할 수 없으므로 앱이 활성화될 때마다 다시 읽는다
    @State private var isAccessibilityTrusted = AccessibilityPermission.isTrusted

    init(store: SnippetStore, features: FeatureSettings, settings: SnippetSettings = .shared) {
        self.store = store
        self.features = features
        self.settings = settings
    }

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                listColumn
                detailColumn
            }
            .padding(.vertical, 2)
            // 설정 검색·show(section:) 으로 스크롤할 자리. 목록+편집기 HStack 이 이 섹션의 첫 행(한 행)이다.
            .id(SettingsSection.snippets)
            if let error = store.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            SnippetViewerHotkeyRow()
            autoExpansionRows
            restoreDelayRow
        } header: {
            // 설정 검색·show(section:) 으로 이동해 오면 잠깐 강조색
            SettingsSectionHeader(section: .snippets)
        } footer: {
            Text("런처에서 `snip` 또는 스니펫 키워드로 찾아 ↩ 붙여넣기, ⌥↩ 복사. 내용의 { } 메뉴로 자리 표시자를 넣으면 붙여넣는 순간 바뀝니다: 날짜·시각(형식·더하기 빼기, 예 {date:long} {time +1h}), {clipboard}·{clipboard:1}(1 = 클립보드 기록의 바로 전 텍스트), {cursor}(붙여넣은 뒤 캐럿 자리), {random:1..6}, {snippet:키워드}, .uppercase·.trim 같은 변환. 자동 확장은 영문 입력 상태에서만 동작하고, 한글 등 입력기를 쓰는 중에는 꺼집니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAccessibilityTrusted = AccessibilityPermission.isTrusted
        }
        .onAppear(perform: applyRequestedSelection)
        .onChange(of: store.requestedSelectionID) { _, _ in applyRequestedSelection() }
        .onChange(of: filter) { _, _ in selection = SnippetListLogic.prunedSelection(selection, visible: visibleSnippets) }
        .onChange(of: collectionIDs) { _, ids in filter = SnippetListLogic.validFilter(filter, collectionIDs: ids) }

        SnippetCollectionsSection(store: store, features: features)
    }

    // MARK: - 목록

    private var collectionIDs: Set<String> { Set(store.collections.map(\.id)) }

    private var visibleSnippets: [Snippet] {
        SnippetListLogic.visible(store.snippets, filter: filter, collectionIDs: collectionIDs)
    }

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("보기", selection: $filter) {
                Text("전체 (\(store.snippets.count))").tag(SnippetListFilter.all)
                Text("모음 없음").tag(SnippetListFilter.unfiled)
                ForEach(store.collections) { collection in
                    Text(SnippetCollectionLabel.title(collection)).tag(SnippetListFilter.collection(collection.id))
                }
            }
            .labelsHidden()
            .frame(width: 180)
            List(selection: $selection) {
                ForEach(visibleSnippets) { snippet in
                    row(snippet).tag(snippet.id)
                }
                .onMove { from, to in
                    store.snippets = SnippetListLogic.moving(store.snippets, visibleIDs: visibleSnippets.map(\.id), from: from, to: to)
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            .frame(width: 180, height: 232)
            .onDeleteCommand(perform: removeSelected)
            .contextMenu(forSelectionType: Snippet.ID.self) { ids in
                bulkMenu(for: ids)
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button(action: add) {
                        Image(systemName: "plus")
                            .frame(width: 14, height: 14)
                    }
                    .help("스니펫 추가")
                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(width: 14, height: 14)
                    }
                    .help("선택한 스니펫 삭제")
                    .disabled(selection.isEmpty)
                    Spacer()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .frame(width: 180)
        }
    }

    private func row(_ snippet: Snippet) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(snippet.displayTitle)
                .lineLimit(1)
            Text(rowDetail(snippet))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .opacity(snippet.autoExpand ? 1 : 0.75)
    }

    /// 목록 둘째 줄: 키워드, 자동 확장 꺼짐·서식 표시, '전체' 보기면 모음 이름
    private func rowDetail(_ snippet: Snippet) -> String {
        var parts = [snippet.keyword.isEmpty ? "키워드 없음" : snippet.keyword]
        if !snippet.autoExpand { parts.append("자동 확장 끔") }
        if snippet.richText != nil { parts.append("서식") }
        if filter == .all, let collection = store.collection(for: snippet) {
            parts.append(SnippetCollectionLabel.displayName(collection))
        }
        return parts.joined(separator: " · ")
    }

    /// 여러 개(또는 우클릭한 하나)에 한꺼번에: 자동 확장 켜기/끄기, 모음으로 옮기기, 삭제
    @ViewBuilder
    private func bulkMenu(for ids: Set<Snippet.ID>) -> some View {
        if !ids.isEmpty {
            Button("자동 확장 켜기") { store.setAutoExpand(true, ids: ids) }
            Button("자동 확장 끄기") { store.setAutoExpand(false, ids: ids) }
            Menu("모음으로 옮기기") {
                Button("모음 없음") { store.move(ids: ids, toCollection: nil) }
                ForEach(store.collections) { collection in
                    Button(SnippetCollectionLabel.title(collection)) { store.move(ids: ids, toCollection: collection.id) }
                }
            }
            Divider()
            Button(ids.count == 1 ? "삭제" : "\(ids.count)개 삭제", role: .destructive) {
                store.remove(ids: ids)
                selection.subtract(ids)
            }
        }
    }

    // MARK: - 편집기

    @ViewBuilder
    private var detailColumn: some View {
        let shown = SnippetListLogic.prunedSelection(selection, visible: visibleSnippets)
        if shown.count == 1, let id = shown.first {
            SnippetEditorView(store: store, features: features, snippetID: id)
                .id(id)
        } else if shown.count > 1 {
            VStack(alignment: .leading, spacing: 10) {
                Text("스니펫 \(shown.count)개를 골랐습니다")
                    .font(.headline)
                Text("한꺼번에 바꾸거나, 목록에서 우클릭하세요.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("자동 확장 켜기") { store.setAutoExpand(true, ids: shown) }
                    Button("자동 확장 끄기") { store.setAutoExpand(false, ids: shown) }
                }
                Menu("모음으로 옮기기") {
                    Button("모음 없음") { store.move(ids: shown, toCollection: nil) }
                    ForEach(store.collections) { collection in
                        Button(SnippetCollectionLabel.title(collection)) { store.move(ids: shown, toCollection: collection.id) }
                    }
                }
                .fixedSize()
            }
            .frame(maxWidth: .infinity, minHeight: 232, alignment: .topLeading)
        } else {
            Text(store.snippets.isEmpty ? "+ 로 첫 스니펫을 만드세요" : "왼쪽에서 스니펫을 고르세요")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 232)
        }
    }

    // MARK: - 자동 확장

    @ViewBuilder
    private var autoExpansionRows: some View {
        Toggle(isOn: $features.snippetAutoExpandEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text("아무 앱에서나 키워드로 자동 확장")
                Text("접두 문자와 키워드를 이어서 치면(예: \(expansionExample)) 그 자리에 스니펫 내용이 들어갑니다. '자동 확장 허용'을 끈 스니펫은 빼고, 모음에 접두·접미 글자가 있으면 그 글자로 확장합니다. 비밀번호 입력 중에는 동작하지 않습니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // 같은 번들 ID 의 톡톡이 먼저 떠 있으면 자동 확장은 그쪽이 맡는다 (InstanceOwnership)
        if let ownership = InstanceOwnership.shared.statusText {
            Label(ownership, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
        }
        Group {
            LabeledContent("접두 문자") {
                // grouped Form 은 TextField 의 제목을 칸 옆에 한 번 더 그리므로 제목은 숨기고 기본값은 prompt 로
                TextField("접두 문자", text: $features.snippetExpansionPrefix, prompt: Text(FeatureSettings.Defaults.snippetExpansionPrefix))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                    .multilineTextAlignment(.center)
                    .help("비우면 키워드만으로 확장하되 낱말 시작에서만 터집니다 (문장 중간 확장이 '자동'일 때)")
            }
            ExcludedAppsEditor(
                title: "자동 확장하지 않을 앱",
                panelMessage: "스니펫 자동 확장에서 뺄 앱을 고르세요",
                bundleIDs: $features.snippetExpansionExcludedApps
            ) {
                features.restoreDefaultSnippetExpansionExcludedApps()
            }
            SnippetExpansionOptionRows(settings: settings)
            if !isAccessibilityTrusted {
                LabeledContent("손쉬운 사용 권한") {
                    HStack(spacing: 10) {
                        Label("필요함 (키 입력 감시와 붙여넣기)", systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.orange)
                        Button("시스템 설정 열기") {
                            AccessibilityPermission.openSystemSettings()
                        }
                        .buttonStyle(.glass)
                    }
                }
            }
        }
        .disabled(!features.snippetAutoExpandEnabled)
        .opacity(features.snippetAutoExpandEnabled ? 1 : 0.6)
    }

    /// 클립보드 되돌리기 시점 (자동 확장·런처 ↩ 공통, '붙여넣은 뒤 원래 클립보드 되돌리기'가 켜져 있을 때)
    private var restoreDelayRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("원래 클립보드 되돌리기", selection: $settings.clipboardRestoreDelay) {
                ForEach(SnippetSettings.clipboardRestoreDelayChoices, id: \.self) { seconds in
                    Text(SnippetExpansionOptionRows.secondsLabel(seconds)).tag(seconds)
                }
            }
            Text(features.snippetRestoresClipboard
                 ? "스니펫을 붙여넣은 뒤 원래 클립보드 내용을 되돌리기까지의 시간 (자동 확장·런처 ↩ 공통). 느린 앱에서 붙여넣기 전에 되돌려져 원래 내용이 붙으면 늘리세요."
                 : "기능 페이지에서 '붙여넣은 뒤 원래 클립보드 되돌리기'를 켜면 씁니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!features.snippetRestoresClipboard)
    }

    /// 안내 문구의 예: 접두 문자 + 첫 스니펫의 키워드 (없으면 addr)
    private var expansionExample: String {
        let prefix = SnippetTriggerMatcher.normalizedPrefix(features.snippetExpansionPrefix)
        let keyword = store.snippets.lazy.map(\.normalizedKeyword).first { !$0.isEmpty } ?? "addr"
        return prefix + keyword
    }

    // MARK: - 동작

    private func add() {
        let snippet = store.add(collectionID: SnippetListLogic.collectionIDForNewSnippet(in: filter))
        selection = [snippet.id]
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        store.remove(ids: selection)
        selection = []
    }

    /// 바깥에서 고르라고 한 스니펫을 보이고(필요하면 그 모음 보기로) 요청을 비운다
    private func applyRequestedSelection() {
        guard let requested = store.requestedSelectionID else { return }
        store.requestedSelectionID = nil
        guard let resolved = SnippetListLogic.resolveRequest(
            requested, snippets: store.snippets, collectionIDs: collectionIDs, currentFilter: filter
        ) else { return }
        filter = resolved.filter
        selection = resolved.selection
    }
}

/// 자동 확장 세부 설정 줄: 문장 중간 확장, 확장 소리, 느린 앱용 키 입력 지연 (`SnippetSettings`)
struct SnippetExpansionOptionRows: View {
    @Bindable var settings: SnippetSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Picker("문장 중간에서 확장", selection: $settings.midStringMode) {
                ForEach(SnippetMidStringMode.allCases, id: \.self) { mode in
                    Text(Self.title(of: mode)).tag(mode)
                }
            }
            Text(Self.detail(of: settings.midStringMode))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Picker("확장할 때 소리", selection: $settings.expansionSound) {
                Text("끔").tag("")
                ForEach(SnippetSound.availableNames, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
            Button {
                if let name = settings.expansionSoundName { SnippetSound.play(name) }
            } label: {
                Image(systemName: "speaker.wave.2")
            }
            .buttonStyle(.borderless)
            .help("들어보기")
            .disabled(settings.expansionSoundName == nil)
        }
        .onChange(of: settings.expansionSound) { _, name in
            // 고르면 한 번 들려준다
            if !name.isEmpty { SnippetSound.play(name) }
        }
        VStack(alignment: .leading, spacing: 2) {
            Picker("키 입력 지연 (느린 앱)", selection: $settings.keyEventDelayMilliseconds) {
                ForEach(SnippetSettings.keyEventDelayChoices, id: \.self) { milliseconds in
                    Text(milliseconds == 0 ? "없음" : "\(milliseconds)ms").tag(milliseconds)
                }
            }
            Text("키워드를 지운 뒤 붙여넣기 전에(그리고 {cursor} 로 캐럿을 옮기기 전에) 쉬는 시간. 키워드 일부가 남거나 스니펫 일부가 지워지는 앱에서 늘리세요. 쉬는 동안 친 글자는 지운 자리와 붙여넣는 자리 사이에 끼어들 수 있습니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func title(of mode: SnippetMidStringMode) -> String {
        switch mode {
        case .automatic: "자동"
        case .always: "항상"
        case .wordStart: "낱말 시작에서만"
        }
    }

    static func detail(of mode: SnippetMidStringMode) -> String {
        switch mode {
        case .automatic: "접두 문자가 있으면 어디서나, 비어 있으면 낱말 시작에서만 확장합니다 (myaddr 안의 addr 는 그대로)."
        case .always: "낱말 중간에서도 확장합니다 (접두 문자가 없어도 myaddr 안의 addr 가 바뀝니다)."
        case .wordStart: "접두 문자가 있어도 낱말 시작에서만 확장합니다 (x;addr 는 그대로)."
        }
    }

    static func secondsLabel(_ seconds: Double) -> String {
        let formatted = seconds == seconds.rounded() ? String(Int(seconds)) : String(seconds)
        return "\(formatted)초 뒤"
    }
}
