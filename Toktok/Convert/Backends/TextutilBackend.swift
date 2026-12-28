import Foundation
import ToktokCore

/// macOS textutil 백엔드 (내장): TXT/RTF/RTFD/HTML/DOC/DOCX/ODT/웹 아카이브 사이 변환.
///
/// textutil 은 문서 속 그림을 흔적 없이 버린다. DOCX·ODT·RTF·RTFD·웹 아카이브에 그림이 있으면 그 자리에 표식을 끼운 문서를 대신 바꾸고,
/// 결과의 표식을 그림으로 바꾼다 (`DocumentPictures`). 그러다 실패하면 원래 문서를 그림 없이 바꾸고 알린다.
/// LibreOffice 가 저장한 DOCX 는 문단 방향을 잘못 읽으므로 그보다 먼저 고친 사본을 만든다 (`WordDirectionFix`).
@MainActor
final class TextutilBackend: ConverterBackend {
    let kind = ConverterKind.textutil

    func status() -> ConverterStatus {
        FileManager.default.isExecutableFile(atPath: ExternalTools.textutil.path) ? .builtin("/usr/bin/textutil") : .missing()
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let work = try BackendSupport.makeWorkDirectory("textutil")
        defer { BackendSupport.removeWorkDirectory(work) }
        let request = try await request.correctingWordDirection(in: work)
        // 텍스트에 그림이 없는 것은 당연하므로 알리지 않는다
        let pictures = request.target == .txt ? nil : try await Self.pictures(in: request)
        let note = try await convert(request, pictures: pictures, work: work)
        // 여러 단계를 거치면 `input` 은 사용자가 모르는 중간 파일이다
        if let note { ConversionNotes.add("\(request.baseName): \(note)") }
        request.progress(1)
        return try BackendSupport.requireOutput(request.output, tool: "textutil")
    }

    /// 빠진 그림에 대한 안내를 돌려준다
    private func convert(_ request: ConversionRequest, pictures: DocumentPictures.Preparation?, work: URL) async throws -> String? {
        guard case .ready(let prepared) = pictures, let target = PictureInsertion.Target(request.target) else {
            try await convertText(request, work: work)
            guard request.target != .txt else { return nil }
            if case .ready(let prepared) = pictures { return Self.textOnlyNote(prepared.pictures.count) }
            let input = request.input
            switch request.inputFormat {
            case .doc: return try await runDetached { DocumentPictures.noteForLegacyWord(input) }
            case .html: return try await runDetached { DocumentPictures.noteForWebPage(input) }
            default: return pictures?.noteWhenUnused
            }
        }
        do {
            let output = request.output, keepsPictures = request.keepsPictures
            // 첨부에서 만든 문서는 이미 목표 형식이다
            let isConverted = prepared.fileExtension == target.rawValue
            let input = isConverted ? output : work.appending(path: "pictures.\(prepared.fileExtension)")
            try await runDetached { try prepared.data.write(to: input) }
            if !isConverted { try await run(input, request: request) }
            // 뒤따르는 단계가 그림을 옮기지 못하면 표식만 지운다
            let missing = try await runDetached { try DocumentPictures.insert(prepared, into: output, as: target, keepsPictures: keepsPictures) }
            return keepsPictures ? DocumentPictures.note(missing: missing) : Self.textOnlyNote(missing)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            DebugLog.log("textutil: pictures skipped in \(request.input.lastPathComponent): \(error.localizedDescription)")
            try await convertText(request, work: work)
            return DocumentPictures.Preparation.failed.noteWhenUnused
        }
    }

    private static func textOnlyNote(_ count: Int) -> String { "그림 \(count)개는 넣지 못했습니다 (이 변환은 글만 옮깁니다)" }

    /// 문서 속 그림. 그림이 없거나 그림을 꺼낼 수 없는 형식이면 nil.
    private static func pictures(in request: ConversionRequest) async throws -> DocumentPictures.Preparation? {
        let input = request.input
        switch request.inputFormat {
        case .docx: return try await runDetached { DocumentPictures.prepare(input, kind: .docx) }
        case .odt: return try await runDetached { DocumentPictures.prepare(input, kind: .odt) }
        case .rtf: return try await runDetached { DocumentPictures.prepare(input, kind: .rtf) }
        case .rtfd, .webarchive: return try await attachedPictures(in: request)
        default: return nil
        }
    }

    private static func attachedPictures(in request: ConversionRequest) async throws -> DocumentPictures.Preparation? {
        let input = request.input
        do {
            // 그림을 넣지 못하는 형식이면 그림 수만 알면 된다
            let target = PictureInsertion.Target(request.target) ?? .rtf
            let attached: DocumentPictures.AttachedPictures?
            if request.inputFormat == .rtfd {
                attached = try await runDetached { try DocumentPictures.readAttachments(input, type: .rtfd, writingAs: target) }
            } else {
                // 웹 아카이브는 WebKit 을 거치므로 메인 스레드에서만 읽는다. 나머지는 메인 밖에서 한다.
                let archive = try await runDetached { try WebArchiveContents(input) }
                attached = try DocumentPictures.readAttachments(input, type: .webArchive, archive: archive, writingAs: target)
            }
            guard let attached else { return nil }
            return .ready(try await runDetached { attached.prepared() })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            DebugLog.log("textutil: attachments not read in \(input.lastPathComponent): \(error.localizedDescription)")
            return .failed
        }
    }

    /// 원래 문서를 그대로 바꾼다
    private func convertText(_ request: ConversionRequest, work: URL) async throws {
        var input = request.input
        // textutil 은 BOM 없는 UTF-8 을 잘못 읽을 때가 있다: 인코딩을 알려 주고, UTF-8 이 아니면 UTF-8 사본을 만든다
        if request.inputFormat == .txt, (try? String(contentsOf: input, encoding: .utf8)) == nil {
            let source = input, copy = work.appending(path: "\(request.baseName).txt")
            try await runDetached { try BackendSupport.writeText(try BackendSupport.readText(source), to: copy) }
            input = copy
        }
        try await run(input, request: request, options: request.inputFormat == .txt ? ["-inputencoding", "UTF-8"] : [])
    }

    private func run(_ input: URL, request: ConversionRequest, options: [String] = []) async throws {
        let encoding = [.txt, .html].contains(request.target) ? ["-encoding", "UTF-8"] : []
        let args = ["-convert", request.target.preferredExtension] + options + encoding + ["-output", request.output.path, input.path]
        try Shell.check(try await Shell.run(ExternalTools.textutil, args), tool: "textutil")
    }
}
