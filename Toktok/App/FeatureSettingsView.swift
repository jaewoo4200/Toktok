import AppKit
import SwiftUI
import ToktokCore

/// 설정 창 "기능" 섹션: Alfred 기본 기능 각각의 켜기/끄기, 키워드, 기능별 옵션.
/// 키워드 칸은 쉼표로 여러 개 (예: "define, def"). 글자·숫자가 없는 기호 키워드(`>`, `=`)는 공백 없이 붙여 써도 된다.
struct FeatureSettingsView: View {
    @Bindable var features: FeatureSettings

    @State private var iTermInstalled = FeatureSettingsView.isInstalled(.iTerm)

    /// 스니펫 줄의 설명. 스니펫 편집 화면은 이 페이지가 아니라 사이드바의 스니펫 페이지에 있다 (페이지 이름은 SettingsPage 를 따른다).
    static let snippetDetail = "사이드바의 \(SettingsPage.snippets.title) 페이지에서 만든 글을 키워드로 찾아 ↩ 로 앞 앱에 붙여넣습니다(⌘V 합성, 손쉬운 사용 권한 필요). ⌥↩ 복사만."

    var body: some View {
        Section {
            FeatureRow(
                title: "계산기",
                symbol: "plus.forwardslash.minus",
                detail: "수식을 치면 맨 위에 결과가 나옵니다 (사칙연산, 괄호, ^, %, sqrt·sin·log·asinh·rint·dtor 등, $·₩ 같은 통화 기호는 무시). 끝에 = 를 치면 식이 결과로 바뀌어 이어 계산합니다. ↩ 복사, ⌥↩ 천 단위 구분 포함, ⌘↩ 수식과 함께.",
                isOn: $features.calculatorEnabled
            ) {
                KeywordField(title: "키워드 (항상 계산)", text: $features.calculatorKeyword, placeholder: FeatureSettings.Defaults.calculatorKeyword)
                Picker("삼각함수 각도", selection: $features.calculatorAngleUnit) {
                    Text("도 (°)").tag(AngleUnit.degrees)
                    Text("라디안").tag(AngleUnit.radians)
                }
                .pickerStyle(.segmented)
                Text(Self.angleUnitHelp(features.calculatorAngleUnit))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            // 설정 검색·show(section:) 으로 스크롤할 자리. FeatureRow 는 한 행(VStack 하나)이라 첫 행에 붙인다.
            .id(SettingsSection.features)

            FeatureRow(
                title: "시스템 명령",
                symbol: "power",
                detail: "이름으로 찾습니다: 잠자기, 화면 잠금, 화면 보호기, 재시작·시스템 종료·로그아웃(확인), 휴지통 열기(trash), 휴지통 비우기(emptytrash, 확인), 모든 앱 종료(확인), 다크 모드 전환, 음소거, 볼륨. 명령마다 끄기·키워드 바꾸기·확인 창은 아래 표에서.",
                isOn: $features.systemCommandsEnabled
            ) {
                KeywordField(title: "앱 종료 (⌘↩ 강제 종료)", text: $features.quitKeyword, placeholder: FeatureSettings.Defaults.quitKeyword)
                KeywordField(title: "디스크 추출", text: $features.ejectKeyword, placeholder: FeatureSettings.Defaults.ejectKeyword)
                KeywordField(title: "볼륨 (0~100, up, down, mute)", text: $features.volumeKeyword, placeholder: FeatureSettings.Defaults.volumeKeyword)
                SystemCommandOptionsView(settings: .shared)
            }

            FeatureRow(
                title: "큰 글자",
                symbol: "textformat.size",
                detail: "⌘L 또는 → 액션 목록 > 크게 보기. 선택한 결과(결과가 없으면 입력한 글자)를 화면 가운데에 크게 띄웁니다. 아무 키나 클릭으로 닫힙니다.",
                isOn: $features.largeTypeEnabled
            ) {
                EmptyView()
            }

            FeatureRow(
                title: "사전",
                symbol: "character.book.closed",
                detail: "macOS 사전 앱에서 켠 사전(한국어·영어)으로 뜻을 미리 봅니다. ↩ 사전 앱에서 열기, ⌥↩ 뜻 복사.",
                isOn: $features.dictionaryEnabled
            ) {
                KeywordField(title: "뜻 찾기", text: $features.defineKeyword, placeholder: FeatureSettings.Defaults.defineKeyword)
                KeywordField(title: "철자 확인", text: $features.spellKeyword, placeholder: FeatureSettings.Defaults.spellKeyword)
                Toggle("철자 확인 ↩ 로 맞는 철자를 앞 앱에 바로 붙여넣기 (끄면 복사만)", isOn: $features.spellPastes)
                DictionarySourceView()
            }

            FeatureRow(
                title: "스니펫",
                symbol: "text.quote",
                detail: Self.snippetDetail,
                isOn: $features.snippetsEnabled
            ) {
                KeywordField(title: "스니펫 목록", text: $features.snippetKeyword, placeholder: FeatureSettings.Defaults.snippetKeyword)
                Toggle("붙여넣은 뒤 원래 클립보드 되돌리기", isOn: $features.snippetRestoresClipboard)
                Text("자동 확장은 글자·링크만 되돌립니다 (서식·그림, 32MB 를 넘는 형식, 지연 제공·약속형 형식은 제외). 런처 ↩ 붙여넣기는 되살릴 수 있는 형식을 모두 되돌립니다. 비밀번호 관리자의 숨김 표시 내용은 되돌리지 않습니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            FeatureRow(
                title: "터미널 명령",
                symbol: "terminal",
                detail: "입력이 > 로 시작하면 나머지를 터미널 앱의 새 창에서 실행합니다 (예: >ls -la). 처음 한 번 자동화 권한을 묻습니다.",
                isOn: $features.terminalEnabled
            ) {
                KeywordField(title: "접두 기호", text: $features.terminalPrefix, placeholder: FeatureSettings.Defaults.terminalPrefix)
                Picker("실행할 앱", selection: $features.terminalApp) {
                    Text(TerminalApp.terminal.displayName).tag(TerminalApp.terminal)
                    Text(iTermInstalled ? TerminalApp.iTerm.displayName : "\(TerminalApp.iTerm.displayName) (설치 안 됨)").tag(TerminalApp.iTerm)
                    Text(TerminalApp.custom.displayName).tag(TerminalApp.custom)
                }
                .pickerStyle(.segmented)
                if features.terminalApp == .custom {
                    TerminalCustomScriptEditor(script: $features.terminalCustomScript)
                }
            }
        } header: {
            // 설정 검색·show(section:) 으로 이동해 오면 잠깐 강조색
            SettingsSectionHeader(section: .features)
        } footer: {
            Text("키워드는 쉼표로 여러 개 적을 수 있습니다. 끈 기능은 검색과 액션 목록에서 빠집니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            iTermInstalled = Self.isInstalled(.iTerm)
        }
    }

    /// 각도 단위 선택 아래의 설명: 지금 설정에서 `sin 45` 가 무엇인지와, 설정을 바꾸지 않고 단위를 적는 방법
    static func angleUnitHelp(_ unit: AngleUnit) -> String {
        let example = switch unit {
        case .degrees: "sin 45 = 0.7071 (45도). π 를 곱한 각도(pi/2, 2pi)는 라디안으로 계산합니다: sin(pi/2) = 1."
        case .radians: "sin 45 = 0.8509 (45라디안), sin(pi/2) = 1."
        }
        return example + " 단위를 붙이면 설정과 상관없이 그 단위입니다: 45°·45도·45 deg, 1.5 rad·1.5 라디안. 설정에 따라 값이 달라지는 식은 결과 줄에 다른 단위의 값도 나옵니다."
    }

    private static func isInstalled(_ app: TerminalApp) -> Bool {
        guard let bundleID = app.bundleIdentifier else { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }
}

/// 기능 한 줄: 켜기 토글(아이콘 + 이름 + 설명) 아래에 옵션들. 꺼져 있으면 옵션을 흐리게 막는다 (검색 페이지의 북마크 섹션도 쓴다).
struct FeatureRow<Options: View>: View {
    let title: String
    let symbol: String
    let detail: String
    @Binding var isOn: Bool
    @ViewBuilder let options: () -> Options

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $isOn) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        Text(detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: symbol)
                        .foregroundStyle(.tint)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                options()
            }
            .padding(.leading, 28)
            .disabled(!isOn)
            .opacity(isOn ? 1 : 0.5)
        }
        .padding(.vertical, 2)
    }
}

/// 이름표 + 짧은 키워드 입력 칸. 비어 있으면 기본 키워드(placeholder)를 흐리게 보인다.
/// 이름표는 LabeledContent 가 그린다. TextField 자기 제목은 손쉬운 사용 이름으로만 남기고 화면에서는 숨긴다
/// (grouped Form 안에서 숨기지 않으면 제목이 칸 옆에 한 번 더 그려지고 그만큼 칸이 좁아진다: "quit quit").
struct KeywordField: View {
    let title: String
    @Binding var text: String
    let placeholder: String

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $text, prompt: Text(placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: 140)
                .multilineTextAlignment(.leading)
        }
    }
}
