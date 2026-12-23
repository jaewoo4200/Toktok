import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 "검색 > 웹 검색 키워드" 섹션의 내용 (F-09): 엔진 표(켜기·키워드·이름·URL, 세부 설정), Fallback 목록(순서), ⌃↩, URL 기록.
/// SettingsView.webSearchSection 이 Section 안에 한 줄로 넣는다.
struct WebSearchSettingsView: View {
    @Bindable var settings: SettingsStore

    var body: some View {
        WebSearchEngineEditor(settings: settings)
            .id(SettingsSection.webSearch)
        Text("키워드는 쉼표로 여러 개. URL 의 {query} 자리에 검색어가 들어가고, {query} 가 없으면 그 주소를 그대로 여는 사이트 바로가기입니다. 끈 검색은 표에 남지만 쓰이지 않습니다. 공백·인코딩·아이콘·자동 찾기는 줄을 고르고 ⓘ.")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        FallbackOrderEditor(settings: settings)
        Toggle("⌃↩: 어떤 결과가 선택돼 있든 입력한 글자를 첫 번째 Fallback 으로 검색 (Alfred 방식)", isOn: $settings.controlReturnWebSearch)
        Text("끄면 ⌃↩ 는 파일을 터미널에서 엽니다. 터미널에서 열기는 → 액션 목록과 드래그 휠 ⌃ 에서 언제나 됩니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)
        URLHistorySettingsView(settings: settings)
    }
}

// MARK: - 엔진 표

/// 웹 검색 키워드 편집기: 켜기·키워드(쉼표 구분)·이름·URL 템플릿을 표에서 바로 고친다. (+) 추가, (−) 선택 삭제, ⓘ 세부 설정, 기본값 복원.
private struct WebSearchEngineEditor: View {
    @Bindable var settings: SettingsStore
    /// 웹 검색 말고 키워드를 쓰는 기능들 (워크플로, 기능 키워드 …). 겹치면 표 아래에 경고한다.
    var otherKeywordOwners: @MainActor () -> [(name: String, keywords: Set<String>)] = { AppDelegate.otherKeywordOwners(excluding: "web") }

