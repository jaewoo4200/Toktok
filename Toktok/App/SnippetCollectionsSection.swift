import SwiftUI
import ToktokCore

/// 설정 창 스니펫 페이지의 "스니펫 모음" 섹션 (백로그 clipboard-snippets-ui-13): 모음 목록(+ 추가, − 삭제, 가져오기, 내보내기)과
/// 고른 모음의 이름·아이콘(SF Symbol 이름 또는 이모지)·접두·접미 글자. 모음을 지우면 그 안 스니펫은 모음 없음으로 옮긴다.
/// 파일 패널은 `SnippetArchiveTransfer.panels` 가 띄운다.
struct SnippetCollectionsSection: View {
    @Bindable var store: SnippetStore
    @Bindable var features: FeatureSettings

    @State private var selection: SnippetCollection.ID?
    /// 내보내기·가져오기 결과 안내 (성공·실패)
    @State private var transferMessage: (text: String, isError: Bool)?
    @State private var confirmsRemoval = false
    /// 가져오기 파일을 메인 스레드 밖에서 읽는 중 (가져오기 단추를 잠시 끈다)
    @State private var isImporting = false

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    List(selection: $selection) {
                        ForEach(store.collections) { collection in
                            HStack(spacing: 6) {
                                SnippetCollectionIconView(icon: collection.icon)
                                Text(SnippetCollectionLabel.displayName(collection)).lineLimit(1)
                                Spacer(minLength: 0)
                                Text("\(snippetCount(in: collection.id))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .tag(collection.id)
                        }
                        .onMove { from, to in
                            store.collections = SnippetListLogic.movedOffsets(store.collections, from: from, to: to)
                        }
                    }
                    .listStyle(.bordered)
                    .alternatingRowBackgrounds()
                    .frame(width: 180, height: 120)
                    .onDeleteCommand { if selection != nil { confirmsRemoval = true } }
                    toolbar
                }
                if let id = selection, store.collection(id: id) != nil {
                    collectionEditor(id: id)
                } else {
                    Text(store.collections.isEmpty
                         ? "+ 로 모음을 만들면 스니펫을 묶고, 모음 전체 키워드 앞뒤에 같은 글자(affix)를 붙일 수 있습니다."
                         : "왼쪽에서 모음을 고르세요")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 120)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(.vertical, 2)
            if let transferMessage {
                Label(transferMessage.text, systemImage: transferMessage.isError ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(transferMessage.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("스니펫 모음")
        } footer: {
            Text("모음 파일(.\(SnippetArchiveTransfer.fileExtension))은 톡톡 자체 JSON 입니다. 가져온 모음은 새 모음으로 더해지고, 그 스니펫의 자동 확장은 꺼진 채로 들어옵니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .alert("모음을 지울까요?", isPresented: $confirmsRemoval) {
            Button("모음 지우기", role: .destructive, action: removeSelected)
            Button("취소", role: .cancel) {}
        } message: {
            Text("안의 스니펫은 지우지 않고 '모음 없음'으로 옮깁니다.")
        }
    }

    private var toolbar: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 4) {
                Button(action: add) {
                    Image(systemName: "plus").frame(width: 14, height: 14)
                }
                .help("모음 추가")
                Button { confirmsRemoval = true } label: {
                    Image(systemName: "minus").frame(width: 14, height: 14)
                }
                .help("선택한 모음 삭제 (안의 스니펫은 모음 없음으로)")
                .disabled(selection == nil)
                Spacer()
                Button(action: importCollection) {
                    Image(systemName: "square.and.arrow.down").frame(width: 14, height: 14)
                }
                .help("모음 파일 가져오기")
                .disabled(isImporting)
                Button(action: exportSelected) {
                    Image(systemName: "square.and.arrow.up").frame(width: 14, height: 14)
                }
                .help("선택한 모음을 파일로 내보내기")
                .disabled(selection == nil)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .frame(width: 180)
    }

    private func collectionEditor(id: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("이름 (예: 업무)", text: field(\.name, id: id))
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                SnippetCollectionIconView(icon: store.collection(id: id)?.icon ?? "")
                TextField("아이콘: SF Symbol 이름(briefcase) 또는 이모지", text: field(\.icon, id: id))
                    .textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 8) {
                TextField("접두 글자", text: field(\.prefix, id: id))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                Text("키워드").font(.caption).foregroundStyle(.secondary)
                TextField("접미 글자", text: field(\.suffix, id: id))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
            }
            affixNote(id: id)
        }
        .frame(maxWidth: .infinity)
    }

