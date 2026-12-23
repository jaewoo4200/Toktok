import AppKit
import SwiftUI
import ToktokCore

// 설정 창 "기능" 섹션의 기능별 추가 옵션 뷰 (FeatureSettingsView 가 각 기능 줄 안에서 한 줄로 부른다).

// MARK: - 시스템 명령

/// 시스템 명령의 추가 옵션: hide·forcequit 키워드, 추출 범위·제외 목록, 명령별 켜기·추가 키워드·확인 창 (F-11).
struct SystemCommandOptionsView: View {
    @Bindable var settings: SystemCommandSettings
    @State private var showsCommandTable = false

    var body: some View {
        KeywordField(title: "앱 가리기 (⌥↩ 나머지 모두 가리기)", text: $settings.hideKeyword, placeholder: SystemCommandSettings.Defaults.hideKeyword)
        KeywordField(title: "앱 강제 종료", text: $settings.forceQuitKeyword, placeholder: SystemCommandSettings.Defaults.forceQuitKeyword)
        Picker("추출할 디스크", selection: $settings.ejectScope) {
            ForEach(EjectScope.allCases, id: \.self) { scope in
                Text(scope.title).tag(scope)
            }
        }
        LabeledContent("추출에서 뺄 볼륨") {
            TextField("추출에서 뺄 볼륨", text: exclusionsBinding, prompt: Text("Backup*, [Tt]ime*"))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
        }
        Text("쉼표로 여러 개. * 아무 글자, ? 한 글자, [Bb] 그 가운데 한 글자. 볼륨 이름이나 /Volumes 아래 폴더 이름과 대소문자까지 맞으면 뺍니다 (모든 디스크 추출에도 적용).")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        DisclosureGroup("명령별 설정 (끄기 · 키워드 바꾸기 · 확인 창)", isExpanded: $showsCommandTable) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SystemCommand.allCases, id: \.self) { command in
                    SystemCommandOptionRow(command: command, settings: settings)
                }
                HStack {
                    Text("키워드 칸에 쉼표로 적으면 기본 이름 대신 그 말로 찾습니다 (비우면 기본 이름). 예: 화면 잠금을 '화면 잠금' 으로, 화면 보호기를 '화면 보호기, lock' 으로 바꾸면 lock ↩ 가 화면 보호기를 켭니다.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("기본값으로") { settings.resetCommandOptions() }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
            }
            .padding(.top, 4)
        }
    }

    /// 쉼표로 이은 문자열 ↔ 패턴 배열. 글자 그대로 오간다 (다듬기·빈 칸 빼기는 `EjectPolicy` 가 한다): 입력 중 끝의 쉼표나
    /// "My Passport" 같은 이름 속 공백이 사라지거나 커서가 튀지 않게.
    private var exclusionsBinding: Binding<String> {
        Binding(
            get: { settings.ejectExclusions.joined(separator: ",") },
            set: { settings.ejectExclusions = $0.isEmpty ? [] : $0.components(separatedBy: ",") }
        )
    }
}

/// 명령 한 줄: 켜기, 이름, 추가 키워드, 확인 창
private struct SystemCommandOptionRow: View {
    let command: SystemCommand
    @Bindable var settings: SystemCommandSettings

    var body: some View {
        HStack(spacing: 8) {
            Toggle(command.title, isOn: binding(\.isEnabled))
                .frame(width: 170, alignment: .leading)
            TextField("키워드", text: keywordsBinding, prompt: Text(command.names.joined(separator: ", ")))
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .help("비우면 기본 이름: \(command.names.joined(separator: ", "))")
            Toggle("확인", isOn: confirmBinding)
                .help(command == .emptyTrash ? "휴지통 비우기의 확인 창은 ↩ 기본 버튼이 취소입니다" : "실행 전에 확인 창을 띄웁니다")
        }
    }

    private func binding(_ keyPath: WritableKeyPath<SystemCommandOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.options(for: command)[keyPath: keyPath] },
            set: { value in
                var options = settings.options(for: command)
                options[keyPath: keyPath] = value
                settings.setOptions(options, for: command)
            }
        )
    }

    private var confirmBinding: Binding<Bool> {
        Binding(
            get: { settings.needsConfirmation(command) },
            set: { value in
                var options = settings.options(for: command)
                options.confirm = value == command.needsConfirmation ? nil : value
                settings.setOptions(options, for: command)
            }
        )
    }

    /// 글자 그대로 오간다 (다듬기는 `SystemCommandSettings.names(for:)`). 빈 칸이면 기본 이름으로 돌아간다.
    private var keywordsBinding: Binding<String> {
        Binding(
            get: { settings.options(for: command).keywords?.joined(separator: ",") ?? "" },
            set: { raw in
                var options = settings.options(for: command)
                options.keywords = raw.isEmpty ? nil : raw.components(separatedBy: ",")
                settings.setOptions(options, for: command)
            }
        )
    }
}