    @State private var selection: Set<WebSearchEngine.ID> = []
    @State private var detailEngineID: WebSearchEngine.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Table($settings.webSearchEngines, selection: $selection) {
                TableColumn("켜기") { $engine in
                    Toggle("켜기", isOn: $engine.isEnabled)
                        .labelsHidden()
                }
                .width(36)
                TableColumn("키워드") { $engine in
                    TextField("n, na", text: keywordsBinding($engine))
                        .textFieldStyle(.plain)
                }
                .width(min: 70, ideal: 90)
                TableColumn("이름") { $engine in
                    TextField("이름", text: $engine.title)
                        .textFieldStyle(.plain)
                }
                .width(min: 80, ideal: 110)
                TableColumn("URL ({query})") { $engine in
                    TextField("https://…?q={query}", text: $engine.urlTemplate)
                        .textFieldStyle(.plain)
                }
            }
            .frame(height: 220)
            .onDeleteCommand(perform: removeSelected)
            let conflicts = WebSearchKeywordOverlap.conflicts(engines: settings.webSearchEngines, others: otherKeywordOwners())
            if !conflicts.isEmpty {
                Label(WebSearchKeywordOverlap.summary(conflicts), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button(action: addEngine) {
                        Image(systemName: "plus")
                            .frame(width: 14, height: 14)
                    }
                    .help("키워드 추가")
                    Button(action: removeSelected) {
                        Image(systemName: "minus")
                            .frame(width: 14, height: 14)
                    }
                    .help("선택한 키워드 삭제")
                    .disabled(selection.isEmpty)
                    Button {
                        detailEngineID = selection.first
                    } label: {
                        Image(systemName: "info.circle")
                            .frame(width: 14, height: 14)
                    }
                    .help("공백·인코딩·아이콘·자동 찾기·시험")
                    .disabled(selection.count != 1)
                    Spacer()
                    Button("기본값 복원") {
                        selection = []
                        // 직접 만들었거나 고친 키워드가 있으면 지우기 전에 묻는다 (되돌릴 수 없다)
                        let loss = WebSearchRestore.loss(current: settings.webSearchEngines, fallbackOrder: settings.fallbackOrder)
                        if !loss.needsConfirmation || Self.confirmRestore(loss) {
                            settings.restoreDefaultWebSearchEngines()
                        }
                    }
                    .disabled(settings.webSearchEngines == WebSearchEngine.defaults && settings.fallbackOrder == nil)
                    .help("웹 검색 키워드와 Fallback 목록을 처음 상태로 되돌립니다")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
        .sheet(item: detailBinding) { reference in
            WebSearchEngineDetailSheet(settings: settings, engineID: reference.id)
        }
    }

    /// 세부 설정 시트의 대상 (Identifiable 이 아닌 String 을 시트에 넘기려고 감싼다)
    private var detailBinding: Binding<EngineReference?> {
        Binding(
            get: { detailEngineID.map(EngineReference.init) },
            set: { detailEngineID = $0?.id }
        )
    }

    /// 쉼표로 이은 문자열과 배열을 글자 그대로 오간다 (다듬기는 `normalizedKeywords` 가 한다). 입력 중 커서가 튀지 않게 하기 위함.
    private func keywordsBinding(_ engine: Binding<WebSearchEngine>) -> Binding<String> {
        Binding(
            get: { engine.wrappedValue.keywords.joined(separator: ",") },
            set: { engine.wrappedValue.keywords = $0.components(separatedBy: ",") }
        )
    }

    private func addEngine() {
        let engine = WebSearchEngine(
            id: "custom-\(UUID().uuidString.prefix(8))",
            keywords: [],
            title: "새 검색",
            urlTemplate: "https://example.com/search?q={query}"
        )
        settings.webSearchEngines.append(engine)
        selection = [engine.id]
    }

    private func removeSelected() {
        guard !selection.isEmpty else { return }
        settings.webSearchEngines.removeAll { selection.contains($0.id) }
        if let order = settings.fallbackOrder {
            settings.fallbackOrder = FallbackList.pruned(order, engines: settings.webSearchEngines)
        }
        selection = []
    }

    private static func confirmRestore(_ loss: WebSearchRestore.Loss) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "웹 검색 키워드를 기본값으로 되돌릴까요?"
        alert.informativeText = WebSearchRestore.confirmationDetail(for: loss)
        let restoreButton = alert.addButton(withTitle: "복원")
        restoreButton.hasDestructiveAction = true
        let cancelButton = alert.addButton(withTitle: "취소")
        cancelButton.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}

private struct EngineReference: Identifiable {
    let id: WebSearchEngine.ID
}

// MARK: - 세부 설정

/// 엔진 하나의 세부 설정 (F-09 커스텀 검색 옵션): 공백 대신 넣을 글자, UTF-8 인코딩, 아이콘(SF Symbol 또는 이미지 파일),
/// OpenSearch 자동 찾기(사이트 주소 → 검색 URL·이름), 시험(검색어 "toktok" 으로 열기).
private struct WebSearchEngineDetailSheet: View {
    @Bindable var settings: SettingsStore
    let engineID: WebSearchEngine.ID

    @Environment(\.dismiss) private var dismiss
    @State private var site = ""
    @State private var lookupStatus: String?
    @State private var iconStatus: String?
    @State private var isLookingUp = false

    /// 공백 선택지 (nil = %20)
    private static let spaceChoices: [(label: String, value: String?)] = [("%20 (기본)", nil), ("+", "+"), ("-", "-"), ("_", "_")]

    var body: some View {
        if let index = settings.webSearchEngines.firstIndex(where: { $0.id == engineID }) {
            content(engine: $settings.webSearchEngines[index])
        } else {
            Text("지운 검색입니다").padding()
        }
    }

