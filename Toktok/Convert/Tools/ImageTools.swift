import Foundation
import ToktokCore
import UniformTypeIdentifiers

/// 이미지 도구 (SPEC F-32): 압축·크기 줄이기·자르기·회전 (2단 메뉴), 배경 제거, 메타데이터 지우기.
///
/// 공통 규칙:
/// - 모든 입력이 이미지일 때만 보인다. 여러 개면 파일마다 따로 처리하고, 실패한 파일만 빼고 나머지는 끝낸다.
/// - 결과는 원본 옆에 새 이름으로 ("이름 회전.jpg", 겹치면 "이름 회전 2.jpg"). 원본은 건드리지 않는다 (F-31).
/// - 결과 형식은 원본 형식을 ImageIO 가 쓸 수 있으면 그대로, 아니면 알파가 있으면 PNG, 없으면 JPG (압축·배경 제거 제외).
/// - 손실 형식으로 다시 쓸 때 품질은 설정의 JPEG 품질 ("품질 지정…" 은 시트에서 고른 값).
/// - 시트로 값을 받는 항목은 실행 전에 한 번 묻고 모든 파일에 같이 쓴다. 취소하면 아무것도 만들지 않는다.
@MainActor
enum ImageTools {
    /// "크기 줄이기" 의 긴 변 프리셋 (픽셀)
    static let resizePresets = [3840, 1920, 1280, 800]

    /// 휠·액션 목록에 올릴 이미지 도구 (표시 순서)
    static func makeAll(settings: DragWheelSettings? = nil) -> [ItemAction] {
        [
            FileActionGroup(
                id: "tool.image.compress", title: "압축", symbol: "arrow.down.circle", category: .tool,
                members: [ImageCompressTool(custom: false, settings: settings), ImageCompressTool(custom: true, settings: settings)]
            ),
            FileActionGroup(
                id: "tool.image.resize", title: "크기 줄이기", symbol: "arrow.down.right.and.arrow.up.left", category: .tool,
                members: resizePresets.map { ImageResizeTool(longEdge: $0, settings: settings) } + [ImageResizeTool(longEdge: nil, settings: settings)]
            ),
            FileActionGroup(
                id: "tool.image.crop", title: "자르기", symbol: "crop", category: .tool,
                members: AspectRatio.presets.map { ImageCropTool(ratio: $0, settings: settings) } + [ImageCropTool(ratio: nil, settings: settings)]
            ),
            FileActionGroup(
                id: "tool.image.rotate", title: "회전", symbol: "rotate.right", category: .tool,
                members: ImageTurn.allCases.map { ImageRotateTool(turn: $0, settings: settings) }
            ),
            ImageRemoveBackgroundTool(settings: settings),
            ImageStripMetadataTool(settings: settings),
            ImageReadQRCodeTool(settings: settings),
        ]
    }

    /// 시트 설명에 쓰는 입력 이름: 하나면 파일 이름, 여럿이면 "이미지 3개"
    static func subject(_ urls: [URL]) -> String {
        urls.count == 1 ? urls[0].lastPathComponent : "이미지 \(urls.count)개"
    }
}

/// 이미지 도구의 바탕: 모든 입력이 이미지일 때 적용된다 (SVG 는 NSImage 로 그려서 처리).
@MainActor
class BaseImageTool: ConversionAction {
    init(id: String, title: String, symbol: String, settings: DragWheelSettings?) {
        super.init(id: id, title: title, symbol: symbol, category: .tool, settings: settings)
    }

    /// SVG 도 받는지
    var acceptsSVG: Bool { true }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        !descriptors.isEmpty && descriptors.allSatisfy { $0.family == .image && (acceptsSVG || $0.format != .svg) }
    }

    /// 형식을 정한 뒤 원본 옆에 "이름<접미사>.<확장자>" 로 쓴다. `plan` 은 (형식, 확장자) 를, `write` 는 실제 파일을 만든다 (둘 다 메인 액터 밖).
    func produce(
        _ url: URL,
        suffix: String,
        plan: @escaping @Sendable (ImageToolEngine.Input) throws -> (type: UTType, fileExtension: String),
        write: @escaping @Sendable (ImageToolEngine.Input, URL, UTType) throws -> Void
    ) async throws -> [URL] {
        let format = try await runDetached { try plan(try ImageToolEngine.open(url)) }
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: suffix, extension: format.fileExtension)
        let type = format.type
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached { try write(try ImageToolEngine.open(url), output, type) }
        }]
    }
}

