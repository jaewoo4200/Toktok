import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 "드래그 휠" 아래의 변환 도구 표 (SPEC F-31): 변환기마다 설치 상태, 찾은 위치, 경로 지정, 설치 안내(brew 명령).
/// 없는 도구가 필요한 변환은 휠·액션 목록에서 흐리게 보이고, 여기서 설치 명령을 복사할 수 있다. 설치는 사용자가 터미널에서 한다.
struct ConverterToolsSection: View {
    @Bindable var settings: DragWheelSettings
    let registry: ConverterRegistry
    /// 다시 확인 버튼이 누를 때마다 올려 표를 새로 그린다
    @State private var refresh = 0

    private static let externalKinds = ConverterKind.allCases.filter { !$0.isBuiltin }

    var body: some View {
        Section {
            LabeledContent("내장 (설치 필요 없음)") {
                Text(ConverterKind.allCases.filter(\.isBuiltin).map(\.displayName).joined(separator: " · "))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
            ForEach(Self.externalKinds, id: \.self) { kind in
                toolRow(kind)
            }
            HStack {
                Button("다시 확인") {
                    registry.invalidate()
                    refresh += 1
                }
                .buttonStyle(.glass)
                Spacer()
                let missing = missingCommands
                if !missing.isEmpty {
                    Button("없는 도구 설치 명령 복사") { copy(missing.joined(separator: "\n")) }
                        .buttonStyle(.glass)
                        .help(missing.joined(separator: "\n"))
                }
            }
        } header: {
            Text("변환 도구")
        } footer: {
            Text("없는 도구가 필요한 변환은 흐리게 보입니다. 한꺼번에 설치하려면 저장소의 tools/install-converters.sh 를 터미널에서 실행하세요 (Homebrew 필요). 경로를 비워 두면 /opt/homebrew/bin 과 /usr/local/bin 에서 찾습니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .id(refresh)
    }

    /// 한 도구: 첫 줄은 상태·이름·용도와 찾은 위치(또는 설치 안내), 둘째 줄은 경로 칸
    @ViewBuilder
    private func toolRow(_ kind: ConverterKind) -> some View {
        let status = registry.backend(kind)?.status() ?? .missing("지원하지 않음")
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: status.isAvailable ? "checkmark.circle.fill" : "xmark.circle")
                    .foregroundStyle(status.isAvailable ? Color.green : Color.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.displayName)
                    Text(Self.purpose(of: kind))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                statusDetail(kind, status: status)
            }
            HStack(spacing: 8) {
                TextField("경로", text: pathBinding(kind), prompt: Text(Self.placeholder(for: kind)))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospaced())
                Button("찾아보기…") { browse(kind) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .padding(.leading, 24)
        }
        .padding(.vertical, 2)
    }

    /// 오른쪽: 찾은 위치, 또는 이유와 설치 안내(복사 버튼)
    @ViewBuilder
    private func statusDetail(_ kind: ConverterKind, status: ConverterStatus) -> some View {
        if status.isAvailable, let location = status.location {
            Text(location)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
                .help(location)
        } else {
            VStack(alignment: .trailing, spacing: 2) {
                if let detail = status.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let hint = kind.installHint {
                    HStack(spacing: 4) {
                        Text(hint)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        if hint.hasPrefix("brew") {
                            Button {
                                copy(hint)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("설치 명령 복사")
                        }
                    }
                }
            }
        }
    }

    private func pathBinding(_ kind: ConverterKind) -> Binding<String> {
        Binding(
            get: { settings.toolPath(for: kind) },
            set: { value in
                settings.setToolPath(value, for: kind)
                registry.invalidate()
            }
        )
    }

    /// 아직 없는 도구들의 brew 명령 (같은 명령은 한 번)
    private var missingCommands: [String] {
        var commands: [String] = []
        for kind in Self.externalKinds where registry.backend(kind)?.status().isAvailable != true {
            if let hint = kind.installHint, hint.hasPrefix("brew"), !commands.contains(hint) { commands.append(hint) }
        }
        return commands
    }

    static func purpose(of kind: ConverterKind) -> String {
        switch kind {
        case .ffmpeg: return "MKV·WebM·AVI·WMV, MP3·OGG·Opus·WMA, GIF, 영상 도구"
        case .cwebp: return "WebP 저장"
        case .imageMagick: return "WebP·AVIF 저장 대체"
        case .pandoc: return "Markdown·DOCX·EPUB·ODT 고품질 변환"
        case .libreOffice: return "PPT·PPTX·XLS·ODS → PDF, PDF → DOCX·PPTX"
        case .pages: return "Pages 문서 읽기·쓰기"
        case .numbers: return "Numbers 문서 읽기·쓰기"
        case .keynote: return "Keynote·PPTX → PDF"
        case .unar: return "RAR·7z 풀기 대체"
        case .rhwp: return "HWP·HWPX → PDF·DOCX·Markdown 등, HWP ↔ HWPX"
        default: return "내장"
        }
    }

    static func placeholder(for kind: ConverterKind) -> String {
        switch kind {
        case .ffmpeg: return "/opt/homebrew/bin/ffmpeg"
        case .libreOffice: return "/Applications/LibreOffice.app"
        case .pages: return "/Applications/Pages.app"
        case .numbers: return "/Applications/Numbers.app"
        case .keynote: return "/Applications/Keynote.app"
        case .imageMagick: return "/opt/homebrew/bin/magick"
        case .rhwp: return "/usr/local/bin/rhwp"
        default: return "/opt/homebrew/bin/\(kind.rawValue.lowercased())"
        }
    }

    private func browse(_ kind: ConverterKind) {
        let panel = NSOpenPanel()
        let isApp = [.libreOffice, .pages, .numbers, .keynote].contains(kind)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = !isApp
        panel.prompt = "선택"
        panel.message = isApp ? "\(kind.displayName) 앱을 고르세요" : "\(kind.displayName) 실행 파일을 고르세요"
        panel.directoryURL = URL(fileURLWithPath: isApp ? "/Applications" : "/opt/homebrew/bin", isDirectory: true)
        // 고른 링크(/opt/homebrew/bin/ffmpeg)를 실제 파일(Cellar/…/버전/…)로 풀지 않는다
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 패널이 그래도 링크를 풀어 돌려주는 경우(원격 패널)를 위해 한 번 더 Homebrew 링크 경로로 되돌린다
        settings.setToolPath(Self.preferredToolPath(url.path), for: kind)
        registry.invalidate()
    }

    /// 고른 경로가 Homebrew Cellar 안의 실제 파일(`<prefix>/Cellar/<formula>/<버전>/…/<이름>`)이고 `<prefix>/bin/<이름>` 이
    /// 같은 파일을 가리키는 링크면 그 링크 경로를 돌려준다. 버전이 든 경로를 저장하면 brew upgrade 가 옛 버전 폴더를 지울 때
    /// '지정한 경로에 실행 파일이 없음' 이 되고 자동 검색으로도 돌아가지 않기 때문이다. 그 밖에는 고른 경로 그대로.
    static func preferredToolPath(_ path: String, fileManager: FileManager = .default) -> String {
        let components = (path as NSString).pathComponents
        // prefix(최소 "/"), Cellar, formula, 버전, …, 이름
        guard let cellar = components.lastIndex(of: "Cellar"), cellar >= 1, components.count >= cellar + 4 else { return path }
        let prefix = NSString.path(withComponents: Array(components[..<cellar]))
        let candidate = ((prefix as NSString).appendingPathComponent("bin") as NSString)
            .appendingPathComponent((path as NSString).lastPathComponent)
        guard candidate != path, fileManager.isExecutableFile(atPath: candidate) else { return path }
        let sameFile = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
            == URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return sameFile ? candidate : path
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
