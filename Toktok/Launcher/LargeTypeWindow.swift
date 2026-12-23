import AppKit
import SwiftUI
import ToktokCore

/// 큰 글자(Large Type, Alfred 대응). 마우스가 있는 화면 한가운데에 글자를 화면 너비에 맞춰 크게 띄운다.
///
/// - 모양은 설정(`LargeTypeSettings`: 글꼴·글자색·배경·정렬·페이드 인·배경 방식)을 따른다. 기본은 화면 전체를 덮는 투명 패널(옅게 어둡게)에
///   글자를 감싸는 Liquid Glass 판 하나. '화면 채우기' 면 배경(유리 또는 단색)이 화면 전체를 덮는다. 아무 키나 누르거나 아무 곳이나 클릭하면 닫힌다.
/// - nonactivating 패널이라 다른 앱의 포커스를 뺏지 않는다. 키 입력을 받으려고 key 창이 된다.
/// - 토스트(`autoDismiss`) 모드는 key 창이 되지 않고 마우스도 통과시킨다. 배경 방식과 상관없이 화면을 덮지 않고 판만 보이며(글꼴·색은 설정대로),
///   그 사이 키·클릭은 원래 앱으로 간다.
/// - 글자 크기는 길이에 맞춰 줄인다 (한 줄이면 아주 크게, 길면 여러 줄로 작게).
@MainActor
final class LargeTypeController {
    static let shared = LargeTypeController()

    private let settings: LargeTypeSettings
    private var panel: LargeTypePanel?
    private var dismissTask: Task<Void, Never>?

    init(settings: LargeTypeSettings = .shared) {
        self.settings = settings
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// `autoDismiss` 를 주면 그 시간 뒤 스스로 닫힌다 (워크플로 알림 대체 토스트용).
    /// 토스트는 사용자가 부른 것이 아니므로 입력을 가로채지 않는다 (key 창이 되지 않고, 클릭은 아래 창으로 통과).
    func show(_ text: String, autoDismiss: Duration? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        dismissTask?.cancel()
        dismissTask = nil
        if let autoDismiss {
            dismissTask = Task { [weak self] in
                try? await Task.sleep(for: autoDismiss)
                guard !Task.isCancelled else { return }
                self?.hide()
            }
        }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else { return }

        let isToast = autoDismiss != nil
        let style = LargeTypeStyle(settings: settings, isToast: isToast)
        let panel = self.panel ?? makePanel()
        panel.setFrame(screen.frame, display: false)
        panel.setRootView(LargeTypeView(text: text, screenSize: screen.frame.size, style: style) { [weak self] in self?.hide() })
        // 같은 패널을 큰 글자와 토스트가 번갈아 쓰므로 매번 정한다
        panel.ignoresMouseEvents = isToast
        let fadesIn = style.fadeInDuration > 0
        panel.alphaValue = fadesIn ? 0 : 1
        panel.orderFrontRegardless()
        if !isToast {
            panel.makeKey()
        }
        guard fadesIn else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = style.fadeInDuration
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        }
    }

    private func makePanel() -> LargeTypePanel {
        let panel = LargeTypePanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onDismiss = { [weak self] in self?.hide() }
        self.panel = panel
        return panel
    }
}

/// 키·클릭을 받으면 닫는 패널. 수정키만 누르는 것(⌥ 더블 탭으로 런처 부르기 등)은 무시한다.
final class LargeTypePanel: NSPanel {
    var onDismiss: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    func setRootView(_ view: LargeTypeView) {
        let hostingView = NSHostingView(rootView: view)
        hostingView.sizingOptions = []
        contentView = hostingView
    }

    override func keyDown(with event: NSEvent) {
        onDismiss?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        onDismiss?()
        return true
    }

    override func cancelOperation(_ sender: Any?) {
        onDismiss?()
    }

    override func mouseDown(with event: NSEvent) {
        onDismiss?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onDismiss?()
    }

    override func resignKey() {
        super.resignKey()
        onDismiss?()
    }
}

/// 큰 글자 화면이 쓰는 값. 설정(`LargeTypeSettings`)과 토스트 여부로 뷰 밖에서 정한다 (테스트는 이 값을 본다).
/// 기본 설정이면 예전 고정 모양과 같다: 둥근 semibold, 가운데 정렬, 적응형 글자, 색조 없는 유리 판, 화면 옅게 어둡게, 페이드 인 0.12초.
struct LargeTypeStyle: Equatable {
    /// 글꼴: 시스템 글꼴의 모양, 또는 설치된 글꼴 이름(PostScript·전체 이름)
    enum Face: Equatable {
        case system(Font.Design)
        case named(String)
    }

    /// 배경 재료: 유리(색조) 또는 단색
    enum Fill: Equatable {
        case glass(tint: Color?)
        case solid(Color)
    }

