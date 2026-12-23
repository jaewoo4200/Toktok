import AppKit
import SwiftUI
import ToktokCore

/// 런처 패널의 치수, 글꼴, 유리 스타일. 패널 높이 계산(LauncherViewModel)과 SwiftUI 배치가 같은 값을 쓴다.
enum Theme {
    // MARK: - 패널

    /// 유리 판 전체의 모서리 반경
    static let panelCornerRadius: CGFloat = 24
    /// 패널 윗변 위치: 가시 영역 위에서 높이의 18% 지점
    static let topOffsetRatio: CGFloat = 0.18
    /// 화면 가장자리와 패널 사이의 최소 여백
    static let screenMargin: CGFloat = 16
    /// 결과 수가 바뀔 때 패널 높이 애니메이션 시간
    static let resizeDuration: TimeInterval = 0.12

    // MARK: - 검색창

    static let searchBarHeight: CGFloat = 64
    static let searchBarHorizontalPadding: CGFloat = 20
    static let searchBarSpacing: CGFloat = 12
    static let searchFontSize: CGFloat = 24
    static let searchIconFont = Font.system(size: 20, weight: .medium)
    /// 입력 필드 글꼴 (AppKit). 저장하지 않고 매번 만든다 (NSFont 는 Sendable 이 아니다).
    static var searchNSFont: NSFont { .systemFont(ofSize: searchFontSize, weight: .regular) }

    // MARK: - 오류 문구

    static let errorBannerHeight: CGFloat = 28
    static let errorDisplayDuration: Duration = .milliseconds(2500)
    static let errorFont = Font.system(size: 12, weight: .medium)

    // MARK: - 목록 공통

    static let dividerThickness: CGFloat = 1
    /// 목록 위아래 여백의 합 (위 4 + 아래 4)
    static let listVerticalPadding: CGFloat = 8
    static let listHorizontalPadding: CGFloat = 8
    static let rowCornerRadius: CGFloat = 12
    static let rowHorizontalPadding: CGFloat = 12
    static let rowSpacing: CGFloat = 12

    // MARK: - 결과 줄

    static let resultRowHeight: CGFloat = 52
    static let iconSize: CGFloat = 32
    static let titleFont = Font.system(size: 15, weight: .medium)
    static let titleMatchFont = Font.system(size: 15, weight: .bold)
    static let subtitleFont = Font.system(size: 12)
    static let badgeFont = Font.system(size: 11, weight: .medium)
    static let shortcutFont = Font.system(size: 12, weight: .medium).monospacedDigit()
    /// 오른쪽 단축키 표시(↩, ⌘1…) 칸 너비. 종류 표시가 줄마다 같은 위치에 오도록 고정한다.
    static let shortcutColumnWidth: CGFloat = 30

    // MARK: - 액션 목록

    static let actionHeaderHeight: CGFloat = 56
    /// 파일 미리보기(썸네일)가 붙은 액션 목록 머리의 높이와 썸네일 칸 크기 (설정 `actionListPreviews`)
    static let actionPreviewHeaderHeight: CGFloat = 136
    static let actionPreviewSize = CGSize(width: 168, height: 112)
    static let actionPreviewCornerRadius: CGFloat = 8
    static let actionRowHeight: CGFloat = 40
    static let actionSymbolFont = Font.system(size: 14, weight: .medium)
    static let actionSymbolWidth: CGFloat = 24
    static let actionTitleFont = Font.system(size: 14, weight: .regular)

    // MARK: - 연락처 카드 (ContactCardView)

    /// 머리(이름·소속·사진) 높이: 사진 72 + 위아래 12
    static let contactCardHeaderHeight: CGFloat = 96
    static let contactCardPhotoSize: CGFloat = 72
    static let contactCardNameFont = Font.system(size: 22, weight: .semibold)
    static let contactCardDetailFont = Font.system(size: 13)
    static let contactCardLabelFont = Font.system(size: 13)
    static let contactCardValueFont = Font.system(size: 15)
    /// 라벨 칸 너비 (오른쪽 정렬)
    static let contactCardLabelWidth: CGFloat = 96
    /// 값 한 줄의 높이와 줄의 위아래 여백 합
    static let contactCardLineHeight: CGFloat = 22
    static let contactCardRowPadding: CGFloat = 8
    /// 종류가 바뀌는 묶음 사이 간격
    static let contactCardGroupSpacing: CGFloat = 10
    /// 바닥 안내 줄 ("↩ 이메일 보내기 · ⌘C 복사 …")
    static let contactCardFooterHeight: CGFloat = 30
    static let contactCardFooterFont = Font.system(size: 12, weight: .medium)