// MARK: - 터미널

/// "사용자 스크립트" 를 골랐을 때의 AppleScript 편집 칸 (`on alfred_script(q) … end alfred_script`)
struct TerminalCustomScriptEditor: View {
    @Binding var script: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // TextEditor 는 시스템의 스마트 따옴표·대시 치환을 따라 "Warp" 를 “Warp” 로 바꿔 AppleScript 를 깨뜨린다
            PlainCodeEditor(text: $script)
                .frame(minHeight: 110)
                .padding(4)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
            HStack(alignment: .top) {
                if TerminalScript.definesCustomHandler(script) {
                    Text("q 에 > 뒤의 명령이 들어옵니다. Warp·Ghostty 처럼 AppleScript 를 받는 앱이면 tell application 의 이름을 바꾸세요.")
                        .foregroundStyle(.secondary)
                } else {
                    Label("on alfred_script(q) 로 시작하는 핸들러가 있어야 합니다", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("처음 값으로") { script = FeatureSettings.Defaults.terminalCustomScript }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// 코드 편집 칸: 스마트 따옴표·대시·글자 대치·맞춤법 고치기를 끈 NSTextView (AppleScript 의 곧은 따옴표와 `--` 가 바뀌지 않게)
struct PlainCodeEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = Self.makeScrollView()
        if let textView = scrollView.documentView as? NSTextView {
            textView.string = text
            textView.delegate = context.coordinator
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
    }

    /// 치환을 끈 글 상자 (테스트가 설정을 확인한다)
    static func makeScrollView() -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        return scrollView
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

// MARK: - 사전

/// define 이 쓰는 사전 안내: 설치된 사전 목록과 사전 앱 열기.
/// macOS 공개 API(DCSCopyTextDefinition)는 사전을 고르는 인자를 받지 않고 사전 앱에서 켠 사전을 순서대로 찾는다.
/// 그래서 톡톡 안에서 사전 하나를 고르는 대신 사전 앱의 설정(켜기·순서)을 따른다.
struct DictionarySourceView: View {
    @State private var names = DictionaryCatalog.installedNames()

    var body: some View {
        LabeledContent("뜻을 찾는 사전") {
            HStack(spacing: 8) {
                Text("사전 앱에서 켠 순서")
                    .foregroundStyle(.secondary)
                Button("사전 앱 열기") {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DictionaryCatalog.dictionaryAppBundleID) {
                        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        Text(names.isEmpty
             ? "설치된 사전을 찾지 못했습니다. 사전 앱 > 설정에서 사전을 켜고 순서를 바꾸면 define 이 그 순서로 찾습니다."
             : "설치된 사전: \(names.joined(separator: ", ")). 사전 앱 > 설정에서 켠 사전을 위에서부터 찾습니다 (macOS 공개 API 는 사전을 따로 고를 수 없습니다).")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                names = DictionaryCatalog.installedNames()
            }
    }
}

/// 설치된 사전 번들(.dictionary) 목록. 사전 파일 자체는 열지 않고 번들 이름만 읽는다.
enum DictionaryCatalog {
    static let dictionaryAppBundleID = "com.apple.Dictionary"

    /// 사전을 찾는 폴더: 사용자·시스템 사전, macOS 가 내려받은 사전 자산
    static var searchFolders: [URL] {
        [
            FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Dictionaries", directoryHint: .isDirectory),
            URL(fileURLWithPath: "/Library/Dictionaries", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/AssetsV2/com_apple_MobileAsset_DictionaryServices_dictionaryOSX", isDirectory: true),
        ]
    }

    /// 폴더들(자산 폴더는 두 단계 아래 `AssetData` 까지) 안의 `.dictionary` 번들 표시 이름 (중복 제거, 이름순)
    static func installedNames(in folders: [URL] = searchFolders) -> [String] {
        var names = Set<String>()
        for folder in folders {
            for bundle in dictionaryBundles(in: folder, depth: 3) {
                names.insert(displayName(of: bundle))
            }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func dictionaryBundles(in folder: URL, depth: Int) -> [URL] {
        guard depth >= 0,
              let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        else { return [] }
        var bundles: [URL] = []
        for entry in entries {
            if entry.pathExtension == "dictionary" {
                bundles.append(entry)
            } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                bundles += dictionaryBundles(in: entry, depth: depth - 1)
            }
        }
        return bundles
    }

    private static func displayName(of bundle: URL) -> String {
        let info = bundle.appending(path: "Contents/Info.plist")
        if let plist = NSDictionary(contentsOf: info) {
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = plist[key] as? String, !name.isEmpty { return name }
            }
        }
        return bundle.deletingPathExtension().lastPathComponent
    }
}