// MARK: - 압축

/// JPEG 압축 (설정 품질) 또는 "품질 지정…" (시트: 품질 10–100, JPG/HEIC). 결과는 "이름 압축.jpg|heic".
/// 알파는 JPG 일 때 흰 바탕으로 채운다. 결과가 원본보다 커도 그대로 돌려준다.
@MainActor
final class ImageCompressTool: BaseImageTool {
    let isCustom: Bool
    /// 이번 실행의 형식·품질 (prepare 에서 정해 처리 함수가 붙잡는다)
    typealias Choice = (type: UTType, fileExtension: String, quality: Double)
    /// 지난번 시트 값 (앱이 떠 있는 동안 기억)
    private static var lastQuality: Int?
    private static var lastFormat = "jpg"

    init(custom: Bool, settings: DragWheelSettings? = nil) {
        isCustom = custom
        super.init(
            id: custom ? "tool.image.compress.custom" : "tool.image.compress.jpeg",
            title: custom ? "품질 지정…" : "JPEG",
            symbol: custom ? "slider.horizontal.3" : "arrow.down.circle",
            settings: settings
        )
    }

    override var title: String {
        isCustom ? "품질 지정…" : "JPEG \(Self.percent(settings.jpegQuality))%"
    }

    static func percent(_ quality: Double) -> Int { Int((quality * 100).rounded()) }

    /// "85", "85%" → 85. 10…100 밖이거나 숫자가 아니면 nil.
    static func parseQuality(_ text: String) -> Int? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("%") { trimmed.removeLast() }
        guard let value = Int(trimmed.trimmingCharacters(in: .whitespaces)), (10...100).contains(value) else { return nil }
        return value
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let chosen = try await choose(for: urls)
        return { [self] url, _, _ in try await compress(url, chosen) }
    }

    private func choose(for urls: [URL]) async throws -> Choice {
        guard isCustom else { return (.jpeg, "jpg", settings.jpegQuality) }
        var fields = [ToolField(
            id: "quality", label: "품질 (%)", kind: .number(placeholder: "10–100"),
            value: String(Self.lastQuality ?? Self.percent(settings.jpegQuality)),
            help: "작을수록 파일이 작아지고 화질이 낮아집니다."
        )]
        let heic = ImageEngine.canWrite(.heic)
        if heic {
            fields.append(ToolField(id: "format", label: "형식", kind: .choice([("JPG", "jpg"), ("HEIC", "heic")]), value: Self.lastFormat))
        }
        let values = try await ToolInputSheet.present(
            title: "이미지 압축",
            message: "\(ImageTools.subject(urls))을(를) 새 파일로 압축합니다.",
            fields: fields,
            confirmTitle: "압축",
            validate: { Self.parseQuality($0["quality"] ?? "") == nil ? "품질은 10에서 100 사이의 숫자로 입력하세요" : nil }
        )
        guard let quality = Self.parseQuality(values["quality"] ?? "") else { throw CancellationError() }
        let useHEIC = heic && values["format"] == "heic"
        Self.lastQuality = quality
        Self.lastFormat = useHEIC ? "heic" : "jpg"
        return useHEIC ? (.heic, "heic", Double(quality) / 100) : (.jpeg, "jpg", Double(quality) / 100)
    }

    private func compress(_ url: URL, _ chosen: Choice) async throws -> [URL] {
        let quality = chosen.quality
        let format = (type: chosen.type, fileExtension: chosen.fileExtension)
        return try await produce(url, suffix: " 압축", plan: { _ in format }) { input, output, type in
            try ImageToolEngine.write(input, to: output, type: type, quality: quality)
        }
    }
}

// MARK: - 크기 줄이기

/// 긴 변 기준 크기 줄이기: 프리셋(3840/1920/1280/800) 또는 "크기 지정…" (시트: "1600", "1600px", "50%").
/// 늘리지는 않는다 (이미 작은 파일은 "이미 …px 이하" 로 그 파일만 실패). 이름은 "이름 1920.ext" / "이름 50%.ext".
@MainActor
final class ImageResizeTool: BaseImageTool {
    /// nil 이면 실행 때 묻는다
    let longEdge: Int?
    private static var lastText = "1600"

