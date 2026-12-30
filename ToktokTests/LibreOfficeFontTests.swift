import CoreGraphics
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 화면 없이 뜬 LibreOffice 가 자기 묶음의 글꼴만 알아, 글자 정보는 있는데 눈에는 빈칸인 한글 PDF 를 만들던 문제.
/// 글자를 뽑아 보면 멀쩡하므로 그려진 모양과 들어간 글꼴 이름을 본다.
@Suite("LibreOffice 변환의 글꼴")
struct LibreOfficeFontTests: PictureDocumentTesting {
    private static let missing: Comment = "LibreOffice 가 없어 건너뜀 (brew install --cask libreoffice)"

    // MARK: - 재기

    /// PDF 첫 쪽에 들어간 글꼴 이름 ("ABCDEF+" 를 뗀 것)
    private func fontNames(in url: URL) throws -> Set<String> {
        let page = try #require(CGPDFDocument(url as CFURL)?.page(at: 1))
        var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(try #require(page.dictionary), "Resources", &resources)
        CGPDFDictionaryGetDictionary(try #require(resources), "Font", &fonts)
        final class Names { var all: Set<String> = [] }
        let names = Names()
        CGPDFDictionaryApplyBlock(try #require(fonts), { _, object, info in
            var font: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?
            guard CGPDFObjectGetValue(object, .dictionary, &font), let font, CGPDFDictionaryGetName(font, "BaseFont", &name), let name else { return true }
            let full = String(cString: name)
            Unmanaged<Names>.fromOpaque(info!).takeUnretainedValue().all.insert(full.split(separator: "+").last.map(String.init) ?? full)
            return true
        }, Unmanaged.passUnretained(names).toOpaque())
        return names.all
    }

    /// 첫 쪽에 그려진 어두운 점의 수
    private func ink(in url: URL) throws -> Int {
        let page = try #require(CGPDFDocument(url as CFURL)?.page(at: 1))
        let box = page.getBoxRect(.mediaBox)
        let width = Int(box.width), height = Int(box.height)
        var pixels = [UInt8](repeating: 255, count: width * height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ))
            context.drawPDFPage(page)
        }
        return pixels.count { $0 < 128 }
    }

    private func convert(_ url: URL, from format: FileFormat) async throws -> URL {
        let suite = TestSupport.makeDefaults("libreoffice-fonts")
        defer { suite.cleanup() }
        let output = url.deletingLastPathComponent().appending(path: "결과-\(UUID().uuidString).pdf")
        let request = ConversionRequest(
            input: url, inputFormat: format, target: .pdf, output: output, multipleOutputDirectory: nil,
            baseName: "문서", quality: 0.9, progress: { _ in }
        )
        _ = try await LibreOfficeBackend(settings: DragWheelSettings(defaults: suite.defaults)).convert(request)
        return output
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(directory)
    }

    // MARK: - 변환

    /// 이 Mac 에 없는 글꼴은 같은 계열의 한글 글꼴로 그린다
    @Test("Word 문서의 한글", .enabled(if: ConverterBackendTests.hasLibreOffice, missing), arguments: [
        ("맑은 고딕", ["AppleSDGothicNeo"]), ("함초롬돋움", ["AppleSDGothicNeo"]), ("바탕", ["NanumMyeongjo", "AppleMyungjo"]), ("없는 글꼴", ["AppleSDGothicNeo"]),
    ])
    func wordDocumentsShowHangul(font: String, expected: [String]) async throws {
        try await withFolder { directory in
            let names = "<w:rFonts w:ascii=\"\(font)\" w:eastAsia=\"\(font)\" w:hAnsi=\"\(font)\"/>"
            let url = try docx("<w:p><w:r><w:rPr>\(names)</w:rPr><w:t>가나다라마바사 아자차카타파하</w:t></w:r></w:p>", in: directory)
            let pdf = try await convert(url, from: .docx)
            let used = try fontNames(in: pdf)
            #expect(used.contains { name in expected.contains { name.hasPrefix($0) } }, "\(used)")
            #expect(try ink(in: pdf) > 200)
        }
    }

    @Test("표와 웹 페이지의 한글", .enabled(if: ConverterBackendTests.hasLibreOffice, missing), arguments: [
        (FileFormat.csv, "가나다라마바사,아자차카타파하\n"), (.html, "<html><head><meta charset=\"utf-8\"></head><body><p>가나다라마바사 아자차카타파하</p></body></html>"),
    ])
    func otherDocumentsShowHangul(format: FileFormat, text: String) async throws {
        try await withFolder { directory in
            let url = directory.appending(path: "문서.\(format.preferredExtension)")
            try Data(text.utf8).write(to: url)
            #expect(try ink(in: try await convert(url, from: format)) > 200)
        }
    }

    // MARK: - 설정 파일

    @Test func theSameFontsReuseTheConfiguration() async throws {
        try await withFolder { directory in
            let folder = directory.appending(path: "글꼴 & 캐시", directoryHint: .isDirectory)
            let files = ["/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/AppleSDGothicNeo.ttc"].map { URL(fileURLWithPath: $0) }
            let first = try LibreOfficeFonts.configuration(in: folder, fonts: files)
            let written = try FileManager.default.attributesOfItem(atPath: first.path)[.systemFileNumber] as? Int
            let second = try LibreOfficeFonts.configuration(in: folder, fonts: files.reversed())
            #expect(first == second)
            #expect(try FileManager.default.attributesOfItem(atPath: second.path)[.systemFileNumber] as? Int == written)
            _ = try XMLDocument(contentsOf: first)

            // 설정 없이 캐시만 남은 폴더도 다시 채운다
            try FileManager.default.removeItem(at: second)
            #expect(try LibreOfficeFonts.configuration(in: folder, fonts: files) == first)
            #expect(FileManager.default.fileExists(atPath: first.path))

            // 글꼴이 바뀌면 새로 만든다. 옛것은 다른 변환이 쓰고 있을 수 있어 한동안 둔다
            let changed = try LibreOfficeFonts.configuration(in: folder, fonts: [files[0]])
            #expect(changed != first)
            #expect(FileManager.default.fileExists(atPath: first.path))
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-7200)], ofItemAtPath: first.deletingLastPathComponent().path)
            let last = try LibreOfficeFonts.configuration(in: folder, fonts: [files[1]])
            #expect(!FileManager.default.fileExists(atPath: first.path))
            #expect([changed, last].allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        }
    }
}
