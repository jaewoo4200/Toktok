import Foundation
import ToktokCore

/// ZIP 으로 압축 (F-32). 하나면 ditto(Finder 의 "압축"과 같은 방식), 같은 폴더의 여러 항목이면 zip 으로 하나의 ZIP.
/// 여러 항목이 서로 다른 폴더에 있으면 하나씩 따로 압축한다.
@MainActor
final class ZipAction: ConversionAction {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "tool.archive.zip", title: "ZIP으로 압축", symbol: "doc.zipper", category: .tool, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        ConversionRules.canZip(descriptors)
    }

    override func perform(_ urls: [URL], progress: ConversionProgress) async throws -> [URL] {
        let descriptors = try begin(urls)
        let parents = Set(urls.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        guard urls.count > 1, parents.count == 1 else {
            // 하나뿐이거나 폴더가 제각각이면 하나씩 (convert)
            return try await super.perform(urls, progress: progress)
        }
        progress.begin(total: 1)
        progress.start(file: ConversionRules.archiveBaseName(for: descriptors))
        let parent = urls[0].deletingLastPathComponent()
        // "-" 로 시작하는 이름이 옵션으로 읽히지 않게 "./" 를 붙인다 (zip 이 저장할 때 떼어 낸다)
        let names = urls.map { "./" + $0.lastPathComponent }
        let name = ConversionRules.archiveBaseName(for: descriptors) + ".zip"
        let output = try await writeOutput(nextTo: urls[0], name: name) { output in
            let result = try await Shell.run(
                ExternalTools.zip,
                ["-r", "-y", "-q", output.path] + names + ["-x", "*.DS_Store"],
                currentDirectory: parent
            )
            try Shell.check(result, tool: "zip")
        }
        progress.finishFile()
        return try finish(produced: [output], failures: [], total: urls.count)
    }

    /// 항목 하나: ditto -c -k --sequesterRsrc --keepParent
    override func convert(_ url: URL, descriptor: FileDescriptor, progress: ConversionProgress) async throws -> [URL] {
        let name = ConversionRules.archiveBaseName(for: [descriptor]) + ".zip"
        return [try await writeOutput(nextTo: url, name: name) { output in
            let result = try await Shell.run(
                ExternalTools.ditto,
                ["-c", "-k", "--sequesterRsrc", "--keepParent", url.path, output.path]
            )
            try Shell.check(result, tool: "ditto")
        }]
    }
}