    static func contactCardRowHeight(lines: Int) -> CGFloat {
        CGFloat(max(1, lines)) * contactCardLineHeight + contactCardRowPadding
    }

    /// 항목 영역의 높이 (줄 높이 합 + 묶음 간격). 보이는 항목이 없으면 안내 한 줄.
    static func contactCardFieldsHeight(_ state: ContactCardState) -> CGFloat {
        let groups = state.visibleGroups
        guard !groups.isEmpty else { return contactCardRowHeight(lines: 1) }
        let rows = state.visibleFields.reduce(CGFloat(0)) { $0 + contactCardRowHeight(lines: $1.lineCount) }
        return rows + CGFloat(groups.count - 1) * contactCardGroupSpacing
    }

    // MARK: - 유리

    /// 선택된 줄의 강조 유리 (강조색으로 살짝 물들인다)
    static let selectionGlass: Glass = .regular.tint(Color.accentColor.opacity(0.35))

    // MARK: - 유리 위 글자 (`LauncherTextPalette`)

    /// 부제·배지·선택 줄의 단축키: 주 글자색의 이 불투명도
    static let secondaryTextOpacity = 0.8
    /// 다른 줄의 ⌘1… 힌트, "← 결과": 주 글자색의 이 불투명도
    static let tertiaryTextOpacity = 0.7
    /// 검색창 자리표시("톡톡"): 입력한 글자와 구별되게 더 옅게
    static let placeholderTextOpacity = 0.55
    /// 글자 그림자: 가까운 윤곽(작은 반경)과 넓은 번짐 두 겹. 색은 글자 반대색.
    static let textShadowNear = (opacity: 0.65, radius: 1.0, y: 0.5)
    static let textShadowFar = (opacity: 0.5, radius: 3.0)
}

/// 유리 위 글자색과 그림자. 런처 패널(과 설정 미리보기) 안의 글자·기호는 모두 이 스타일로 그린다.
/// 톤이 정해지면 고정색: 계층 스타일(.primary/.secondary/.tertiary, .fill, .separator)은 유리 위에서 뒤 배경과 섞여 그려지므로(vibrancy)
/// 맑은 유리나 중간 밝기 배경 위에서 회색으로 묻힌다. 고정색은 섞이지 않고, 대비는 어둡기 층과 그림자로 확보한다.
/// 톤이 없으면(적응형) 계층 스타일을 쓰되 부제·힌트를 주 글자색의 0.7~0.8 로 진하게 한다: Liquid Glass 가 뒤 배경 밝기에 맞춰
/// 글자를 밝게/어둡게 뒤집으므로, 라이트 모드 일반 유리가 어두운 배경 위에서 어두워져도 글자가 따라 밝아진다.
struct LauncherTextPalette: Equatable {
    /// nil 이면 적응형 (`TextContrast.resolve`)
    var tone: TextTone?
    /// 글자 반대색 그림자 (설정 "글자 그림자"). 적응형에서는 글자색을 미리 알 수 없어 그리지 않는다 (`drawsShadow`).
    var shadow: Bool

    var drawsShadow: Bool { shadow && tone != nil }

