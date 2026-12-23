import Foundation
import ToktokCore

/// 문서·자막 도구 (SPEC F-32): "PDF로 만들기"(문서·슬라이드·표 → PDF, 변환 메뉴와 같은 경로), "자막 시간 옮기기…".
@MainActor
enum DocumentTools {
    static func makeAll(settings: DragWheelSettings? = nil, converters: ConverterRegistry? = nil) -> [ItemAction] {
        let converters = converters ?? .shared
        return [
            DocumentToPDFTool(converters: converters, settings: settings),
            SubtitleShiftTool(settings: settings),
        ]
    }
}

/// 문서·슬라이드·표 → PDF (도구 휠에도 두는 "문서 PDF 로"). 이미지·PDF 는 "PDF로 합치기" 가 맡으므로 뺀다.
@MainActor
final class DocumentToPDFTool: ConversionAction {
    let converters: ConverterRegistry
    private let converter: FormatConvertAction

    init(converters: ConverterRegistry, settings: DragWheelSettings? = nil) {
        self.converters = converters
        converter = FormatConvertAction(target: .pdf, converters: converters, settings: settings)
        super.init(id: "tool.document.pdf", title: "PDF로 만들기", symbol: "doc.richtext", category: .tool, settings: settings)
    }

    static let families: Set<MediaFamily> = [.document, .presentation, .spreadsheet]

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        descriptors.allSatisfy { Self.families.contains($0.family) } && converter.canHandle(urls, descriptors: descriptors)
    }

    override func blockingReason(for urls: [URL], descriptors: [FileDescriptor]) -> String? {
        converter.blockingReason(for: urls, descriptors: descriptors)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        try await converter.convert(url, descriptor: descriptor, progress: progress)
    }
}

/// 자막 시간 옮기기 (SRT/VTT): 시트로 초를 받아 모든 자막을 앞뒤로 민다 ("-1.5" 는 1.5초 앞당김). 결과 "이름 시간 조정.srt".
@MainActor
final class SubtitleShiftTool: ConversionAction {
    private static var lastText = "1.0"

    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.subtitle.shift", title: "자막 시간 옮기기…", symbol: "captions.bubble", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        !descriptors.isEmpty && descriptors.allSatisfy { $0.family == .subtitle }
    }

    /// 옮길 초를 묻고, 그 값을 붙잡은 처리 함수를 돌려준다
    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let values = try await ToolInputSheet.present(
            title: "자막 시간 옮기기",
            message: "늦게 나오는 자막은 음수로 당기고(예: -1.5), 빨리 나오면 양수로 미룹니다.",
            fields: [ToolField(id: "offset", label: "옮길 시간 (초)", kind: .number(placeholder: "예: -1.5 또는 2"), value: Self.lastText)],
            confirmTitle: "옮기기",
            validate: { values in Self.parseOffset(values["offset"] ?? "") == nil ? "숫자(초)를 입력하세요. 예: -1.5" : nil }
        )
        let text = values["offset"] ?? ""
        guard let offset = Self.parseOffset(text) else { throw ActionError.failed("숫자(초)를 입력하세요") }
        Self.lastText = text
        return { [self] url, descriptor, _ in try await shift(url, descriptor: descriptor, by: offset) }
    }

    /// "-1.5", "+2", "1,5", "-0:01.5" 를 초로
    nonisolated static func parseOffset(_ text: String) -> Double? {
        var trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        var sign = 1.0
        if trimmed.hasPrefix("-") || trimmed.hasPrefix("−") {
            sign = -1
            trimmed.removeFirst()
        } else if trimmed.hasPrefix("+") {
            trimmed.removeFirst()
        }
        guard let value = Double(trimmed) ?? Timecode.parse(trimmed), value.isFinite else { return nil }
        return sign * value
    }

    private func shift(_ url: URL, descriptor: FileDescriptor, by offset: Double) async throws -> [URL] {
        let format = descriptor.format
        let name = FileNaming.outputName(from: url.lastPathComponent, suffix: " 시간 조정", extension: descriptor.fileExtension)
        return [try await writeOutput(nextTo: url, name: name) { output in
            try await runDetached {
                let text = try BackendSupport.readText(url)
                let cues = format == .vtt ? Subtitles.parseVTT(text) : Subtitles.parseSRT(text)
                guard !cues.isEmpty else { throw ActionError.failed("자막을 읽지 못했습니다: \(url.lastPathComponent)") }
                let shifted = Subtitles.shifted(cues, by: offset)
                let result = format == .vtt ? Subtitles.serializeVTT(shifted) : Subtitles.serializeSRT(shifted)
                try BackendSupport.writeText(result, to: output)
            }
        }]
    }
}