    private func content(engine: Binding<WebSearchEngine>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("‘\(engine.wrappedValue.title)’ 세부 설정")
                .font(.headline)
            Form {
                Toggle("켜기", isOn: engine.isEnabled)
                Picker("검색어의 공백", selection: spaceBinding(engine)) {
                    ForEach(Self.spaceChoices.indices, id: \.self) { index in
                        Text(Self.spaceChoices[index].label).tag(index)
                    }
                }
                Toggle("검색어를 UTF-8 로 모두 인코딩 (끄면 / ? & = 같은 기호를 그대로 둠)", isOn: engine.encodesQuery)
                LabeledContent("아이콘") {
                    HStack(spacing: 6) {
                        TextField("SF Symbol", text: engine.symbol, prompt: Text("globe"))
                            .frame(width: 120)
                        Button("이미지 파일…") { chooseIcon(engine) }
                        if engine.wrappedValue.iconPath != nil {
                            Button("지우기") {
                                if let path = engine.wrappedValue.iconPath { WebSearchIconCache.forget(path) }
                                engine.wrappedValue.iconPath = nil
                            }
                        }
                    }
                }
                if let iconStatus {
                    Text(iconStatus)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                if let path = engine.wrappedValue.iconPath {
                    Text(path)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                LabeledContent("자동 찾기 (OpenSearch)") {
                    HStack(spacing: 6) {
                        TextField("사이트 주소", text: $site, prompt: Text("https://example.com"))
                            .frame(width: 200)
                        Button(isLookingUp ? "찾는 중…" : "찾기") { lookUp() }
                            .disabled(isLookingUp || site.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                if let lookupStatus {
                    Text(lookupStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("시험 (toktok 으로 검색)") {
                    if let url = engine.wrappedValue.url(for: "toktok") { NSWorkspace.shared.open(url) }
                }
                .disabled(engine.wrappedValue.url(for: "toktok") == nil)
                Spacer()
                Button("닫기") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .buttonStyle(.glass)
        }
        .padding(16)
        .frame(width: 520)
    }

    private func spaceBinding(_ engine: Binding<WebSearchEngine>) -> Binding<Int> {
        Binding(
            get: { Self.spaceChoices.firstIndex { $0.value == engine.wrappedValue.spaceReplacement } ?? 0 },
            set: { engine.wrappedValue.spaceReplacement = Self.spaceChoices[$0].value }
        )
    }

    private func chooseIcon(_ engine: Binding<WebSearchEngine>) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "검색 아이콘으로 쓸 그림 (1MB 이하)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 그릴 수 없는 파일은 고르지 않는다 (그대로 두면 런처에 아무 말 없이 기본 기호가 나온다)
        if let problem = WebSearchIconCache.problem(with: url) {
            iconStatus = problem
            return
        }
        iconStatus = nil
        WebSearchIconCache.forget(url.path)
        engine.wrappedValue.iconPath = url.path
    }

    private func lookUp() {
        isLookingUp = true
        lookupStatus = nil
        let address = site
        let id = engineID
        Task {
            defer { isLookingUp = false }
            do {
                let result = try await OpenSearchLookup.lookUp(site: address)
                // 기다리는 사이 표가 바뀌었을 수 있다 (줄 삭제·순서): 자리 번호가 아니라 id 로 다시 찾는다
                guard let index = settings.webSearchEngines.firstIndex(where: { $0.id == id }) else { return }
                settings.webSearchEngines[index].urlTemplate = result.template
                if let title = result.title { settings.webSearchEngines[index].title = title }
                lookupStatus = "찾았습니다: \(result.template)"
            } catch {
                lookupStatus = error.localizedDescription
            }
        }
    }
}

/// OpenSearch 자동 찾기: 사이트 첫 화면 → `<link rel="search">` 설명 문서 → 검색 URL 템플릿 (해석은 Core `OpenSearchDescription`).
/// 받아 오기는 주입할 수 있어 테스트는 네트워크 없이 확인한다.
enum OpenSearchLookup {
    enum Failure: LocalizedError {
        case invalidAddress
        case noDescription
        case unusableDescription

        var errorDescription: String? {
            switch self {
            case .invalidAddress: return "사이트 주소를 알아볼 수 없습니다 (예: https://example.com)"
            case .noDescription: return "이 사이트는 검색 설명 문서(OpenSearch)를 알려 주지 않습니다. 검색 결과 주소를 직접 적으세요."
            case .unusableDescription: return "검색 설명 문서에서 쓸 수 있는 웹 검색 주소(http·https)를 찾지 못했습니다"
            }
        }
    }

    /// 받아 올 최대 크기
    static let maxBytes = 1_000_000

    static func lookUp(site: String, fetch: (URL) async throws -> Data = Self.fetch) async throws -> OpenSearchDescription.Result {
        let trimmed = site.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let siteURL = URLDetector.url(from: trimmed) ?? URLDetector.url(from: trimmed + "/"), isWeb(siteURL) else { throw Failure.invalidAddress }
        let html = String(decoding: try await fetch(siteURL), as: UTF8.self)
        // 페이지가 알려 준 주소라도 웹 주소만 받는다 (file: 등을 읽지 않게)
        guard let descriptionURL = OpenSearchDescription.descriptionURL(inHTML: html, baseURL: siteURL), isWeb(descriptionURL) else {
            throw Failure.noDescription
        }
        // 사이트가 준 검색 주소도 웹 주소만 (smb:·file: 같은 주소를 검색마다 열지 않게)
        guard let result = OpenSearchDescription.parse(try await fetch(descriptionURL)),
              let sample = URL(string: result.template.replacingOccurrences(of: "{query}", with: "x")), isWeb(sample)
        else { throw Failure.unusableDescription }
        return result
    }

    private static func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// 받으면서 `maxBytes` 에 닿으면 멈춘다 (큰 응답을 통째로 메모리에 올리지 않게). 알려 준 길이가 한도를 넘으면 받지 않는다.
    static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Toktok", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let finalURL = response.url, isWeb(finalURL) else { throw Failure.noDescription }
        // 길이가 큰 첫 화면도 앞 maxBytes 만 읽으면 <head> 의 검색 설명 링크를 찾을 수 있다 (아래 루프가 상한에서 끊는다)
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxBytes { break }
        }
        return data
    }
}

// MARK: - Fallback 목록

/// Fallback 목록 (Alfred Fallback Searches): 결과가 없을 때 위에서부터 보여줄 검색. 끌어서 순서를 바꾸고, (+) 로 표의 검색을 넣고 (−) 로 뺀다.
/// 처음 고칠 때 지금 목록(`isFallback` 엔진)을 순서로 저장한다 (`SettingsStore.fallbackOrder`).
private struct FallbackOrderEditor: View {
    @Bindable var settings: SettingsStore
    @State private var selection: String?

    private var order: [String] {
        settings.fallbackOrder ?? FallbackList.initialOrder(engines: settings.webSearchEngines)
    }

    private func engine(_ id: String) -> WebSearchEngine? {
        settings.webSearchEngines.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Fallback 목록 (결과가 없을 때)")
            List(selection: $selection) {
                ForEach(order, id: \.self) { id in
                    row(id)
                }
                .onMove { source, destination in
                    var moved = order
                    moved.move(fromOffsets: source, toOffset: destination)
                    settings.fallbackOrder = moved
                }
            }
            .frame(height: 120)
            .listStyle(.bordered)
            HStack(spacing: 4) {
                Menu {
                    ForEach(settings.webSearchEngines.filter { !order.contains($0.id) }) { candidate in
                        Button(candidate.title) {
                            settings.fallbackOrder = FallbackList.setting(candidate.id, included: true, in: order)
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuIndicator(.hidden)
                .fixedSize()
                .help("웹 검색 표의 검색을 Fallback 목록 끝에 넣습니다")
                Button {
                    guard let selection else { return }
                    settings.fallbackOrder = FallbackList.setting(selection, included: false, in: order)
                    self.selection = nil
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 14, height: 14)
                }
                .disabled(selection == nil)
                .help("선택한 검색을 Fallback 목록에서 뺍니다 (표에서는 지우지 않음)")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            Text("위에서부터 보여주고 ⌃↩ 는 맨 위 검색을 씁니다. 끌어서 순서를 바꿉니다. 표에서 끈 검색은 건너뜁니다. 워크플로의 Fallback 트리거는 아직 넣을 수 없습니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func row(_ id: String) -> some View {
        if let engine = engine(id) {
            HStack {
                Image(systemName: engine.symbol.isEmpty ? "globe" : engine.symbol)
                    .foregroundStyle(.secondary)
                Text(engine.title)
                    .foregroundStyle(engine.isEnabled ? .primary : .tertiary)
                if !engine.isEnabled {
                    Text("꺼짐").font(.footnote).foregroundStyle(.tertiary)
                }
            }
        } else {
            Text(id).foregroundStyle(.tertiary)
        }
    }
}

// MARK: - URL 기록

/// URL 기록 켜기·보관 기간·모두 지우기 (F-09). 끄면 쌓인 기록도 지운다. 개수는 관찰 가능한 저장소를 바로 읽는다.
private struct URLHistorySettingsView: View {
    @Bindable var settings: SettingsStore
    private let store = URLHistoryStore.shared

    private var count: Int { store.history.entries.count }

    var body: some View {
        Toggle("검색창에서 연 주소 기록 (다음에 결과로 보여줌, fn⌫ 로 하나씩 지움)", isOn: enabledBinding)
        Picker("보관 기간", selection: $settings.urlHistoryRetention) {
            ForEach(URLHistoryRetention.allCases, id: \.self) { retention in
                Text(retention.title).tag(retention)
            }
        }
        .pickerStyle(.segmented)
        .disabled(!settings.urlHistoryEnabled)
        // 기간을 줄이면 지난 기록을 바로 지운다 (검색할 때까지 기다리지 않게)
        .onChange(of: settings.urlHistoryRetention) { _, _ in store.applyRetention() }
        LabeledContent("저장된 주소 \(count)개") {
            Button("모두 지우기…") {
                guard Self.confirmClear() else { return }
                store.removeAll()
            }
            .buttonStyle(.glass)
            .disabled(count == 0)
        }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.urlHistoryEnabled },
            set: { isOn in
                settings.urlHistoryEnabled = isOn
                if !isOn { store.removeAll() }
            }
        )
    }

    private static func confirmClear() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "URL 기록을 모두 지울까요?"
        alert.informativeText = "검색창에서 연 주소 기록이 모두 지워집니다. 되돌릴 수 없습니다."
        alert.addButton(withTitle: "모두 지우기").hasDestructiveAction = true
        alert.addButton(withTitle: "취소").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - 기본값 복원

/// 웹 검색 키워드 '기본값 복원' 이 지우는 것: 사용자가 추가한 엔진, 고친 기본 엔진. 지울 것이 있을 때만 확인을 받는다.
/// (지운 기본 엔진을 되살리는 것은 잃는 것이 아니다.)
enum WebSearchRestore {
    struct Loss: Equatable {
        /// 기본 목록에 없는(직접 추가한) 엔진 수
        var removed: Int
        /// 기본 엔진 가운데 키워드·이름·URL·Fallback·켜기 등을 고친 수
        var modified: Int
        /// Fallback 목록(순서·넣고 빼기)을 기본과 다르게 바꿨는지
        var fallbackOrderChanged = false

        var needsConfirmation: Bool { removed > 0 || modified > 0 || fallbackOrderChanged }
    }

    static func loss(current: [WebSearchEngine], fallbackOrder: [String]? = nil, defaults: [WebSearchEngine] = WebSearchEngine.defaults) -> Loss {
        let originals = Dictionary(defaults.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var loss = Loss(removed: 0, modified: 0)
        if let fallbackOrder, fallbackOrder != FallbackList.initialOrder(engines: defaults) { loss.fallbackOrderChanged = true }
        for engine in current {
            if let original = originals[engine.id] {
                if engine != original { loss.modified += 1 }
            } else {
                loss.removed += 1
            }
        }
        return loss
    }

    /// 확인 창 설명 (예: "직접 추가한 키워드 2개와 고친 기본 키워드 1개가 지워집니다. 되돌릴 수 없습니다.")
    static func confirmationDetail(for loss: Loss) -> String {
        var parts: [String] = []
        if loss.removed > 0 { parts.append("직접 추가한 키워드 \(loss.removed)개") }
        if loss.modified > 0 { parts.append("고친 기본 키워드 \(loss.modified)개") }
        let fallback = loss.fallbackOrderChanged ? "Fallback 목록도 처음 순서로 돌아갑니다. " : ""
        guard !parts.isEmpty else { return fallback + "되돌릴 수 없습니다." }
        return parts.joined(separator: "와 ") + "가 지워집니다. " + fallback + "되돌릴 수 없습니다."
    }
}

/// 웹 검색 키워드가 다른 기능(워크플로·기능 키워드 …)의 키워드와 겹치는 것. 겹치면 둘 다 결과를 내므로 설정 표 아래에 알린다.
enum WebSearchKeywordOverlap {
    struct Conflict: Equatable {
        var engineTitle: String
        var keyword: String
        var owners: [String]
    }

    /// 켜진 엔진의 키워드 가운데 다른 기능이 쓰는 것 (표 순서, 키워드 이름순)
    static func conflicts(engines: [WebSearchEngine], others: [(name: String, keywords: Set<String>)]) -> [Conflict] {
        engines.filter(\.isEnabled).flatMap { engine in
            engine.normalizedKeywords.sorted().compactMap { keyword -> Conflict? in
                let owners = others.filter { $0.keywords.contains(keyword) }.map(\.name)
                return owners.isEmpty ? nil : Conflict(engineTitle: engine.title, keyword: keyword, owners: owners)
            }
        }
    }

    /// 경고 문구 (앞의 세 개까지)
    static func summary(_ conflicts: [Conflict]) -> String {
        let shown = conflicts.prefix(3).map { "‘\($0.keyword)’(\($0.engineTitle)) ↔ \($0.owners.joined(separator: "·"))" }
        let more = conflicts.count > 3 ? " 외 \(conflicts.count - 3)개" : ""
        return "다른 기능과 겹치는 키워드: " + shown.joined(separator: ", ") + more + ". 둘 다 결과를 냅니다 — 하나를 끄거나 키워드를 바꾸세요."
    }
}
