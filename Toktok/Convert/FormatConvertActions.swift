import Foundation
import ToktokCore

/// 변환 메뉴 (SPEC F-31). 레지스트리에는 이것 하나만 등록되고, 입력에 맞는 대상 형식들로 펼쳐진다:
/// 대상이 6개 이하면 "JPG로 변환" 같은 칸이 한 단으로, 넘으면 "이미지로 변환 ▸ JPG PNG …" 처럼 묶음 2단으로 (ConversionMenu.arrange).
@MainActor
final class ConvertMenuAction: ExpandingFileAction, ItemAction {
    let id = "convert.menu"
    let title = "변환"
    let symbol = "arrow.triangle.2.circlepath"
    let category: ActionCategory = .convert
    let shortcutHint: String? = nil
    let converters: ConverterRegistry
    let settings: DragWheelSettings?

    init(converters: ConverterRegistry, settings: DragWheelSettings? = nil) {
        self.converters = converters
        self.settings = settings
    }

    func canHandle(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, FileInspection.allExist(urls) else { return false }
        return !converters.options(for: FileDescriptor.descriptors(for: urls)).isEmpty
    }

    func expanded(for urls: [URL]) -> [any FileAction] {
        let options = converters.options(for: FileDescriptor.descriptors(for: urls))
        let byTarget = Dictionary(options.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        let make: (FileFormat) -> FormatConvertAction = { target in
            FormatConvertAction(target: target, note: byTarget[target]?.note, converters: self.converters, settings: self.settings)
        }
        return ConversionMenu.arrange(options.map(\.target)).map { entry -> any FileAction in
            switch entry {
            case .single(let target):
                return make(target)
            case .group(let group, let targets):
                return FileActionGroup(
                    id: "convert.group.\(group.rawValue)",
                    title: "\(group.title) 변환",
                    symbol: FormatConvertAction.symbol(for: targets.first ?? .pdf),
                    category: .convert,
                    members: targets.map(make)
                )
            }
        }
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        throw ActionError.failed("변환할 형식을 고르세요")
    }
}

/// 형식 변환 하나: 입력 → `target`. 경로(변환기 단계들)는 ConverterRegistry 의 계획기가 고르고, 실패하면 다른 변환기 조합으로 한 번 더 시도한다.
/// 결과는 원본 옆에 새 이름으로 (원본은 그대로). 결과가 여러 개면(PDF 여러 쪽 → 이미지, 시트마다 CSV) "이름 쪽"/"이름 CSV" 폴더에 담는다.
@MainActor
final class FormatConvertAction: ConversionAction {
    let target: FileFormat
    /// 품질 안내 ("텍스트만" 등). 제목 뒤에 붙는다.
    let note: String?
    let converters: ConverterRegistry

    init(target: FileFormat, note: String? = nil, converters: ConverterRegistry, settings: DragWheelSettings? = nil) {
        self.target = target
        self.note = note
        self.converters = converters
        super.init(
            id: "convert.to.\(target.rawValue)",
            title: "\(target.displayName)로 변환",
            symbol: Self.symbol(for: target),
            category: .convert,
            settings: settings
        )
    }

    override var title: String {
        guard let note else { return super.title }
        return "\(super.title) (\(note))"
    }

    static func symbol(for target: FileFormat) -> String {
        switch target.family {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .document: return "doc.text"
        case .presentation: return "rectangle.on.rectangle"
        case .spreadsheet: return "tablecells"
        case .subtitle: return "captions.bubble"
        case .video: return target == .gif ? "photo.stack" : "film"
        case .audio: return "waveform"
        case .archive: return "doc.zipper"
        case .folder, .other: return "arrow.triangle.2.circlepath"
        }
    }

    private func option(for descriptors: [FileDescriptor]) -> ConversionOption? {
        converters.options(for: descriptors).first { $0.target == target }
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        option(for: descriptors) != nil
    }