    var face: Face
    var textAlignment: TextAlignment
    /// 화면 채우기에서 글자 묶음을 놓는 가로 자리 (세로는 가운데)
    var frameAlignment: Alignment
    /// nil 이면 적응형 (`.primary`: 유리가 뒤 배경에 맞춰 글자를 밝게/어둡게 뒤집는다)
    var textColor: Color?
    /// 글자 톤에 맞춰 강제할 모양 (밝은 글자 → 다크, 어두운 글자 → 라이트: 유리 판이 글자와 어울리게). nil 이면 시스템 모양.
    var colorScheme: ColorScheme?
    var fill: Fill
    /// 배경이 화면 전체를 채운다 (배경 방식 '화면 채우기'. 토스트는 늘 false)
    var fillsScreen: Bool
    /// 글자를 감싼 판 둘레의 화면을 옅게 어둡게 덮어 클릭을 받는다 (배경 방식 '글자 감싸기'. 토스트는 false)
    var dimsScreen: Bool
    var fadeInDuration: TimeInterval

    static let weight: Font.Weight = .semibold
    /// 글자 감싸기에서 화면을 덮는 검정의 불투명도 (완전히 투명하면 클릭이 아래 창으로 간다)
    static let screenDimOpacity = 0.18
    static let plateCornerRadius: CGFloat = 36
    static let platePadding = EdgeInsets(top: 36, leading: 48, bottom: 36, trailing: 48)
    /// 바깥 여백: 판(또는 화면 채우기의 글자)이 화면의 약 88% × 78% 를 넘지 않게
    static let horizontalMarginRatio: CGFloat = 0.06
    static let verticalMarginRatio: CGFloat = 0.11
    /// 단색 배경색을 읽을 수 없을 때 (`LargeTypeSettings.defaultSolidColorHex` 와 같은 색)
    private static let fallbackSolid = HexColor(rgb: RGB(r: 20.0 / 255, g: 20.0 / 255, b: 20.0 / 255), alpha: 0.9)

    /// - Parameter resolveFontName: 사용자 지정 글꼴 이름 → 설치된 글꼴 이름 (없으면 nil). 테스트는 가짜를 넘긴다.
    @MainActor
    init(settings: LargeTypeSettings, isToast: Bool, resolveFontName: (String) -> String? = LargeTypeStyle.installedFontName) {
        face = Self.fontFace(for: settings.font, customName: settings.customFontName, resolveFontName: resolveFontName)
        let alignments = Self.alignments(for: settings.alignment)
        textAlignment = alignments.text
        frameAlignment = alignments.frame
        let background = Self.background(material: settings.backgroundMaterial, colorHex: settings.backgroundColorHex)
        fill = background.fill
        let customText = settings.textColorHex.flatMap(HexColor.init(hex:))
        let tone = Self.textTone(customText: customText, backing: background.backing)
        textColor = customText.map { HexColor(rgb: $0.rgb).color } ?? tone.map(Self.fixedTextColor)
        colorScheme = tone.map { $0 == .light ? ColorScheme.dark : ColorScheme.light }
        fillsScreen = !isToast && settings.backgroundStyle == .fill
        dimsScreen = !isToast && settings.backgroundStyle == .wrap
        fadeInDuration = LargeTypeSettings.clampedFadeIn(settings.fadeInDuration)
    }

    /// 지금 글꼴로 이 크기의 SwiftUI 글꼴
    func font(size: CGFloat) -> Font {
        switch face {
        case .system(let design): return .system(size: size, weight: Self.weight, design: design)
        case .named(let name): return .custom(name, size: size).weight(Self.weight)
        }
    }

    /// 글꼴 선택 → 그릴 글꼴. 사용자 지정은 설치된 글꼴이어야 하고, 이름이 비었거나 없는 글꼴이면 둥근 시스템 글꼴 (기본 모양).
    static func fontFace(for font: LargeTypeFont, customName: String, resolveFontName: (String) -> String?) -> Face {
        switch font {
        case .system: return .system(.default)
        case .rounded: return .system(.rounded)
        case .monospaced: return .system(.monospaced)
        case .serif: return .system(.serif)
        case .custom:
            let name = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, let resolved = resolveFontName(name) else { return .system(.rounded) }
            return .named(resolved)
        }
    }

    static func alignments(for alignment: LargeTypeAlignment) -> (text: TextAlignment, frame: Alignment) {
        switch alignment {
        case .leading: return (.leading, .leading)
        case .center: return (.center, .center)
        case .trailing: return (.trailing, .trailing)
        }
    }

    /// 배경 재료와 색 → 그릴 배경과 글자 톤을 정할 색. 유리 배경색이 없거나 완전히 투명하면 색조 없는 유리 (기본 모양).
    static func background(material: LargeTypeBackgroundMaterial, colorHex: String?) -> (fill: Fill, backing: HexColor?) {
        let color = colorHex.flatMap(HexColor.init(hex:))
        switch material {
        case .glass:
            guard let color, color.alpha > 0 else { return (.glass(tint: nil), nil) }
            return (.glass(tint: color.color), color)
        case .solid:
            let solid = color ?? HexColor(hex: LargeTypeSettings.defaultSolidColorHex) ?? fallbackSolid
            return (.solid(solid.color), solid)
        }
    }