    /// affix 안내: 쓸 수 없는 글자 경고, 아니면 확장 예
    @ViewBuilder
    private func affixNote(id: String) -> some View {
        if let collection = store.collection(id: id) {
            if !collection.isAffixAutoExpandable {
                Label("접두·접미 글자에 공백이나 한글 등 영문 자판으로 칠 수 없는 글자가 있어 이 모음의 스니펫은 자동 확장되지 않습니다.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if collection.hasAffix {
                Text("이 모음의 스니펫은 전역 접두 문자 대신 \(collection.normalizedPrefix)키워드\(collection.normalizedSuffix) 로 확장합니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("접두·접미 글자를 비우면 전역 접두 문자(\(SnippetTriggerMatcher.normalizedPrefix(features.snippetExpansionPrefix)))를 씁니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func field(_ keyPath: WritableKeyPath<SnippetCollection, String>, id: String) -> Binding<String> {
        let store = self.store
        return Binding(
            get: { store.collection(id: id)?[keyPath: keyPath] ?? "" },
            set: { value in store.updateCollection(id: id) { $0[keyPath: keyPath] = value } }
        )
    }

    /// 실제 저장·열기 패널 (내보내기·가져오기 흐름 자체는 SnippetArchiveTransfer 테스트가 패널 없이 확인한다)
    private var transfer: SnippetArchiveTransfer { .panels }

    private func snippetCount(in collectionID: String) -> Int {
        store.snippets.lazy.filter { $0.collectionID == collectionID }.count
    }

    private func add() {
        selection = store.addCollection().id
        transferMessage = nil
    }

    private func removeSelected() {
        guard let id = selection else { return }
        store.removeCollection(id: id)
        selection = nil
    }

    private func exportSelected() {
        guard let id = selection else { return }
        show(transfer.export(collectionID: id, from: store))
    }

    private func importCollection() {
        guard !isImporting else { return }
        isImporting = true
        let transfer = self.transfer
        let store = self.store
        Task { @MainActor in
            let outcome = await transfer.importCollection(into: store)
            isImporting = false
            show(outcome)
        }
    }

    private func show(_ outcome: SnippetArchiveTransfer.Outcome) {
        switch outcome {
        case .cancelled:
            break
        case .exported(let url):
            transferMessage = ("\(url.lastPathComponent) 로 내보냈습니다.", false)
        case .imported(let collection):
            selection = collection.id
            let message = SnippetArchiveTransfer.importedMessage(
                collectionName: SnippetCollectionLabel.displayName(collection),
                snippetCount: snippetCount(in: collection.id)
            )
            transferMessage = (message, false)
        case .failed(let message):
            transferMessage = (message, true)
        }
    }
}

/// 모음 아이콘: SF Symbol 이름이면 그 기호, 이모지 등 글자면 그 글자, 비면 폴더 기호
struct SnippetCollectionIconView: View {
    let icon: String

    var body: some View {
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if SnippetCollectionIcon.isSymbolName(trimmed) {
                Image(systemName: trimmed)
            } else if !trimmed.isEmpty {
                Text(String(trimmed.prefix(2)))
            } else {
                Image(systemName: "folder")
            }
        }
        .frame(width: 18)
        .foregroundStyle(.secondary)
    }
}
