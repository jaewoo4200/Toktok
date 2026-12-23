import Foundation

/// EPUB → HTML 문서 하나. EPUB → HTML 변환에 쓴다.
///
/// 규칙
/// - META-INF/container.xml 의 rootfile(OPF, 없으면 ZIP 안 첫 .opf) → manifest + spine.
/// - spine 의 linear 항목(linear="no" 는 뺀다)을 순서대로, (X)HTML 의 <body> 내용을 이어 붙여 독립 HTML5 문서 하나로
///   (<meta charset="utf-8">, <title>, dc:language 가 있으면 <html lang>).
/// - <img>·<script>·<style>·<link> 등은 빼고 (HTMLFragmentSerializer 규칙), 안쪽 파일을 가리키는 <a href> 는 글자만 남긴다.
/// - href 는 OPF 위치 기준 상대 경로로 풀고 퍼센트 인코딩을 푼다. 없는 spine 항목과 읽을 수 없는 항목은 건너뛴다.
/// - 본문 항목이 META-INF/encryption.xml 에 암호화돼 있으면 `drmProtected`. 글자 있는 항목이 하나도 없으면 `noReadableContent`.
enum EPUBReader {
    struct Book: Sendable {
        var title: String?
        var author: String?
        var html: String
    }

    static func read(at url: URL) throws -> Book {
        try read(try ZipReader(url: url), fallbackTitle: url.deletingPathExtension().lastPathComponent)
    }

    static func read(_ zip: ZipReader, fallbackTitle: String) throws -> Book {
        guard let packagePath = try packageDocumentPath(in: zip) else { throw ContainerFormatError.notEPUB }
        let package = try ContainerXML.elements(in: try zip.data(for: packagePath), part: packagePath)

        func metadata(_ name: String) -> String? {
            package.first { $0.name == name && $0.ancestors.contains("metadata") }
                .map { HTMLFragmentSerializer.collapsedText($0.text) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
        let title = metadata("title")
        let author = metadata("creator")
        let language = metadata("language")

        var manifest: [String: (href: String, mediaType: String)] = [:]
        for item in package where item.name == "item" && item.parent == "manifest" {
            guard let id = item.attribute("id"), let href = item.attribute("href") else { continue }
            manifest[id] = (href, item.attribute("media-type") ?? "")
        }
        let spine = package
            .filter { $0.name == "itemref" && $0.parent == "spine" && $0.attribute("linear")?.lowercased() != "no" }
            .compactMap { $0.attribute("idref") }

        let encrypted = encryptedPaths(in: zip)
        let serializer = HTMLFragmentSerializer(style: .html, unwrapInternalLinks: true)
        var sections: [String] = []
        for idref in spine {
            guard let item = manifest[idref], isDocument(href: item.href, mediaType: item.mediaType) else { continue }
            let path = PackagePath.resolve(item.href, relativeTo: packagePath)
            if encrypted.contains(path.lowercased()) { throw ContainerFormatError.drmProtected }
            guard zip.contains(path), let data = try? zip.data(for: path),
                  let body = HTMLTree.body(ofDocument: data) else { continue }
            let children = body.children
            guard serializer.hasText(children) else { continue }
            sections.append(serializer.serialize(children).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard !sections.isEmpty else { throw ContainerFormatError.noReadableContent }

        let documentTitle = title ?? fallbackTitle
        let lang = language.map { " lang=\"\(ContainerXML.escapeAttribute($0))\"" } ?? ""
        var html = "<!DOCTYPE html>\n<html\(lang)>\n<head>\n<meta charset=\"utf-8\">\n"
        html += "<title>\(ContainerXML.escapeText(documentTitle))</title>\n</head>\n<body>\n"
        html += sections.joined(separator: "\n")
        html += "\n</body>\n</html>\n"
        return Book(title: title, author: author, html: html)
    }

    /// container.xml 의 OPF 경로 (OPF 형식을 먼저), 없으면 ZIP 안 첫 .opf
    static func packageDocumentPath(in zip: ZipReader) throws -> String? {
        if zip.contains("META-INF/container.xml") {
            let rootfiles = try ContainerXML.elements(in: try zip.data(for: "META-INF/container.xml"), part: "META-INF/container.xml")
                .filter { $0.name == "rootfile" }
            let preferred = rootfiles.first { $0.attribute("media-type") == "application/oebps-package+xml" } ?? rootfiles.first
            if let path = preferred?.attribute("full-path").map(PackagePath.normalize), zip.contains(path) {
                return path
            }
        }
        return zip.entries.first { !$0.isDirectory && $0.path.lowercased().hasSuffix(".opf") }?.path
    }

    private static func isDocument(href: String, mediaType: String) -> Bool {
        let type = mediaType.lowercased()
        if type == "application/xhtml+xml" || type == "text/html" { return true }
        let path = href.lowercased().split(separator: "#").first.map(String.init) ?? ""
        return type.isEmpty && (path.hasSuffix(".xhtml") || path.hasSuffix(".html") || path.hasSuffix(".htm"))
    }

    /// META-INF/encryption.xml 의 CipherReference 경로 (소문자, 컨테이너 뿌리 기준)
    private static func encryptedPaths(in zip: ZipReader) -> Set<String> {
        let path = "META-INF/encryption.xml"
        guard zip.contains(path), let data = try? zip.data(for: path),
              let elements = try? ContainerXML.elements(in: data, part: path) else { return [] }
        return Set(elements.filter { $0.name == "CipherReference" }.compactMap { element in
            element.attribute("URI").map { PackagePath.resolve($0, relativeTo: "").lowercased() }
        })
    }
}
