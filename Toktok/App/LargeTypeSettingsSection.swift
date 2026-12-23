import AppKit
import SwiftUI

/// 설정 창 모양 페이지의 "큰 글자" 섹션 (Alfred 도움말 Features > Large Type 의 모양 옵션에 대응): 글꼴(사용자 지정이면 설치된 글꼴 고르기), 정렬,
/// 글자색, 배경(유리/단색)·배경색, 배경 방식(글자 감싸기/화면 채우기), 페이드 인 시간, 기본값 복원·미리보기.
/// 켜기/끄기는 기능 페이지(`FeatureSettings.largeTypeEnabled`)에 있다.
struct LargeTypeSettingsSection: View {
    @Bindable var settings: LargeTypeSettings
    /// 사용자 지정 글꼴 목록 (글꼴 고르기가 처음 보일 때 읽는다)
    @State private var fontFamilies: [String] = []

    /// 미리보기 버튼이 띄우는 글자
    static let previewText = "톡톡 큰 글자\nLarge Type 123"
    static let helpText = "⌘L 또는 → 액션 목록 > 크게 보기로 띄웁니다 (켜고 끄기는 기능 페이지). 워크플로의 큰 글자 출력과 알림 토스트도 이 글꼴·색·배경을 쓰며, 토스트는 배경 방식과 상관없이 글자만 감쌉니다. 배경이 유리면 배경색은 유리의 색조가 되고 불투명도가 그 진하기입니다. 글자색이 자동이면 배경이 진할 때 그 밝기에 맞춰 밝은 글자나 어두운 글자를 고릅니다."

    var body: some View {
        Section {
            Picker("글꼴", selection: $settings.font) {
                ForEach(LargeTypeFont.allCases, id: \.self) { font in
                    Text(font.title).tag(font)
                }
            }
            // 설정 검색·show(section:) 으로 스크롤할 자리. 한 줄짜리 첫 행에만 붙인다 (SettingsView 주석 참고).
            .id(SettingsSection.largeType)
            if settings.font == .custom {
                customFontPicker
                if let warning = Self.customFontWarning(name: settings.customFontName, resolveFontName: LargeTypeStyle.installedFontName) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            Picker("정렬", selection: $settings.alignment) {
                ForEach(LargeTypeAlignment.allCases, id: \.self) { alignment in
                    Text(alignment.title).tag(alignment)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent("글자색") {
                HStack(spacing: 10) {
                    ColorPicker("글자색", selection: textColorBinding, supportsOpacity: false)
                        .labelsHidden()
                    colorState(isSet: settings.textColorHex != nil, unsetText: "자동", resetTitle: "자동으로") {
                        settings.textColorHex = nil
                    }
                }
            }

            Picker("배경", selection: $settings.backgroundMaterial) {
                ForEach(LargeTypeBackgroundMaterial.allCases, id: \.self) { material in
                    Text(material.title).tag(material)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent("배경색") {
                HStack(spacing: 10) {
                    ColorPicker("배경색", selection: backgroundColorBinding, supportsOpacity: true)
                        .labelsHidden()
                    colorState(
                        isSet: settings.backgroundColorHex != nil,
                        unsetText: settings.backgroundMaterial == .glass ? "색조 없음" : "기본 (짙은 회색)",
                        resetTitle: "기본으로"
                    ) {
                        settings.backgroundColorHex = nil
                    }
                }
            }

            Picker("배경 방식", selection: $settings.backgroundStyle) {
                ForEach(LargeTypeBackgroundStyle.allCases, id: \.self) { style in
                    Text(style.title).tag(style)
                }
            }
            .pickerStyle(.segmented)

            ValueSlider(title: "페이드 인", value: $settings.fadeInDuration, range: LargeTypeSettings.fadeInRange, step: 0.01) {
                $0 == 0 ? "없음" : String(format: "%.2f s", $0)
            }

            Text(Self.helpText)
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("큰 글자 기본값 복원") { settings.restoreDefaults() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                Button("미리보기") { LargeTypeController.shared.show(Self.previewText) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help("지금 설정으로 큰 글자를 띄웁니다. 아무 키나 클릭으로 닫힙니다.")
            }
        } header: {
            // 설정 검색·show(section:) 으로 이동해 오면 잠깐 강조색
            SettingsSectionHeader(section: .largeType)
        }
    }

    /// 사용자 지정 글꼴 이름에 대한 안내. 쓸 수 있는 글꼴이면 nil.
    static func customFontWarning(name: String, resolveFontName: (String) -> String?) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return "글꼴을 고르세요. 고르기 전에는 둥근 시스템 글꼴로 보입니다." }
        if resolveFontName(name) == nil { return "\u{201C}\(name)\u{201D} 글꼴을 찾을 수 없어 둥근 시스템 글꼴로 보입니다." }
        return nil
    }

    // MARK: - 하위 뷰

    /// 설치된 글꼴 가족 고르기. 저장된 이름이 목록에 없으면(지운 글꼴 등) 그 이름도 한 줄로 보인다.
    private var customFontPicker: some View {
        Picker("글꼴 이름", selection: $settings.customFontName) {
            if !fontFamilies.contains(settings.customFontName) {
                Text(settings.customFontName.isEmpty ? "고르세요" : settings.customFontName)
                    .tag(settings.customFontName)
            }
            ForEach(fontFamilies, id: \.self) { family in
                Text(family).tag(family)
            }
        }
        .onAppear {
            if fontFamilies.isEmpty { fontFamilies = NSFontManager.shared.availableFontFamilies }
        }
    }

    /// 색을 고르지 않았으면 그 상태 이름, 골랐으면 되돌리기 버튼
    @ViewBuilder
    private func colorState(isSet: Bool, unsetText: String, resetTitle: String, reset: @escaping () -> Void) -> some View {
        if isSet {
            Button(resetTitle, action: reset)
                .controlSize(.small)
        } else {
            Text(unsetText)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 바인딩

    /// ColorPicker 의 Color ↔ 설정의 "#RRGGBB" (자동이면 시스템 글자색에서 시작)
    private var textColorBinding: Binding<Color> {
        Binding(
            get: { settings.textColorHex.flatMap(HexColor.init(hex:))?.color ?? .primary },
            set: { color in
                guard let picked = HexColor(color: color) else { return }
                settings.textColorHex = HexColor(rgb: picked.rgb).hex
            }
        )
    }

    /// ColorPicker 의 Color ↔ 설정의 "#RRGGBBAA". 고르기 전에는 반투명 파랑(유리)·기본 단색에서 시작한다
    /// (불투명도 0 에서 시작하면 색을 골라도 보이지 않는다).
    private var backgroundColorBinding: Binding<Color> {
        Binding(
            get: {
                let stored = settings.backgroundColorHex.flatMap(HexColor.init(hex:))
                return (stored ?? Self.startingBackground(for: settings.backgroundMaterial)).color
            },
            set: { color in
                guard let picked = HexColor(color: color) else { return }
                settings.backgroundColorHex = picked.hex
            }
        )
    }

    private static func startingBackground(for material: LargeTypeBackgroundMaterial) -> HexColor {
        switch material {
        case .glass:
            return HexColor(rgb: RGB(r: 10.0 / 255, g: 132.0 / 255, b: 1), alpha: 0.5)
        case .solid:
            return HexColor(hex: LargeTypeSettings.defaultSolidColorHex) ?? HexColor(rgb: RGB(r: 0.08, g: 0.08, b: 0.08), alpha: 0.9)
        }
    }
}