    override func blockingReason(for urls: [URL], descriptors: [FileDescriptor]) -> String? {
        guard let option = option(for: descriptors), !option.isAvailable else { return nil }
        return ConverterRegistry.missingMessage(option.missing)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        // 여러 파일 중 이미 대상 형식인 것은 건너뛴다
        guard let format = descriptor.format, format != target else { return [] }
        let routes = converters.planner.routes(from: format, to: target, limit: 3)
        guard !routes.isEmpty else {
            throw ActionError.failed("\(format.displayName) → \(target.displayName): \(blockingReason(for: [url], descriptors: [descriptor]) ?? "변환 경로가 없습니다")")
        }
        var firstError: Error?
        for route in routes {
            // 실패한 경로가 남긴 안내는 결과와 상관없다
            let notes = ConversionNotes()
            do {
                let produced = try await ConversionNotes.$current.withValue(notes) {
                    try await execute(route, input: url, descriptor: descriptor, progress: progress)
                }
                // 메뉴에는 첫 파일의 첫 경로에 대한 주의만 적혀 있다
                let undisclosed = route.notes.filter { note?.contains($0) != true }.map { "\(descriptor.baseName): \($0)" }
                for note in notes.all + undisclosed { ConversionNotes.add(note) }
                return produced
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                DebugLog.log("convert \(url.lastPathComponent) via \(route.converters.map(\.rawValue)) failed: \(error.localizedDescription)")
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? ActionError.failed("변환하지 못했습니다: \(url.lastPathComponent)")
    }

    /// 경로 하나를 차례로 실행한다. 중간 결과는 임시 폴더, 마지막 결과는 원본 폴더 안의 숨김 작업 폴더에 만든 뒤 최종 이름으로 옮긴다.
    private func execute(_ route: ConversionRoute, input: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let fm = FileManager.default
        let destination = OutputLocation.directory(for: input)
        let base = descriptor.baseName.isEmpty ? descriptor.name : descriptor.baseName
        let staging = StagedOutput(directory: destination, preferredName: base)
        try fm.createDirectory(at: staging.temporaryURL, withIntermediateDirectories: false)
        let work = try BackendSupport.makeWorkDirectory("convert")
        defer {
            try? fm.removeItem(at: work)
            staging.discard()
        }
        let report = fractionReporter(progress)
        let stepCount = Double(route.steps.count)
        var current = input
        var currentFormat = descriptor.format ?? route.steps[0].from
        var produced: [URL] = []
        for (index, step) in route.steps.enumerated() {
            try Task.checkCancellation()
            guard let backend = converters.backend(step.converter) else {
                throw ActionError.failed("\(step.converter.displayName) 변환기가 없습니다")
            }
            let isLast = index == route.steps.count - 1
            let directory = isLast ? staging.temporaryURL : work.appending(path: "step\(index)", directoryHint: .isDirectory)
            if !isLast { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
            let offset = Double(index)
            let request = ConversionRequest(
                input: current,
                inputFormat: currentFormat,
                target: step.to,
                output: directory.appending(path: "\(base).\(step.to.preferredExtension)"),
                multipleOutputDirectory: isLast ? directory : nil,
                baseName: base,
                quality: settings.jpegQuality,
                progress: { value in report((offset + min(max(value, 0), 1)) / stepCount) },
                rasterDPI: settings.pdfRasterDPI,
                keepsPictures: route.keepsPictures(after: index)
            )
            produced = try await backend.convert(request)
            guard let first = produced.first else {
                throw ActionError.failed("\(step.converter.displayName) 가 결과를 만들지 않았습니다")
            }
            current = first
            currentFormat = step.to
        }
        return try commit(produced, staging: staging, destination: destination, base: base, input: descriptor)
    }

    /// 결과 하나는 "이름.ext" 로, 여럿이면 작업 폴더째 "이름 쪽"/"이름 PNG" 폴더로 옮긴다 (겹치면 "이름 2").
    private func commit(_ produced: [URL], staging: StagedOutput, destination: URL, base: String, input: FileDescriptor) throws -> [URL] {
        if produced.count == 1, let only = produced.first {
            let name = only.lastPathComponent.hasPrefix(base) ? only.lastPathComponent : "\(base).\(target.preferredExtension)"
            return [try OutputLocation.moveWithoutOverwriting(only, into: destination, preferredName: name)]
        }
        let pagesToImages = [.pdf, .presentation].contains(input.family) && target.family == .image
        let folderName = pagesToImages ? "\(base) 쪽" : "\(base) \(target.displayName)"
        return [try OutputLocation.moveWithoutOverwriting(staging.temporaryURL, into: destination, preferredName: folderName)]
    }
}
