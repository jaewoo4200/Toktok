import SwiftUI
import ToktokCore

/// 설정 창 "모양" 섹션: 다크 모드용 테마(라이트·다크 두 벌과 편집할 테마), 미리보기(밝은 배경·어두운 배경), 유리 스타일(일반/맑음),
/// 색조 색·강도, 배경 어둡기, 글자 대비·그림자, 표시 줄 수, 결과 최대 수, ⌘1~⌘9 표시, 창 너비, 메뉴 막대 아이콘.
/// 미리보기는 런처와 같은 `PanelGlassAppearance` 로 그리므로 설정이 바뀌는 즉시 같은 유리·글자가 보인다.
/// 다크 모드에 다른 테마를 쓰면 유리·글자 값과 미리보기, 기본값 복원은 고른 테마(`PanelThemeSlot`) 하나에만 적용된다.
struct AppearanceSettings: View {
    @Bindable var settings: SettingsStore
    @Environment(\.colorScheme) private var systemColorScheme
    /// 두 벌일 때 편집하는 테마 (한 벌이면 라이트(공용) 슬롯만 쓴다)
    @State private var selectedSlot: PanelThemeSlot = .light
    @State private var isShowingMenuBarNotice = false

    var body: some View {
        let target = PanelThemeSlot.editingTarget(
            separateDarkTheme: settings.separateDarkTheme,
            selected: selectedSlot,
            systemScheme: systemColorScheme
        )
        let theme = settings.theme(for: target.slot)
        let appearance = PanelGlassAppearance(theme: theme, systemScheme: target.previewScheme)

        // 섹션 ID 는 한 줄짜리 뷰(첫 토글)에 붙인다
        Toggle("다크 모드에는 다른 테마", isOn: separateDarkThemeBinding)
            .id(SettingsSection.appearance)
            .onAppear { selectedSlot = systemColorScheme == .dark ? .dark : .light }
        if settings.separateDarkTheme {
            Picker("편집할 테마", selection: $selectedSlot) {
                ForEach(PanelThemeSlot.allCases, id: \.self) { slot in
                    Text(slot.title).tag(slot)
                }
            }
            .pickerStyle(.segmented)
        }
        Text(themeSlotsDescription)
            .font(.footnote)
            .foregroundStyle(.secondary)

        HStack(spacing: 10) {
            GlassPreview(appearance: appearance, backdrop: .bright, showsRowShortcuts: settings.showsRowShortcuts)
            GlassPreview(appearance: appearance, backdrop: .dark, showsRowShortcuts: settings.showsRowShortcuts)
        }

        Picker("유리 스타일", selection: glassStyleBinding(target.slot)) {
            ForEach(PanelGlassStyle.allCases, id: \.self) { style in
                Text(style.title).tag(style)
            }
        }
        .pickerStyle(.segmented)

        LabeledContent("색조") {
            HStack(spacing: 10) {
                ColorPicker("색조", selection: tintBinding(target.slot), supportsOpacity: false)
                    .labelsHidden()
                Slider(value: themeBinding(\PanelTheme.glassTintStrength, slot: target.slot), in: PanelTheme.tintStrengthRange)
                Text(theme.glassTintStrength == 0 ? "없음" : String(format: "%.0f%%", theme.glassTintStrength * 100))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        }

        LabeledContent("배경 어둡기") {
            HStack(spacing: 10) {
                Slider(value: themeBinding(\PanelTheme.glassDimming, slot: target.slot), in: PanelTheme.dimmingRange)
                Text(theme.glassDimming == 0 ? "없음" : String(format: "%.0f%%", theme.glassDimming * 100))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        }

        Picker("글자 대비", selection: themeBinding(\PanelTheme.textContrast, slot: target.slot)) {
            ForEach(TextContrastPreference.allCases, id: \.self) { preference in
                Text(preference.title).tag(preference)
            }
        }
        .pickerStyle(.segmented)

        // 적응형 글자는 색이 배경에 따라 바뀌어 반대색 그림자를 정할 수 없다
        Toggle("글자 그림자", isOn: themeBinding(\PanelTheme.textShadow, slot: target.slot))
            .disabled(appearance.text.tone == nil)

        Text(description(for: appearance, theme: theme))
            .font(.footnote)
            .foregroundStyle(.secondary)

        Toggle("→ 액션 목록에 파일 미리보기 (문서·이미지·텍스트 썸네일)", isOn: $settings.actionListPreviews)

        LabeledContent("표시 줄 수") {
            HStack(spacing: 8) {
                Text("\(settings.maxResults)줄")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("표시 줄 수", value: $settings.maxResults, in: 3...20)
                    .labelsHidden()
            }
        }
        LabeledContent("결과 최대 수") {
            HStack(spacing: 8) {
                Text("\(settings.maxRankedResults)개")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("결과 최대 수", value: $settings.maxRankedResults, in: 20...300, step: 10)
                    .labelsHidden()
            }
        }
        Toggle("결과 오른쪽에 ⌘1~⌘9 단축키 표시", isOn: $settings.showsRowShortcuts)
        // Text 는 마크다운을 해석하므로(~…~ 는 취소선) 글자 그대로 보여준다
        Text(verbatim: "패널은 표시 줄 수까지만 커지고, 그 아래 결과는 목록 안에서 스크롤합니다 (↓↑, PageDown/PageUp, Home/End, 휠). ⌘1~⌘9 는 목록의 1~9번째입니다. 표시를 꺼도 ⌘1~⌘9 는 그대로 동작합니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)
        ValueSlider(title: "창 너비", value: $settings.panelWidth, range: 560...900, step: 10) {
            String(format: "%.0f pt", $0)
        }

        Toggle("메뉴 막대에 아이콘 보이기", isOn: menuBarIconBinding)
            .alert(MenuBarIconNotice.title, isPresented: $isShowingMenuBarNotice) {
                Button("확인", role: .cancel) {}
                Button("아이콘 다시 보이기") { settings.showsMenuBarIcon = true }
            } message: {
                Text(verbatim: MenuBarIconNotice.message)
            }
        Text(verbatim: "아이콘을 숨겨도 런처에서 settings(또는 설정)를 치거나 런처가 열린 채 ⌘, 로 설정을 엽니다. Finder·Spotlight 에서 톡톡을 다시 열어도 설정 창이 열립니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)

        HStack {
            Spacer()
            Button(settings.separateDarkTheme ? "\(target.slot.title) 테마 기본값 복원" : "모양 기본값 복원") {
                settings.restoreDefaultAppearance(slot: target.slot)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
    }

    // MARK: - 바인딩

    /// 켜면 다크 모드 테마를 편집하도록 고른다 (처음 켜면 다크 슬롯은 지금 모양의 복사본)
    private var separateDarkThemeBinding: Binding<Bool> {
        Binding(
            get: { settings.separateDarkTheme },
            set: { isOn in
                settings.separateDarkTheme = isOn
                if isOn { selectedSlot = .dark }
            }
        )
    }

    /// 처음 숨길 때 한 번 안내 (`MenuBarIconNotice`)
    private var menuBarIconBinding: Binding<Bool> {
        Binding(
            get: { settings.showsMenuBarIcon },
            set: { showsIcon in
                if MenuBarIconNotice.apply(showsIcon: showsIcon, to: settings) {
                    isShowingMenuBarNotice = true
                }
            }
        )
    }

    /// 편집 중 테마의 값 하나
    private func themeBinding<Value>(_ keyPath: WritableKeyPath<PanelTheme, Value>, slot: PanelThemeSlot) -> Binding<Value> {
        Binding(
            get: { settings.theme(for: slot)[keyPath: keyPath] },
            set: { value in settings.updateTheme(for: slot) { $0.setting(keyPath, to: value) } }
        )
    }

    /// 맑음으로 바꾸면 배경 어둡기·글자 그림자를 함께 올린다 (`SettingsStore.selectGlassStyle`)
    private func glassStyleBinding(_ slot: PanelThemeSlot) -> Binding<PanelGlassStyle> {
        Binding(
            get: { settings.theme(for: slot).glassStyle },
            set: { settings.selectGlassStyle($0, slot: slot) }
        )
    }

    /// ColorPicker 의 Color ↔ 설정의 "#RRGGBB"
    private func tintBinding(_ slot: PanelThemeSlot) -> Binding<Color> {
        Binding(
            get: { RGB(hex: settings.theme(for: slot).glassTintHex)?.color ?? RGB(hex: PanelTheme.defaultGlassTintHex)!.color },
            set: { color in
                guard let rgb = RGB(color: color) else { return }
                settings.updateTheme(for: slot) { $0.setting(\.glassTintHex, to: rgb.hex) }
            }
        )
    }

    // MARK: - 설명

    /// 테마 한 벌/두 벌 안내. 두 벌이면 지금 런처가 쓰는 테마도 알린다.
    private var themeSlotsDescription: String {
        guard settings.separateDarkTheme else {
            return "한 가지 모양을 라이트·다크 모드에 함께 씁니다. 켜면 시스템 모양이 바뀔 때 런처가 그 모드의 테마로 바뀝니다."
        }
        let active = PanelThemeSlot.active(separateDarkTheme: true, systemIsDark: systemColorScheme == .dark)
        return "시스템이 다크 모드면 다크 모드 테마, 라이트 모드면 라이트 모드 테마로 런처를 그립니다 (지금은 \(active.title)). 아래 미리보기와 값은 고른 테마의 것입니다."
    }

    /// 지금 설정이 어떻게 보일지 말로 설명한다 (미리보기 보조)
    private func description(for appearance: PanelGlassAppearance, theme: PanelTheme) -> String {
        var parts: [String] = []
        parts.append(appearance.style == .clear
            ? "맑음: 뒤가 또렷이 비치는 유리. 배경 어둡기와 글자 그림자로 대비를 확보합니다."
            : "일반: 뒤를 흐리게 비치는 기본 유리.")
        switch (theme.textContrast, appearance.text.tone) {
        case (.automatic, nil):
            parts.append("글자 대비 자동: 라이트 모드의 일반 유리라 글자색은 유리가 뒤 배경에 맞춰 고릅니다 (밝은 배경 → 어두운 글자, 어두운 배경 → 밝은 글자). 글자 그림자는 고정 글자색에서만 쓸 수 있습니다.")
        case (.automatic, let tone?):
            let reason: String
            if appearance.tint != nil, theme.glassTintStrength >= TextContrast.strongTintStrength {
                reason = "진한 색조의 밝기에 맞춰"
            } else if appearance.style == .clear {
                reason = "맑은 유리라"
            } else {
                reason = "시스템 다크 모드에 맞춰"
            }
            parts.append("글자 대비 자동: 지금은 \(reason) \(tone.title)입니다.")
        case (_, let tone):
            parts.append("글자는 항상 \((tone ?? .dark).title)입니다.")
            if tone == .dark, appearance.style == .regular {
                parts.append("어두운 배경 위에서는 일반 유리가 어두워지므로 배경 어둡기(흰색 층)를 올려야 읽힙니다.")
            }
        }
        if appearance.dimming > 0 {
            parts.append(appearance.text.tone == nil
                ? "배경 어둡기는 라이트 모드라 흰색 층을 깔아 대비를 높입니다."
                : "배경 어둡기는 글자 반대색(밝은 글자에는 검정, 어두운 글자에는 흰색) 층을 깔아 대비를 높입니다.")
        }
        if appearance.text.drawsShadow {
            parts.append("글자 그림자는 글자 둘레에 반대색 윤곽을 그려 어떤 배경에서도 읽히게 합니다.")
        }
        return parts.joined(separator: " ")
    }
}

extension TextTone {
    var title: String { self == .light ? "밝은 글자" : "어두운 글자" }
}

extension TextContrastPreference {
    var title: String {
        switch self {
        case .automatic: return "자동"
        case .light: return "밝은 글자"
        case .dark: return "어두운 글자"
        }
    }
}

/// 런처 패널의 축소판 미리보기. 같은 유리를 밝은 배경(문서 창)과 어두운 배경(밤 사진) 위에 올려
/// 최악에 가까운 두 경우에서 글자가 어떻게 보이는지 나란히 보여준다.
private struct GlassPreview: View {
    enum Backdrop {
        case bright
        case dark

        var caption: String { self == .bright ? "밝은 배경" : "어두운 배경" }
    }

    let appearance: PanelGlassAppearance
    let backdrop: Backdrop
    /// 선택되지 않은 줄의 ⌘2 표시 (설정 "결과 오른쪽에 ⌘1~⌘9 단축키 표시")
    let showsRowShortcuts: Bool

    var body: some View {
        let text = appearance.text
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(spacing: 4) {
            ZStack {
                backdropView
                GlassEffectContainer {
                    VStack(spacing: 0) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass").font(.system(size: 12)).glassText(text.secondary, text)
                            Text("보고서").font(.system(size: 14)).glassText(text.primary, text)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        Rectangle().fill(text.separator).frame(height: 1).padding(.horizontal, 10)
                        previewRow(title: "보고서.pdf", subtitle: "~/Documents/2026", badge: "PDF", shortcut: "↩", selected: true)
                        previewRow(title: "보고서 초안", subtitle: "~/Desktop", badge: nil, shortcut: showsRowShortcuts ? "⌘2" : nil, selected: false)
                    }
                    .padding(3)
                    .background(appearance.dimmingColor, in: shape)
                    .glassEffect(appearance.glass, in: shape)
                }
                .environment(\.colorScheme, appearance.colorScheme)
                .padding(10)
            }
            .frame(height: 124)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(backdrop.caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(backdrop.caption) 위 패널 미리보기")
    }

    /// 밝은 배경: 흰 문서 창 (진한 본문 줄). 어두운 배경: 밤하늘 그라데이션과 밝은 빛 몇 개.
    @ViewBuilder
    private var backdropView: some View {
        switch backdrop {
        case .bright:
            ZStack(alignment: .topLeading) {
                Color(white: 0.98)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(0..<9, id: \.self) { line in
                        Capsule()
                            .fill(Color(white: line == 0 ? 0.15 : 0.35))
                            .frame(width: [150, 230, 210, 240, 120, 225, 200, 235, 90][line], height: line == 0 ? 7 : 4)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        case .dark:
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.05, green: 0.07, blue: 0.16), Color(red: 0.12, green: 0.08, blue: 0.20), Color(red: 0.02, green: 0.02, blue: 0.04)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
                Circle().fill(Color(red: 1, green: 0.75, blue: 0.4).opacity(0.85)).frame(width: 46).blur(radius: 8).offset(x: -80, y: 30)
                Circle().fill(Color.white.opacity(0.9)).frame(width: 18).blur(radius: 2).offset(x: 90, y: -36)
                Circle().fill(Color(red: 0.3, green: 0.5, blue: 1).opacity(0.6)).frame(width: 70).blur(radius: 14).offset(x: 70, y: 40)
            }
        }
    }

    private func previewRow(title: String, subtitle: String, badge: String?, shortcut: String?, selected: Bool) -> some View {
        let text = appearance.text
        return HStack(spacing: 6) {
            Image(systemName: "doc.text").font(.system(size: 14)).glassText(text.secondary, text).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(text.primary)
                Text(subtitle).font(.system(size: 9)).foregroundStyle(text.secondary)
            }
            .lineLimit(1)
            .glassTextShadow(text)
            Spacer(minLength: 4)
            if let badge {
                Text(badge)
                    .font(.system(size: 8, weight: .medium))
                    .glassText(text.secondary, text)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(text.fill, in: .capsule)
            }
            if let shortcut {
                Text(shortcut).font(.system(size: 9)).glassText(selected ? text.secondary : text.tertiary, text)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
        .glassEffect(selected ? Theme.selectionGlass : .identity, in: .rect(cornerRadius: 8))
    }
}

/// 설정 창 "사용 통계" 섹션: 요약 한 줄과 통계 창 열기 버튼
struct StatisticsSettings: View {
    var body: some View {
        LabeledContent("사용 통계") {
            Button("사용 통계 열기…") {
                UsageStatisticsWindowController.shared.show()
            }
            .buttonStyle(.glass)
        }
        .id(SettingsSection.statistics)
        Text("패널 호출, 검색, 액션 실행 횟수를 날짜별로 기록합니다. 메뉴 막대의 \u{201C}사용 통계…\u{201D}로도 열 수 있습니다.")
            .font(.footnote)
            .foregroundStyle(.secondary)
    }
}
