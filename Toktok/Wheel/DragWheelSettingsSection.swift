import SwiftUI
import ToktokCore

/// 설정 창의 "드래그 휠" 섹션 (F-30~F-33): 켜기, 분류별 수정키(런처 호출 키·Tangerine 과의 겹침 안내), 탭 홀드 한도, JPEG 품질,
/// PDF → 이미지 해상도. 아래에 변환 도구 표(설치 상태·경로·설치 안내)가 붙는다.
struct DragWheelSettingsSection: View {
    @Bindable var settings: DragWheelSettings
    /// 런처 호출 키 (휠 키와 겹치면 알린다)
    @Bindable var launcher: SettingsStore
    /// Tangerine 설치·실행 여부 (창이 뜰 때 한 번 읽고, 다시 보일 때 갱신한다)
    @State private var tangerine = TangerinePresence.Status(isInstalled: false, isRunning: false)

    var body: some View {
        Group {
            wheelSection
            ConverterToolsSection(settings: settings, registry: .shared)
        }
    }

    private var wheelSection: some View {
        Section {
            // 설정 검색·show(section:) 으로 스크롤할 자리. 한 줄짜리 첫 행에만 붙인다 (SettingsView 주석 참고).
            Toggle("파일 드래그 중 수정키 탭으로 휠 열기", isOn: $settings.isEnabled)
                .id(SettingsSection.dragWheel)
            // 같은 번들 ID 의 톡톡이 먼저 떠 있으면 드래그 감시는 그쪽만 한다 (InstanceOwnership, OwnedFeatures.startDragWheel, 리뷰 G 24)
            if let ownership = Self.ownershipNotice(InstanceOwnership.shared.statusText) {
                Label(ownership, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
            modifierPicker("변환 휠", selection: $settings.convertModifier)
            modifierPicker("도구 휠", selection: $settings.toolModifier)
            modifierPicker("액션 휠", selection: $settings.actionModifier)
            if hasDuplicateModifier {
                Label("같은 키를 두 휠에 매겼습니다. 변환 > 도구 > 액션 순서로 먼저 것이 열립니다.", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if settings.wheelModifiers.contains(.option) {
                Text("⌥ 는 Finder 가 드래그 중 '복사' 로 쓰는 키라 겹칠 수 있습니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let warning = WheelKeyConflicts.wheelWarning(
                launcherKey: launcher.triggerModifier, mode: launcher.triggerMode, wheelEnabled: settings.isEnabled, wheelKeys: settings.wheelModifiers
            ) {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if let notice = TangerinePresence.notice(tangerine, wheelEnabled: settings.isEnabled, wheelKeys: settings.wheelModifiers) {
                Label(notice, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(tangerine.isRunning ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
            ValueSlider(title: "탭 홀드 한도", value: $settings.tapHoldLimit, range: DragWheelSettings.tapHoldLimitRange, step: 0.05) {
                String(format: "%.2f s", $0)
            }
            Text(Self.tapHoldHint(seconds: settings.tapHoldLimit))
                .font(.footnote)
                .foregroundStyle(.secondary)
            LabeledContent("JPEG 품질") {
                HStack(spacing: 10) {
                    Slider(value: $settings.jpegQuality, in: 0.3...1.0, step: 0.05)
                    Text("\(Int((settings.jpegQuality * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
            }
            Picker("PDF → 이미지 해상도", selection: $settings.pdfRasterDPI) {
                ForEach(DragWheelSettings.pdfRasterDPIChoices, id: \.self) { dpi in
                    Text("\(dpi) DPI").tag(dpi)
                }
            }
            Text("PDF 쪽을 JPG·PNG 로 바꿀 때의 해상도입니다. 높을수록 파일이 커지고 오래 걸립니다. 도면·포스터·아주 긴 쪽처럼 큰 쪽은 그 쪽만 해상도를 자동으로 낮춥니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text("드래그 중 키를 한 번 톡 누르면 커서 자리에 휠이 뜹니다. 칸 위에 놓으면 실행, 휠 밖에 놓거나 Esc 를 누르면 닫힙니다. 결과는 원본 옆에 새 파일로 만들어지고 원본은 그대로 둡니다.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            // 설정 검색·show(section:) 으로 이동해 오면 잠깐 강조색
            SettingsSectionHeader(section: .dragWheel)
        }
        .onAppear { tangerine = TangerinePresence.current() }
    }

    /// 전역 입력을 맡지 않은 인스턴스에서 이 섹션에 보일 줄: 토글이 켜져 있어도 이 인스턴스에서는 휠이 뜨지 않는다
    static func ownershipNotice(_ statusText: String?) -> String? {
        statusText.map { "\($0). 그동안 이 인스턴스에서는 휠이 뜨지 않습니다." }
    }

    /// 홀드 한도 안내 문구. 초는 소수 둘째 자리까지, 끝의 0 은 뺀다 (0.30 → "0.3").
    static func tapHoldHint(seconds: Double) -> String {
        "드래그 중 수정키를 눌렀다 뗄 때(\(secondsText(seconds))초 안) 뜹니다. 더 오래 누르면 뜨지 않습니다."
    }

    static func secondsText(_ seconds: Double) -> String {
        var text = String(format: "%.2f", seconds)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private var hasDuplicateModifier: Bool {
        settings.wheelModifiers.count < 3
    }

    private func modifierPicker(_ title: String, selection: Binding<ModifierKey>) -> some View {
        Picker(title, selection: selection) {
            ForEach(ModifierKey.allCases, id: \.self) { key in
                Text(key.symbol).tag(key)
            }
        }
        .pickerStyle(.segmented)
    }
}
