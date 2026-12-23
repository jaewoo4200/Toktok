import SwiftUI
import ToktokCore

/// 스니펫 하나의 편집기 (설정 창 스니펫 목록에서 하나만 골랐을 때): 키워드, 이름, 모음, 자동 확장 허용, 서식 있는 텍스트, 내용과 자리 표시자 삽입.
/// 고친 내용은 `SnippetStore.update` 로 바로 저장소에 넣는다 (0.5초 뒤 파일에 쓴다). 다른 스니펫을 고르면 부르는 쪽이 `.id` 로 새로 만든다.
struct SnippetEditorView: View {
    @Bindable var store: SnippetStore
    @Bindable var features: FeatureSettings
    let snippetID: String

    @State private var editorController = SnippetTextEditorController()
    /// 서식 있는 텍스트를 끄기 전 확인 창
    @State private var confirmsDroppingFormatting = false

    var body: some View {
        if let snippet = store.snippet(id: snippetID) {
            editor(for: snippet)
        } else {
            Text("스니펫을 찾지 못했습니다")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 232)
        }
    }

    private func editor(for snippet: Snippet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("키워드 (예: addr)", text: binding(\.keyword, fallback: snippet))
                .textFieldStyle(.roundedBorder)
            TextField("이름 (예: 집 주소)", text: binding(\.name, fallback: snippet))
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 10) {
                Picker("모음", selection: collectionBinding(fallback: snippet)) {
                    Text("모음 없음").tag(String?.none)
                    ForEach(store.collections) { collection in
                        Text(SnippetCollectionLabel.title(collection)).tag(Optional(collection.id))
                    }
                }
                .fixedSize()
                Toggle("자동 확장 허용", isOn: binding(\.autoExpand, fallback: snippet))
                    .toggleStyle(.checkbox)
                    .help("끄면 아무 앱에서 키워드를 쳐도 확장하지 않고, 런처 검색으로만 씁니다")
                Spacer(minLength: 0)
            }
            expansionStatus(for: snippet)
            HStack(spacing: 6) {
                Toggle("서식 있는 텍스트", isOn: richTextToggle(for: snippet))
                    .toggleStyle(.checkbox)
                    .help("켜면 글꼴·색·링크를 함께 붙여넣습니다. 받는 앱의 서식에 맞추려면 끈 채로 두세요")
                if snippet.richText != nil {
                    Button { editorController.showFontPanel() } label: { Image(systemName: "textformat") }
                        .help("글꼴 (굵게·기울임·크기)")
                    Button { editorController.showColorPanel() } label: { Image(systemName: "paintpalette") }
                        .help("글자 색")
                }
                Spacer(minLength: 0)
                placeholderMenu
            }
            .buttonStyle(.borderless)
            SnippetTextEditor(
                text: binding(\.text, fallback: snippet),
                richText: binding(\.richText, fallback: snippet),
                isRich: snippet.richText != nil,
                controller: editorController
            )
            // 서식 모드가 바뀌면 편집기를 새로 만든다 (평문 ↔ RTF)
            .id(snippet.richText != nil)
            .padding(4)
            .background(.background.secondary, in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .frame(minHeight: 140, maxHeight: 180)
        }
        .frame(maxWidth: .infinity)
        .alert("서식을 버릴까요?", isPresented: $confirmsDroppingFormatting) {
            Button("서식 버리기", role: .destructive) {
                store.update(id: snippetID) { $0.richText = nil }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("글자는 그대로 두고 글꼴·색·링크만 지웁니다. 되돌릴 수 없습니다.")
        }
    }

    /// 자동 확장 판정 안내: 칠 글자(모음 affix 포함), 꺼짐, 쓸 수 없는 키워드·affix
    @ViewBuilder
    private func expansionStatus(for snippet: Snippet) -> some View {
        let collection = store.collection(for: snippet)
        let trigger = SnippetTrigger.make(snippet: snippet, collection: collection)
        let globalPrefix = SnippetTriggerMatcher.normalizedPrefix(features.snippetExpansionPrefix)
        if snippet.normalizedKeyword.isEmpty {
            EmptyView()
        } else if !SnippetTriggerMatcher.isAutoExpandable(keyword: snippet.keyword) {
            warning("이 키워드는 자동 확장에 쓸 수 없습니다 (공백 없는 영문·숫자·기호만). 런처 검색에는 쓸 수 있습니다.")
        } else if !SnippetTriggerMatcher.isAutoExpandable(trigger: trigger) {
            warning("모음 접두·접미 글자가 자동 확장에 쓸 수 없는 글자라 이 스니펫은 자동 확장되지 않습니다.")
        } else if !snippet.autoExpand {
            Text("자동 확장 꺼짐 — 런처에서 찾아 붙여넣기만 합니다")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let typed = trigger.comparisonText(globalPrefix: globalPrefix) {
            Text("아무 앱에서 \(typed) 를 치면 확장")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private func warning(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle")
            .font(.footnote)
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// `{ }` 자리 표시자 삽입 메뉴 (캐럿 자리에 넣는다)
    private var placeholderMenu: some View {
        Menu {
            ForEach(SnippetPlaceholders.examples, id: \.self) { example in
                Button(example) { editorController.insert(example) }
            }
        } label: {
            Text("{ }").font(.body.monospaced())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("자리 표시자 넣기 (붙여넣는 순간의 날짜·클립보드 등으로 바뀝니다)")
    }

    // MARK: - 바인딩

    /// 저장소의 이 스니펫 필드. 스니펫이 사라졌으면 마지막으로 그린 값을 보인다.
    private func binding<Value>(_ keyPath: WritableKeyPath<Snippet, Value>, fallback: Snippet) -> Binding<Value> {
        let store = self.store
        let id = snippetID
        return Binding(
            get: { (store.snippet(id: id) ?? fallback)[keyPath: keyPath] },
            set: { value in store.update(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func collectionBinding(fallback: Snippet) -> Binding<String?> {
        let store = self.store
        let id = snippetID
        return Binding(
            get: { (store.snippet(id: id) ?? fallback).collectionID.flatMap { store.collection(id: $0)?.id } },
            set: { collectionID in store.move(ids: [id], toCollection: collectionID) }
        )
    }

    /// 켜면 지금 글자를 기본 글꼴의 RTF 로, 끄면 확인 뒤 서식을 버린다
    private func richTextToggle(for snippet: Snippet) -> Binding<Bool> {
        let store = self.store
        let id = snippetID
        return Binding(
            get: { store.snippet(id: id)?.richText != nil },
            set: { isOn in
                if isOn {
                    let text = store.snippet(id: id)?.text ?? snippet.text
                    store.update(id: id) { $0.richText = SnippetRichText.rtfData(fromPlainText: text) }
                } else {
                    confirmsDroppingFormatting = true
                }
            }
        )
    }
}

/// 모음 이름·아이콘 표시 (목록·메뉴)
enum SnippetCollectionLabel {
    /// 이모지 아이콘이면 이름 앞에 붙인다 (SF Symbol 이름은 메뉴 글자에 넣지 않는다)
    @MainActor
    static func title(_ collection: SnippetCollection) -> String {
        let name = displayName(collection)
        let icon = collection.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !icon.isEmpty, !SnippetCollectionIcon.isSymbolName(icon) else { return name }
        return "\(icon) \(name)"
    }

    static func displayName(_ collection: SnippetCollection) -> String {
        let name = collection.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "이름 없는 모음" : name
    }
}
