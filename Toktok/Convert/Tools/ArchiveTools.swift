import Foundation
import ToktokCore

/// 압축·풀기 도구 (SPEC F-32): "압축 ▸ ZIP · TAR.GZ", "풀기" (ZIP/TAR/TAR.GZ/GZ/RAR/7z).
@MainActor
enum ArchiveTools {
    static func makeAll(settings: DragWheelSettings? = nil, converters: ConverterRegistry? = nil) -> [ItemAction] {
        let converters = converters ?? .shared
        return [
            FileActionGroup(
                id: "tool.archive.compress", title: "압축", symbol: "doc.zipper", category: .tool,
                members: [ZipAction(settings: settings), TarGzipAction(settings: settings)]
            ),
            ExtractArchiveTool(settings: settings, converters: converters),
        ]
    }
}

/// TAR.GZ 로 압축: 하나면 "이름.tar.gz", 같은 폴더의 여러 항목이면 하나로 ("첫이름 외 N개.tar.gz"). macOS 확장 속성(._ 파일)은 넣지 않는다.
@MainActor
final class TarGzipAction: ConversionAction {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.archive.targz", title: "TAR.GZ로 압축", symbol: "shippingbox", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        ConversionRules.canZip(descriptors)
    }

    override func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        let descriptors = try begin(urls)
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        guard urls.count > 1, parents.count == 1 else {
            return try await super.perform(urls, progress: progress)
        }
        progress.begin(total: 1)
        progress.start(file: ConversionRules.archiveBaseName(for: descriptors))
        let output = try await pack(urls, name: ConversionRules.archiveBaseName(for: descriptors))
        progress.finishFile()
        return try finish(produced: [output], failures: [], total: urls.count)
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        [try await pack([url], name: ConversionRules.archiveBaseName(for: [descriptor]))]
    }

    private func pack(_ urls: [URL], name: String) async throws -> URL {
        let parent = urls[0].deletingLastPathComponent()
        // "-" 나 "@" 로 시작하는 이름이 옵션이나 "@압축 끼워 넣기"로 읽히지 않게 (저장 이름은 그대로)
        let names = ArchiveEngine.tarLiteralNames(urls.map(\.lastPathComponent))
        return try await writeOutput(nextTo: urls[0], name: name + ".tar.gz") { output in
            let result = try await Shell.run(
                ArchiveEngine.tar, ["--no-mac-metadata"] + ArchiveEngine.tarLiteralNameOptions + ["-czf", output.path, "-C", parent.path] + names
            )
            try Shell.check(result, tool: "tar")
        }
    }
}

/// 압축 풀기: ZIP·TAR·TAR.GZ·GZ·RAR·7z. 내장(ditto·bsdtar·gunzip)으로 먼저, 안 되면 unar 로 다시 시도한다.
/// Finder 처럼 맨 위 항목이 하나면 그 항목을 그대로 꺼내고, 여럿이면 압축 파일 이름의 폴더에 담는다 (이름이 겹치면 "이름 2").
@MainActor
final class ExtractArchiveTool: ConversionAction {
    let converters: ConverterRegistry
    static let extractable: Set<FileFormat> = [.zip, .tar, .tarGzip, .gzip, .rar, .sevenZip]

    init(settings: DragWheelSettings? = nil, converters: ConverterRegistry) {
        self.converters = converters
        super.init(id: "tool.archive.extract", title: "압축 풀기", symbol: "archivebox", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        !descriptors.isEmpty && descriptors.allSatisfy { $0.format.map(Self.extractable.contains) ?? false }
    }

    private var unar: UnarBackend? {
        converters.backend(.unar) as? UnarBackend
    }

    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        guard let format = descriptor.format else { throw ActionError.failed("압축 형식을 모릅니다: \(url.lastPathComponent)") }
        let directory = OutputLocation.directory(for: url)
        let base = descriptor.baseName
        let staging = StagedOutput(directory: directory, preferredName: base)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: staging.temporaryURL, withIntermediateDirectories: false)
            do {
                try await ArchiveEngine.extract(url, format: format, into: staging.temporaryURL, baseName: base)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // bsdtar 가 못 푸는 RAR·7z 는 unar 로 (있을 때만)
                guard let unar, unar.status().isAvailable, format != .gzip else { throw error }
                try? fm.removeItem(at: staging.temporaryURL)
                try fm.createDirectory(at: staging.temporaryURL, withIntermediateDirectories: false)
                try await unar.extract(url, into: staging.temporaryURL)
            }
            let entries = try ArchiveEngine.entries(of: staging.temporaryURL)
            guard !entries.isEmpty else { throw ActionError.failed("빈 압축 파일입니다: \(url.lastPathComponent)") }
            if entries.count == 1, let only = entries.first {
                let moved = try OutputLocation.moveWithoutOverwriting(only, into: directory, preferredName: only.lastPathComponent)
                staging.discard()
                return [moved]
            }
            return [try staging.commit()]
        } catch {
            staging.discard()
            throw error
        }
    }
}