    init(longEdge: Int?, settings: DragWheelSettings? = nil) {
        self.longEdge = longEdge
        super.init(
            id: longEdge.map { "tool.image.resize.\($0)" } ?? "tool.image.resize.custom",
            title: longEdge.map { "\($0)px" } ?? "크기 지정…",
            symbol: longEdge == nil ? "slider.horizontal.3" : "arrow.down.right.and.arrow.up.left",
            settings: settings
        )
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let request = try await choose(for: urls)
        return { [self] url, _, _ in try await resize(url, request) }
    }

    private func choose(for urls: [URL]) async throws -> ImageResizeRequest {
        if let longEdge { return .longEdge(longEdge) }
        let values = try await ToolInputSheet.present(
            title: "크기 줄이기",
            message: "\(ImageTools.subject(urls))의 긴 변을 줄입니다. 이미 그보다 작은 이미지는 그대로 둡니다.",
            fields: [ToolField(
                id: "size", label: "긴 변", kind: .text(placeholder: "1600, 1600px, 50%"), value: Self.lastText,
                help: "픽셀 수(16 이상) 또는 비율(1–99%)"
            )],
            confirmTitle: "줄이기",
            validate: { ImageResizeRequest.parse($0["size"] ?? "") == nil ? "1600, 1600px, 50% 처럼 입력하세요" : nil }
        )
        guard let request = ImageResizeRequest.parse(values["size"] ?? "") else { throw CancellationError() }
        Self.lastText = values["size"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? Self.lastText
        return request
    }

    private func resize(_ url: URL, _ request: ImageResizeRequest) async throws -> [URL] {
        let quality = settings.jpegQuality
        return try await produce(url, suffix: request.suffix, plan: { input in
            guard request.target(forLongEdge: input.longEdge) < input.longEdge else {
                throw ActionError.failed(request.alreadySmallMessage)
            }
            return ImageToolEngine.outputFormat(for: input, sourceURL: url)
        }) { input, output, type in
            let target = request.target(forLongEdge: input.longEdge)
            try ImageToolEngine.write(input, to: output, type: type, quality: quality, maxPixelSize: target)
        }
    }
}

// MARK: - 자르기

/// 가운데 맞춰 비율 자르기: 프리셋(AspectRatio.presets) 또는 "비율 지정…" (시트: "16:9", "1920x1080", "2.39").
/// 방향을 반영해 바로 세운 이미지를 자른다. 이미 그 비율이면 그 파일만 실패. 이름은 "이름 16x9.ext" (콜론은 이름에 쓰지 않는다).
@MainActor
final class ImageCropTool: BaseImageTool {
    /// nil 이면 실행 때 묻는다
    let ratio: AspectRatio?
    private static var lastText = "16:9"

    init(ratio: AspectRatio?, settings: DragWheelSettings? = nil) {
        self.ratio = ratio
        let symbol: String
        switch ratio {
        case nil: symbol = "aspectratio"
        case let ratio? where ratio.width == ratio.height: symbol = "square"
        case let ratio? where ratio.width > ratio.height: symbol = "rectangle"
        default: symbol = "rectangle.portrait"
        }
        super.init(
            id: ratio.map { "tool.image.crop.\($0.width)x\($0.height)" } ?? "tool.image.crop.custom",
            title: ratio?.label ?? "비율 지정…",
            symbol: symbol,
            settings: settings
        )
    }

    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let ratio = try await choose(for: urls)
        return { [self] url, _, _ in try await crop(url, ratio) }
    }