    /// 제목, 입력 글자: 불투명
    var primary: AnyShapeStyle { style(1) }
    /// 부제·배지·선택 줄의 단축키
    var secondary: AnyShapeStyle { style(Theme.secondaryTextOpacity) }
    /// 다른 줄의 ⌘1… 힌트, "← 결과"
    var tertiary: AnyShapeStyle { style(Theme.tertiaryTextOpacity) }
    /// 배지 바탕: 고정 톤이면 글자 반대색 (밝은 글자의 배지는 어두운 알약, 어두운 글자의 배지는 밝은 알약이라 배경과 상관없이 읽힌다)
    var fill: AnyShapeStyle { backing.map { AnyShapeStyle($0.opacity(0.25)) } ?? AnyShapeStyle(.fill.tertiary) }
    /// 구분선
    var separator: AnyShapeStyle { fixedColor.map { AnyShapeStyle($0.opacity(0.18)) } ?? AnyShapeStyle(.separator) }
    /// 글자 반대색. 그림자와 어둡기 층에 쓴다. 적응형이면 nil.
    var backing: Color? { tone.map { $0 == .light ? .black : .white } }

    private var fixedColor: Color? { tone.map { $0 == .light ? .white : Color(white: 0.04) } }

    private func style(_ opacity: Double) -> AnyShapeStyle {
        if let fixedColor { return AnyShapeStyle(fixedColor.opacity(opacity)) }
        return opacity >= 1 ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(opacity))
    }

    /// 검색 입력 필드(AppKit)용. 적응형이면 시스템 글자색 (유리 안에서 뒤 배경에 맞춰 바뀐다).
    var nsPrimary: NSColor {
        switch tone {
        case .light: return .white
        case .dark: return NSColor(white: 0.04, alpha: 1)
        case nil: return .labelColor
        }
    }
    var nsPlaceholder: NSColor {
        tone == nil ? .secondaryLabelColor : nsPrimary.withAlphaComponent(Theme.placeholderTextOpacity)
    }
    /// 검색 입력 필드 글자 그림자 (SwiftUI 쪽 두 겹 중 가까운 윤곽과 같은 값). 그리지 않으면 nil.
    var nsShadow: NSShadow? {
        guard drawsShadow else { return nil }
        let shadow = NSShadow()
        shadow.shadowColor = (tone == .light ? NSColor.black : NSColor.white).withAlphaComponent(Theme.textShadowNear.opacity)
        shadow.shadowBlurRadius = Theme.textShadowNear.radius * 2
        shadow.shadowOffset = NSSize(width: 0, height: -Theme.textShadowNear.y)
        return shadow
    }
}

extension View {
    /// 유리 위 글자·기호: 글자 스타일 + (켜져 있으면) 글자 반대색 그림자
    func glassText<S: ShapeStyle>(_ style: S, _ palette: LauncherTextPalette) -> some View {
        foregroundStyle(style).glassTextShadow(palette)
    }

    /// 이미 색을 정한 묶음(제목 + 부제 등)에 글자 그림자만. 아이콘 이미지에는 붙이지 않는다.
    func glassTextShadow(_ palette: LauncherTextPalette) -> some View {
        modifier(GlassTextShadow(palette: palette))
    }
}

private struct GlassTextShadow: ViewModifier {
    let palette: LauncherTextPalette

    func body(content: Content) -> some View {
        if palette.drawsShadow, let backing = palette.backing {
            content
                .shadow(color: backing.opacity(Theme.textShadowNear.opacity), radius: Theme.textShadowNear.radius, x: 0, y: Theme.textShadowNear.y)
                .shadow(color: backing.opacity(Theme.textShadowFar.opacity), radius: Theme.textShadowFar.radius)
        } else {
            content
        }
    }
}

// MARK: - 테마 (모양 한 벌)

/// 패널 모양 한 벌: 유리 스타일·색조·강도·배경 어둡기·글자 대비·글자 그림자 (설정 "모양").
/// 라이트(공용) 슬롯은 예전 그대로 `ui.*` 키 여섯 개에, 다크 슬롯은 `appearance.darkTheme` 에 JSON 으로 저장한다 (`SettingsStore.theme(for:)`).
struct PanelTheme: Equatable, Sendable {
    var glassStyle: PanelGlassStyle
    /// 색조 (sRGB "#RRGGBB"). 강도가 0 이면 쓰이지 않는다.
    var glassTintHex: String
    /// 색조 강도 0(없음)…1(진하게)
    var glassTintStrength: Double
    /// 배경 어둡기 0…0.5 (글자 반대색 층)
    var glassDimming: Double
    var textContrast: TextContrastPreference
    var textShadow: Bool