    /// 글자 톤. 직접 고른 글자색이면 그 밝기로(밝은 색 → 밝은 글자). 자동이면 배경이 진할 때(불투명도 ≥ `TextContrast.strongTintStrength`)만
    /// 배경 밝기로 고르고(어두운 배경 → 밝은 글자), 옅은 배경(색조 없는 유리 포함)은 nil = 적응형.
    static func textTone(customText: HexColor?, backing: HexColor?) -> TextTone? {
        if let customText {
            return customText.rgb.luminance < TextContrast.tintLuminanceCutoff ? .dark : .light
        }
        guard let backing, backing.alpha >= TextContrast.strongTintStrength else { return nil }
        return backing.rgb.luminance < TextContrast.tintLuminanceCutoff ? .light : .dark
    }

    /// 자동 글자색이 톤으로 정해졌을 때의 고정색 (런처 글자와 같은 흰색 / 거의 검정)
    static func fixedTextColor(_ tone: TextTone) -> Color {
        tone == .light ? .white : Color(white: 0.04)
    }

    /// 글자 수로 정한 시작 크기. 넘치면 minimumScaleFactor 가 더 줄인다.
    static func fittingFontSize(for text: String, screenSize: CGSize) -> CGFloat {
        let longestLine = text.split(whereSeparator: \.isNewline).map(\.count).max() ?? text.count
        let width = screenSize.width * 0.8
        // 한 글자 폭을 글자 크기의 약 0.62 배로 잡는다 (한글은 1 배에 가깝지만 줄바꿈으로 넘어간다)
        let fitting = width / max(CGFloat(min(longestLine, 40)), 1) / 0.62
        return min(max(fitting, 28), screenSize.height * 0.32)
    }

    /// 설치된 글꼴의 이름(PostScript·전체 이름)이면 그대로, 글꼴 가족 이름이면 그 가족의 첫 글꼴 PostScript 이름. 없으면 nil.
    static func installedFontName(_ name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        if NSFont(name: name, size: 12) != nil { return name }
        guard let members = NSFontManager.shared.availableMembers(ofFontFamily: name),
              let postScriptName = members.first?.first as? String else { return nil }
        return postScriptName
    }
}

/// 큰 글자 화면: 글자 감싸기면 옅게 어두운 화면 + 가운데 판, 화면 채우기면 화면 전체 배경 위 글자. 토스트 모드는 판만.
struct LargeTypeView: View {
    let text: String
    let screenSize: CGSize
    let style: LargeTypeStyle
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var systemColorScheme

    var body: some View {
        ZStack {
            if style.fillsScreen {
                Color.clear
                    .modifier(LargeTypeFillModifier(fill: style.fill, shape: Rectangle()))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onDismiss)
                label
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: style.frameAlignment)
                    .padding(.horizontal, screenSize.width * LargeTypeStyle.horizontalMarginRatio)
                    .padding(.vertical, screenSize.height * LargeTypeStyle.verticalMarginRatio)
                    // 글자 위 클릭도 아래 배경이 받아 닫는다
                    .allowsHitTesting(false)
            } else {
                if style.dimsScreen {
                    // 클릭을 받으려면 완전히 투명하면 안 된다 (투명 픽셀은 창 서버가 아래 창으로 넘긴다)
                    Color.black.opacity(LargeTypeStyle.screenDimOpacity)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onDismiss)
                }
                label
                    .padding(LargeTypeStyle.platePadding)
                    .modifier(LargeTypeFillModifier(
                        fill: style.fill,
                        shape: RoundedRectangle(cornerRadius: LargeTypeStyle.plateCornerRadius, style: .continuous)
                    ))
                    .onTapGesture(perform: onDismiss)
                    // 바깥 여백으로 판이 화면을 다 덮지 않게 한다. 글자가 짧으면 판이 글자에 맞춰 작아진다.
                    .padding(.horizontal, screenSize.width * LargeTypeStyle.horizontalMarginRatio)
                    .padding(.vertical, screenSize.height * LargeTypeStyle.verticalMarginRatio)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .environment(\.colorScheme, style.colorScheme ?? systemColorScheme)
    }

    private var label: some View {
        Text(text)
            .font(style.font(size: LargeTypeStyle.fittingFontSize(for: text, screenSize: screenSize)))
            .multilineTextAlignment(style.textAlignment)
            .lineLimit(nil)
            .minimumScaleFactor(0.15)
            .foregroundStyle(style.textColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
    }
}

/// 큰 글자 배경을 모양 안에 그린다: 유리(색조) 또는 단색
private struct LargeTypeFillModifier<S: Shape>: ViewModifier {
    let fill: LargeTypeStyle.Fill
    let shape: S

    func body(content: Content) -> some View {
        switch fill {
        case .glass(let tint):
            content.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        case .solid(let color):
            content.background(color, in: shape)
        }
    }
}
