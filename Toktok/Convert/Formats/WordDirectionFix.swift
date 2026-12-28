import Foundation
import ToktokCore

/// LibreOffice 가 저장한 DOCX 를 AppKit 과 textutil 이 오른쪽에서 왼쪽으로 쓴 문서로 읽지 않게 한다 (Core 의 `WordDirectionMarkup`).
/// 원본은 두고 사본을 고친다. 그림을 꺼내기 전에 해야 어느 경로(그림 있음·없음·꺼내다 실패)로 가든 고친 것을 읽는다.
enum WordDirectionFix {
    /// 본문을 고친 사본을 `directory` 안에 만든다. 고칠 것이 없으면 nil.
    static func correctedCopy(of url: URL, in directory: URL) throws -> URL? {
        let zip = try ZipReader(url: url)
        let part = try OOXMLPackage.mainDocumentPath(in: zip) ?? "word/document.xml"
        guard let document = WordDirectionMarkup.removingDisabledBidi(from: try zip.data(for: part)) else { return nil }
        // 오류 문구에 나올 수 있으므로 파일 이름은 그대로 둔다
        let folder = directory.appending(path: "direction", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: url.lastPathComponent)
        try zip.archiveData(replacing: part, with: document).write(to: copy)
        return copy
    }
}

extension ConversionRequest {
    /// AppKit 이나 textutil 이 읽을 파일로 바꾼 요청. DOCX 가 아니거나 고칠 것이 없으면 그대로다.
    /// 고치다 실패해도 원래 파일을 읽는다 (방향 때문에 변환을 막지 않는다).
    func correctingWordDirection(in work: URL) async throws -> ConversionRequest {
        guard inputFormat == .docx else { return self }
        let input = input
        let copy = try await runDetached { () -> URL? in
            do {
                return try WordDirectionFix.correctedCopy(of: input, in: work)
            } catch {
                DebugLog.log("word direction not corrected in \(input.lastPathComponent): \(error.localizedDescription)")
                return nil
            }
        }
        guard let copy else { return self }
        var corrected = self
        corrected.input = copy
        return corrected
    }
}