    static let defaultGlassTintHex = "#0A84FF"
    /// 맑음 유리의 기본(최소) 배경 어둡기. Apple Liquid Glass 지침의 맑은 유리 어둡게 하는 층 35% (흰 문서 창 위 실측으로 25% 보다 낫다고 확인)
    static let clearGlassDimming = 0.35
    static let dimmingRange: ClosedRange<Double> = 0...0.5
    static let tintStrengthRange: ClosedRange<Double> = 0...1

    /// 기본 모양 (설정 "모양 기본값 복원"): 일반 유리, 색조 없음, 어둡기 없음, 글자 대비 자동, 그림자 없음
    static let standard = PanelTheme(
        glassStyle: .regular,
        glassTintHex: defaultGlassTintHex,
        glassTintStrength: 0,
        glassDimming: 0,
        textContrast: .automatic,
        textShadow: false
    )

    /// 색조 강도·배경 어둡기를 범위 안으로 맞춘 값 (유한하지 않은 값은 0)
    var clamped: PanelTheme {
        var copy = self
        copy.glassTintStrength = Self.clamp(glassTintStrength, to: Self.tintStrengthRange)
        copy.glassDimming = Self.clamp(glassDimming, to: Self.dimmingRange)
        return copy
    }

    /// 값 하나만 바꾼 새 모양 (설정 창 바인딩용)
    func setting<Value>(_ keyPath: WritableKeyPath<PanelTheme, Value>, to value: Value) -> PanelTheme {
        var copy = self
        copy[keyPath: keyPath] = value
        return copy
    }

