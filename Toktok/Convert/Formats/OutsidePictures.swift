import Foundation
import ToktokCore

/// 문서가 가리키는 문서 밖 그림의 수 (Core 의 `LinkedPictures`). LibreOffice 로 바꾸면 빠지므로 사용자에게 알린다 (`LibreOfficeSandbox`).
/// LibreOffice 는 확장자가 아니라 내용을 보고 문서를 열므로 여기서도 내용으로 가린다.
enum OutsidePictures {
    private enum Content {
        case rtf, package, legacyOffice, other

        init(_ data: Data) {
            if data.starts(with: Data("{\\rtf".utf8)) {
                self = .rtf
            } else if data.starts(with: [0x50, 0x4B]) {
                self = .package
            } else if data.starts(with: [0xD0, 0xCF, 0x11, 0xE0]) {
                self = .legacyOffice
            } else {
                self = .other
            }
        }
    }

    /// 폴더인 문서(.pages 등)와 읽을 수 없는 파일은 0: 읽지 못하는 까닭은 LibreOffice 가 알린다
    static func count(in url: URL) -> Int {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return 0 }
        switch Content(data) {
        case .rtf: return LinkedPictures.count(inRTF: data)
        case .package: return countInPackage(data, name: url.lastPathComponent)
        case .legacyOffice: return LinkedPictures.count(inLegacyWord: data)
        case .other: return 0
        }
    }

    /// 이름만 웹 페이지인 다른 문서가 아닌지
    static func isWebPage(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), case .other = Content(data) else { return false }
        return true
    }

    static func note(missing: Int) -> String? {
        missing > 0 ? "그림 \(missing)개는 넣지 않았습니다 (문서 밖 그림)" : nil
    }

    /// DOCX 의 본문·머리글·각주와, 거기 끼운 문서 조각(`w:altChunk`)에서 센다
    private static func countInPackage(_ data: Data, name: String) -> Int {
        do {
            let zip = try ZipReader(data: data)
            return try zip.entries.map(\.path).filter { $0.hasPrefix("word/") && $0.hasSuffix(".xml") }.reduce(0) { count, part in
                let outside = try OOXMLPackage.outsidePictureIDs(for: part, in: zip)
                let pictures = outside.isEmpty ? 0 : LinkedPictures.count(inWordPart: try zip.data(for: part), outside: outside)
                let chunks = try OOXMLPackage.readRelationships(for: part, in: zip).values.filter { $0.type.hasSuffix("/aFChunk") && zip.contains($0.target) }
                return try chunks.reduce(count + pictures) { $0 + countInChunk(try zip.data(for: $1.target)) }
            }
        } catch {
            DebugLog.log("outside pictures not counted (\(name)): \(error.localizedDescription)")
            return 0
        }
    }

    private static func countInChunk(_ data: Data) -> Int {
        switch Content(data) {
        case .rtf: return LinkedPictures.count(inRTF: data)
        case .other: return LinkedPictures.count(inHTML: data)
        case .package, .legacyOffice: return 0
        }
    }
}