    private func choose(for urls: [URL]) async throws -> AspectRatio {
        if let ratio { return ratio }
        let values = try await ToolInputSheet.present(
            title: "비율로 자르기",
            message: "\(ImageTools.subject(urls))을(를) 가운데 맞춰 자릅니다.",
            fields: [ToolField(
                id: "ratio", label: "가로:세로", kind: .text(placeholder: "16:9"), value: Self.lastText,
                help: "16:9, 3:2, 1920x1080, 2.39 처럼 입력합니다."
            )],
            confirmTitle: "자르기",
            validate: { AspectRatio.parse($0["ratio"] ?? "") == nil ? "16:9 처럼 가로:세로 비율을 입력하세요" : nil }
        )
        guard let ratio = AspectRatio.parse(values["ratio"] ?? "") else { throw CancellationError() }
        Self.lastText = values["ratio"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? Self.lastText
        return ratio
    }

    private func crop(_ url: URL, _ ratio: AspectRatio) async throws -> [URL] {
        let quality = settings.jpegQuality
        return try await produce(url, suffix: " \(ratio.width)x\(ratio.height)", plan: { input in
            guard ImageToolEngine.cropRect(width: input.width, height: input.height, ratio: ratio) != nil else {
                throw ActionError.failed("이미 \(ratio.label) 비율입니다")
            }
            return ImageToolEngine.outputFormat(for: input, sourceURL: url)
        }) { input, output, type in
            // 사각형은 실제로 바로 세운 프레임 크기로 잰다
            try ImageToolEngine.write(input, to: output, type: type, quality: quality) { image in
                guard let rect = ImageToolEngine.cropRect(width: image.width, height: image.height, ratio: ratio) else {
                    throw ActionError.failed("이미 \(ratio.label) 비율입니다")
                }
                return try ImageToolEngine.cropped(image, to: rect)
            }
        }
    }
}

// MARK: - 회전

extension ImageTurn {
    var title: String {
        switch self {
        case .left: return "왼쪽 90°"
        case .right: return "오른쪽 90°"
        case .half: return "180°"
        case .flipHorizontal: return "좌우 뒤집기"
        case .flipVertical: return "상하 뒤집기"
        }
    }

    var symbol: String {
        switch self {
        case .left: return "rotate.left"
        case .right: return "rotate.right"
        case .half: return "arrow.trianglehead.2.clockwise.rotate.90"
        case .flipHorizontal: return "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .flipVertical: return "arrow.up.and.down.righttriangle.up.righttriangle.down"
        }
    }
}

/// 90° 회전·뒤집기. 기존 EXIF 방향을 먼저 반영한 뒤 돌리므로 결과는 보이는 그대로 돌아간 픽셀이고 방향 태그는 1 (나머지 메타데이터는 그대로).
/// 이름은 "이름 회전.ext" / "이름 뒤집음.ext".
@MainActor
final class ImageRotateTool: BaseImageTool {
    let turn: ImageTurn

    init(turn: ImageTurn, settings: DragWheelSettings? = nil) {
        self.turn = turn
        super.init(id: "tool.image.rotate.\(turn.rawValue)", title: turn.title, symbol: turn.symbol, settings: settings)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let quality = settings.jpegQuality
        let turn = turn
        return try await produce(url, suffix: turn.isFlip ? " 뒤집음" : " 회전", plan: { input in
            ImageToolEngine.outputFormat(for: input, sourceURL: url)
        }) { input, output, type in
            try ImageToolEngine.write(input, to: output, type: type, quality: quality) { image in
                try ImageToolEngine.turned(image, turn)
            }
        }
    }
}

// MARK: - 배경 제거

/// 배경 제거: Vision 전경 마스크(찾은 대상 모두)로 배경을 투명하게 한 "이름 배경 제거.png".
/// 대상을 찾지 못하면 "배경과 구분되는 대상을 찾지 못했습니다". Vision 이 실행되지 않는 환경이면 그 오류를 그대로 보여 준다.
@MainActor
final class ImageRemoveBackgroundTool: BaseImageTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.image.removeBackground", title: "배경 제거", symbol: "person.and.background.dotted", settings: settings)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        try await produce(url, suffix: " 배경 제거", plan: { _ in (.png, "png") }) { input, output, _ in
            try ImageToolEngine.removeBackground(input, to: output)
        }
    }
}

// MARK: - 메타데이터 지우기

/// 메타데이터 지우기: EXIF·GPS·IPTC·XMP·제조사 정보를 뺀 "이름 메타데이터 없음.ext".
/// JPEG 은 다시 압축하지 않고 방향 태그 하나만 남긴다. 그 밖의 형식은 방향을 반영한 픽셀을 속성 없이 다시 쓴다.
/// SVG 는 받지 않는다 (래스터로 바꾸는 것은 "지우기" 가 아니다).
@MainActor
final class ImageStripMetadataTool: BaseImageTool {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.image.stripMetadata", title: "메타데이터 지우기", symbol: "eye.slash", settings: settings)
    }

    override var acceptsSVG: Bool { false }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let quality = settings.jpegQuality
        return try await produce(url, suffix: " 메타데이터 없음", plan: { input in
            ImageToolEngine.outputFormat(for: input, sourceURL: url)
        }) { input, output, type in
            try ImageToolEngine.stripMetadata(input, to: output, type: type, quality: quality)
        }
    }
}