    /// 유리 스타일을 바꾼 새 모양과 다음 되돌리기에 쓸 기록. 맑음은 뒤가 거의 그대로 비치므로 배경 어둡기를 `clearGlassDimming` 이상으로 올리고
    /// 글자 그림자를 켠다 (Apple 지침: 맑은 유리에는 어둡게 하는 층). 그 뒤 두 값을 손대지 않고(`adjustment.after` 와 같으면) 일반으로 돌아오면
    /// 올리기 전 값으로 되돌린다.
    func selectingGlassStyle(
        _ style: PanelGlassStyle,
        after adjustment: ClearGlassAdjustment?
    ) -> (theme: PanelTheme, adjustment: ClearGlassAdjustment?) {
        var next = self
        next.glassStyle = style
        switch style {
        case .clear:
            next.glassDimming = max(glassDimming, Self.clearGlassDimming)
            next.textShadow = true
            let record = ClearGlassAdjustment(
                before: .init(dimming: glassDimming, shadow: textShadow),
                after: .init(dimming: next.glassDimming, shadow: next.textShadow)
            )
            return (next, record)
        case .regular:
            if let adjustment, glassDimming == adjustment.after.dimming, textShadow == adjustment.after.shadow {
                next.glassDimming = adjustment.before.dimming
                next.textShadow = adjustment.before.shadow
            }
            return (next, nil)
        }
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// 저장 형식: 열거형은 rawValue 문자열. 없거나 알 수 없는 값은 기본 모양의 값으로 읽는다 (다른 버전이 쓴 JSON 도 읽히게).
extension PanelTheme: Codable {
    private enum CodingKeys: String, CodingKey {
        case glassStyle, glassTintHex, glassTintStrength, glassDimming, textContrast, textShadow
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let base = PanelTheme.standard
        let decoded = PanelTheme(
            glassStyle: (try? container.decodeIfPresent(String.self, forKey: .glassStyle))
                .flatMap(PanelGlassStyle.init(rawValue:)) ?? base.glassStyle,
            glassTintHex: (try? container.decodeIfPresent(String.self, forKey: .glassTintHex))
                .flatMap { RGB(hex: $0)?.hex } ?? base.glassTintHex,
            glassTintStrength: (try? container.decodeIfPresent(Double.self, forKey: .glassTintStrength)) ?? base.glassTintStrength,
            glassDimming: (try? container.decodeIfPresent(Double.self, forKey: .glassDimming)) ?? base.glassDimming,
            textContrast: (try? container.decodeIfPresent(String.self, forKey: .textContrast))
                .flatMap(TextContrastPreference.init(rawValue:)) ?? base.textContrast,
            textShadow: (try? container.decodeIfPresent(Bool.self, forKey: .textShadow)) ?? base.textShadow
        )
        self = decoded.clamped
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(glassStyle.rawValue, forKey: .glassStyle)
        try container.encode(glassTintHex, forKey: .glassTintHex)
        try container.encode(glassTintStrength, forKey: .glassTintStrength)
        try container.encode(glassDimming, forKey: .glassDimming)
        try container.encode(textContrast.rawValue, forKey: .textContrast)
        try container.encode(textShadow, forKey: .textShadow)
    }
}

/// 맑음으로 바꾸며 올린 배경 어둡기·글자 그림자와 그 전 값 (`PanelTheme.selectingGlassStyle`). 저장하지 않는다.
struct ClearGlassAdjustment: Equatable, Sendable {
    struct Contrast: Equatable, Sendable {
        var dimming: Double
        var shadow: Bool
    }

    var before: Contrast
    var after: Contrast
}

/// 모양 슬롯: 라이트(공용)와 다크. 다크 슬롯은 설정 "다크 모드에는 다른 테마" 를 켰을 때만 쓴다.
enum PanelThemeSlot: String, CaseIterable, Sendable {
    case light
    case dark

    var title: String { self == .light ? "라이트 모드" : "다크 모드" }

    /// 런처가 지금 쓸 슬롯: 다른 테마를 켜고 시스템이 다크 모드면 다크, 아니면 라이트(공용)
    static func active(separateDarkTheme: Bool, systemIsDark: Bool) -> PanelThemeSlot {
        separateDarkTheme && systemIsDark ? .dark : .light
    }

    /// 설정 창에서 편집할 슬롯과 미리보기를 그릴 모양. 한 벌이면 라이트(공용) 슬롯을 지금 시스템 모양으로,
    /// 두 벌이면 고른 슬롯을 그 슬롯이 쓰일 모양(라이트/다크)으로 그린다.
    static func editingTarget(
        separateDarkTheme: Bool,
        selected: PanelThemeSlot,
        systemScheme: ColorScheme
    ) -> (slot: PanelThemeSlot, previewScheme: ColorScheme) {
        guard separateDarkTheme else { return (.light, systemScheme) }
        return (selected, selected == .dark ? .dark : .light)
    }
}

/// 설정(`SettingsStore` 의 모양 항목)에서 읽은 패널 유리 모양. 런처 패널과 설정 창 미리보기가 같은 값을 쓴다.
struct PanelGlassAppearance: Equatable {
    var style: PanelGlassStyle
    /// 색조 (강도 0 이면 nil)
    var tint: Color?
    /// 어둡기 층의 불투명도 0…0.5
    var dimming: Double
    /// 글자 스타일과 그림자 (자동이면 유리 스타일·색조 밝기·시스템 모양으로 정한 결과)
    var text: LauncherTextPalette
    /// 시스템(창) 모양
    var systemScheme: ColorScheme

    init(style: PanelGlassStyle, tint: Color?, dimming: Double, text: LauncherTextPalette, systemScheme: ColorScheme) {
        self.style = style
        self.tint = tint
        self.dimming = dimming
        self.text = text
        self.systemScheme = systemScheme
    }

    /// 지금 시스템 모양에 쓸 슬롯(`PanelThemeSlot.active`)의 모양.
    /// - Parameter systemScheme: 시스템(창) 모양. 다크 모드 테마를 고르고, 글자 대비가 자동일 때 일반 유리의 글자 톤을 정한다.
    @MainActor
    init(settings: SettingsStore, systemScheme: ColorScheme) {
        let slot = PanelThemeSlot.active(separateDarkTheme: settings.separateDarkTheme, systemIsDark: systemScheme == .dark)
        self.init(theme: settings.theme(for: slot), systemScheme: systemScheme)
    }

    /// 모양 한 벌을 그 시스템 모양에서 그릴 값으로
    init(theme: PanelTheme, systemScheme: ColorScheme) {
        style = theme.glassStyle
        let strength = min(max(theme.glassTintStrength, 0), 1)
        dimming = min(max(theme.glassDimming, 0), 0.5)
        let rgb = strength > 0 ? RGB(hex: theme.glassTintHex) : nil
        tint = rgb.map { $0.color.opacity(strength) }
        let tone = TextContrast.resolve(
            preference: theme.textContrast,
            isClearGlass: style == .clear,
            tintLuminance: rgb?.luminance,
            tintStrength: strength,
            systemIsDark: systemScheme == .dark
        )
        text = LauncherTextPalette(tone: tone, shadow: theme.textShadow)
        self.systemScheme = systemScheme
    }

    /// 패널 전체를 이루는 한 장의 유리 판
    var glass: Glass {
        var glass: Glass = style == .clear ? .clear : .regular
        if let tint { glass = glass.tint(tint) }
        return glass
    }

    /// 패널 안 SwiftUI 모양. 밝은 글자면 다크, 어두운 글자면 라이트로 강제해 유리 판·선택 줄 유리·진행 표시가 글자 톤과 어울리게 한다.
    /// 적응형이면 시스템 모양 그대로.
    var colorScheme: ColorScheme {
        switch text.tone {
        case .light: return .dark
        case .dark: return .light
        case nil: return systemScheme
        }
    }

    /// 유리와 내용 사이에 까는 어둡기 층의 색: 글자 반대색 (밝은 글자 → 검정, 어두운 글자 → 흰색). 적응형이면 시스템 모양을 따른다.
    var dimmingColor: Color {
        (text.backing ?? (systemScheme == .dark ? .black : .white)).opacity(dimming)
    }
}

/// "#RRGGBB" ↔ sRGB 성분. 설정 저장(문자열)과 SwiftUI Color 사이의 변환.
struct RGB: Equatable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        r = Double((value >> 16) & 0xFF) / 255
        g = Double((value >> 8) & 0xFF) / 255
        b = Double(value & 0xFF) / 255
    }

