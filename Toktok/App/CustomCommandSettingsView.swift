import SwiftUI
import ToktokCore

/// 연동 기능 섹션 안의 "사용자 정의 명령" 편집 (SPEC F-55): 명령 목록(켜기·키워드·이름), 고른 명령의 언어·출력·스크립트.
/// 스크립트의 `{query}` 는 키워드 뒤에 친 글자로 바뀐다 (셸은 큰따옴표 안에, AppleScript 는 문자열 안에 쓰기). 셸은 `$1` 로도 받는다.
struct CustomCommandSettingsView: View {
    @Bindable var settings: IntegrationSettings
    @State private var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("사용자 정의 명령")
                    Text("키워드 → 셸·AppleScript. 런처에서 ‘키워드 글자’ ↩ 로 돌리고 출력은 큰 글자·알림·클립보드 중 하나로 받습니다. 제한 시간은 워크플로 스크립트와 같습니다.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "terminal").foregroundStyle(.tint)
            }

            ForEach($settings.customCommands) { $command in
                HStack(spacing: 8) {
                    Toggle("켜기", isOn: $command.isEnabled).labelsHidden()
                        .accessibilityLabel("\(command.displayTitle) 켜기")
                    TextField("키워드", text: $command.keyword, prompt: Text("키워드"))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                    TextField("이름", text: $command.title, prompt: Text("이름 (비우면 키워드)"))
                        .textFieldStyle(.roundedBorder)
                    Button(selection == command.id ? "닫기" : "편집") {
                        selection = selection == command.id ? nil : command.id
                    }
                    .accessibilityLabel("\(command.displayTitle) \(selection == command.id ? "편집 닫기" : "편집")")
                    Button(role: .destructive) {
                        remove(command.id)
                    } label: {
                        Label("지우기", systemImage: "minus.circle").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .help("이 명령을 지웁니다")
                    .accessibilityLabel("\(command.displayTitle) 지우기")
                }
                if let issue = CustomCommand.keywordIssue(command.keyword) {
                    Text(issue + " (런처에 등록하지 않습니다)").font(.footnote).foregroundStyle(.orange)
                } else if duplicates.contains(CustomCommand.normalizedKeyword(command.keyword) ?? "") {
                    Text("같은 키워드의 명령이 둘 이상입니다 (모두 줄로 나옵니다)").font(.footnote).foregroundStyle(.orange)
                } else if let owner = builtInOwner(of: command.keyword) {
                    Text("‘\(owner)’ 기능도 이 키워드를 씁니다: 두 기능의 줄이 함께 나옵니다").font(.footnote).foregroundStyle(.orange)
                }
                if selection == command.id {
                    editor($command)
                }
            }

            Button {
                let command = CustomCommand(keyword: CustomCommand.defaultKeyword(existing: settings.customCommands), script: "echo \"{query}\"")
                settings.customCommands.append(command)
                selection = command.id
            } label: {
                Label("명령 추가", systemImage: "plus")
            }
            .buttonStyle(.glass)
        }
    }

    private var duplicates: Set<String> { CustomCommand.duplicateKeywords(in: settings.customCommands) }

    /// 이 키워드를 쓰는 다른 기능 이름 (사용자 명령 자신은 뺀다)
    private func builtInOwner(of raw: String) -> String? {
        guard let keyword = CustomCommand.normalizedKeyword(raw) else { return nil }
        return AppDelegate.otherKeywordOwners().first { $0.name != CustomCommandProvider.featureName && $0.keywords.contains(keyword) }?.name
    }

    @ViewBuilder
    private func editor(_ command: Binding<CustomCommand>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("언어", selection: command.language) {
                ForEach(CustomCommand.Language.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("출력", selection: command.output) {
                ForEach(CustomCommand.Output.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            TextEditor(text: command.script)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 90)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            Text(command.wrappedValue.language == .appleScript
                 ? "예: display notification \"{query}\" — 인자는 on run argv 로도 받습니다."
                 : "예: echo \"{query}\" | tr a-z A-Z — {query} 는 큰따옴표 안에만 쓰세요 (작은따옴표 안에서는 이스케이프가 안 됩니다). 인자는 \"$1\" 로도 받습니다. PATH 는 표준 경로와 Homebrew 입니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 28)
    }

    private func remove(_ id: UUID) {
        settings.customCommands.removeAll { $0.id == id }
        if selection == id { selection = nil }
    }
}
