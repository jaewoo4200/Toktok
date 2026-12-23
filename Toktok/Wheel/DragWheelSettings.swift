import Foundation
import Observation
import ToktokCore

/// 드래그 휠(F-30)과 변환 엔진(F-31~F-33)의 설정. UserDefaults 에 저장하고 @Observable 로 알린다.
/// SettingsStore 와 파일을 나눠 둔 것은 다른 기능 세션과의 병합 충돌을 줄이기 위해서다. 모든 접근은 메인 액터에서.
@MainActor
@Observable
final class DragWheelSettings {
    static let shared = DragWheelSettings()

    private let defaults: UserDefaults

    /// 드래그 휠 켜기/끄기. 꺼져 있으면 드래그 감시 자체를 하지 않는다.
    var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.enabled) }
    }
    /// 드래그 중 이 키를 탭하면 변환 휠 (기본 ⇧)
    var convertModifier: ModifierKey {
        didSet { defaults.set(convertModifier.rawValue, forKey: Keys.convertModifier) }
    }
    /// 도구 휠 (기본 ⌘)
    var toolModifier: ModifierKey {
        didSet { defaults.set(toolModifier.rawValue, forKey: Keys.toolModifier) }
    }
    /// 액션 휠 (기본 ⌃)
    var actionModifier: ModifierKey {
        didSet { defaults.set(actionModifier.rawValue, forKey: Keys.actionModifier) }
    }
    /// 휠 탭의 홀드 한도(초): 드래그 중 수정키를 눌렀다 이 시간 안에 떼야 휠이 뜬다 (SPEC F-01 "판정 파라미터는 설정값으로 노출").
    /// 더 오래 쥐었다 떼면(롱프레스, Finder 의 ⌘ 이동 배지 확인, ⌃+스크롤) 뜨지 않는다. 기본 0.3 (RE-01 뗌 유예).
    /// `tapHoldLimitRange` 밖의 값과 유한하지 않은 값은 범위 안으로 맞춰 저장한다.
    var tapHoldLimit: Double {
        get { storedTapHoldLimit }
        set {
            storedTapHoldLimit = Self.clampedTapHoldLimit(newValue)
            defaults.set(storedTapHoldLimit, forKey: Keys.tapHoldLimit)
        }
    }
    /// `tapHoldLimit` 의 저장소 (@Observable 이 이것을 추적한다)
    private var storedTapHoldLimit: Double
    /// JPEG 저장 품질 (0.3 … 1.0). 이미지 압축·JPG 변환·PDF 쪽→JPG 에 쓴다.
    var jpegQuality: Double {
        didSet { defaults.set(jpegQuality, forKey: Keys.jpegQuality) }
    }
    /// PDF 쪽 → JPG/PNG 해상도 (DPI). `pdfRasterDPIChoices` 중 하나 (기본 300). PDF 압축·PDF → PPTX 의 쪽 그림은 따로 144dpi 다.
    var pdfRasterDPI: Int {
        didSet { defaults.set(pdfRasterDPI, forKey: Keys.pdfRasterDPI) }
    }
    /// ffmpeg 실행 파일 경로. 없거나 실행할 수 없으면 ffmpeg 가 필요한 변환은 비활성화된다.
    var ffmpegPath: String {
        didSet { defaults.set(ffmpegPath, forKey: Keys.ffmpegPath) }
    }

    /// 외부 변환 도구의 경로 (ffmpeg 를 뺀 나머지: 변환기 이름 → 경로). 비어 있으면 기본 위치(/opt/homebrew/bin 등)에서 찾는다.
    var toolPaths: [String: String] {
        didSet { defaults.set(toolPaths, forKey: Keys.toolPaths) }
    }

    private enum Keys {
        static let enabled = "wheel.enabled"
        static let convertModifier = "wheel.modifier.convert"
        static let toolModifier = "wheel.modifier.tool"
        static let actionModifier = "wheel.modifier.action"
        static let tapHoldLimit = "wheel.tapHoldLimit"
        static let jpegQuality = "convert.jpegQuality"
        static let pdfRasterDPI = "convert.pdfRasterDPI"
        static let ffmpegPath = "convert.ffmpegPath"
        static let toolPaths = "convert.toolPaths"
    }

    static let defaultFFmpegPath = "/opt/homebrew/bin/ffmpeg"
    static let defaultJPEGQuality = 0.85
    /// PDF 쪽 → 이미지 해상도의 선택지와 기본값 (tangerine-8: 예전에는 144 고정)
    nonisolated static let pdfRasterDPIChoices = [72, 144, 300, 600]
    nonisolated static let defaultPDFRasterDPI = 300

    /// 저장된 해상도가 선택지에 없으면(손으로 고친 값 등) 기본값
    nonisolated static func validPDFRasterDPI(_ value: Int?) -> Int {
        guard let value, pdfRasterDPIChoices.contains(value) else { return defaultPDFRasterDPI }
        return value
    }
    /// 휠 탭 홀드 한도의 기본값(초). 런처 더블 탭의 뗌 유예와 같은 RE-01 값이다.
    static let defaultTapHoldLimit = TapConfig().releaseGrace
    /// 설정 창 슬라이더와 저장값의 범위(초)
    static let tapHoldLimitRange: ClosedRange<Double> = 0.15...0.8

    /// 홀드 한도를 범위 안으로. NaN·무한대는 기본값.
    static func clampedTapHoldLimit(_ value: Double) -> Double {
        guard value.isFinite else { return defaultTapHoldLimit }
        return min(max(value, tapHoldLimitRange.lowerBound), tapHoldLimitRange.upperBound)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        convertModifier = ModifierKey(rawValue: defaults.string(forKey: Keys.convertModifier) ?? "") ?? .shift
        toolModifier = ModifierKey(rawValue: defaults.string(forKey: Keys.toolModifier) ?? "") ?? .command
        actionModifier = ModifierKey(rawValue: defaults.string(forKey: Keys.actionModifier) ?? "") ?? .control
        storedTapHoldLimit = Self.clampedTapHoldLimit(defaults.object(forKey: Keys.tapHoldLimit) as? Double ?? Self.defaultTapHoldLimit)
        jpegQuality = defaults.object(forKey: Keys.jpegQuality) as? Double ?? Self.defaultJPEGQuality
        pdfRasterDPI = Self.validPDFRasterDPI(defaults.object(forKey: Keys.pdfRasterDPI) as? Int)
        ffmpegPath = defaults.string(forKey: Keys.ffmpegPath) ?? Self.defaultFFmpegPath
        toolPaths = defaults.dictionary(forKey: Keys.toolPaths) as? [String: String] ?? [:]
    }

    // MARK: - 조회

    /// 분류 → 수정키
    func modifier(for category: ActionCategory) -> ModifierKey {
        switch category {
        case .convert: return convertModifier
        case .tool: return toolModifier
        case .action: return actionModifier
        }
    }

    /// 수정키 → 분류. 같은 키를 두 분류에 매겼으면 변환 > 도구 > 액션 순으로 먼저 것을 돌려준다.
    func category(for modifier: ModifierKey) -> ActionCategory? {
        if convertModifier == modifier { return .convert }
        if toolModifier == modifier { return .tool }
        if actionModifier == modifier { return .action }
        return nil
    }

    /// 휠의 탭 판정 설정 (`DragModifierTapMonitor` 에 넘긴다). 한 번 탭 판정은 `releaseGrace` 만 쓴다.
    var tapConfig: TapConfig {
        TapConfig(releaseGrace: tapHoldLimit)
    }

    /// 휠을 띄우는 수정키들
    var wheelModifiers: Set<ModifierKey> {
        [convertModifier, toolModifier, actionModifier]
    }

    /// 쓸 ffmpeg: 경로를 적었으면 그 경로(앞뒤 공백 무시, 폴더 제외), 비었으면 기본 위치에서 찾은 것.
    /// 변환 백엔드(FFmpegBackend)·설정의 도구 표와 같은 판정(ToolLocator)을 쓴다.
    var ffmpegURL: URL? {
        ToolLocator.executable(named: ["ffmpeg"], override: ffmpegPath)
    }

    /// 변환기의 사용자 지정 경로 (ffmpeg 는 `ffmpegPath`). 빈 문자열이면 지정 안 함.
    func toolPath(for kind: ConverterKind) -> String {
        kind == .ffmpeg ? ffmpegPath : (toolPaths[kind.rawValue] ?? "")
    }

    func setToolPath(_ path: String, for kind: ConverterKind) {
        if kind == .ffmpeg {
            ffmpegPath = path
        } else {
            var paths = toolPaths
            paths[kind.rawValue] = path.isEmpty ? nil : path
            toolPaths = paths
        }
    }

    /// Core 의 적용 판정에 넘기는 도구 유무
    var toolAvailability: ToolAvailability {
        ToolAvailability(ffmpeg: ffmpegURL != nil)
    }
}