    /// SwiftUI Color → sRGB 성분 (변환할 수 없으면 nil)
    init?(color: Color) {
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        r = Double(converted.redComponent)
        g = Double(converted.greenComponent)
        b = Double(converted.blueComponent)
    }

    var hex: String {
        String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    var color: Color { Color(red: r, green: g, blue: b) }

    /// 상대 휘도 (sRGB 감마 역변환 후 가중합, 0…1)
    var luminance: Double { TextContrast.relativeLuminance(red: r, green: g, blue: b) }
}

/// "#RRGGBB" 또는 "#RRGGBBAA" ↔ sRGB 성분 + 불투명도. 큰 글자 설정의 글자색·배경색 저장에 쓴다.
struct HexColor: Equatable {
    var rgb: RGB
    /// 불투명도 0…1
    var alpha: Double

    init(rgb: RGB, alpha: Double = 1) {
        self.rgb = rgb
        self.alpha = alpha.isFinite ? min(max(alpha, 0), 1) : 1
    }

    init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        switch text.count {
        case 6:
            guard let rgb = RGB(hex: text) else { return nil }
            self.init(rgb: rgb)
        case 8:
            guard let rgb = RGB(hex: String(text.prefix(6))), let alphaByte = UInt8(text.suffix(2), radix: 16) else { return nil }
            self.init(rgb: rgb, alpha: Double(alphaByte) / 255)
        default:
            return nil
        }
    }

    /// SwiftUI Color → sRGB 성분 + 불투명도 (변환할 수 없으면 nil)
    init?(color: Color) {
        guard let converted = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        self.init(
            rgb: RGB(r: Double(converted.redComponent), g: Double(converted.greenComponent), b: Double(converted.blueComponent)),
            alpha: Double(converted.alphaComponent)
        )
    }

    /// 불투명하면 "#RRGGBB", 아니면 "#RRGGBBAA"
    var hex: String {
        let alphaByte = Int((alpha * 255).rounded())
        return alphaByte >= 255 ? rgb.hex : rgb.hex + String(format: "%02X", alphaByte)
    }

    var color: Color { rgb.color.opacity(alpha) }
}
