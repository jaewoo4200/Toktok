import Foundation
import UniformTypeIdentifiers
import WebKit

/// WebKit 에 웹 페이지와 거기 딸린 파일을 건넨다.
///
/// `file:` 로 열지 않는 까닭: 인코딩을 적지 않은 페이지는 글자가 깨지고, 받은 페이지가 `<iframe>` 으로 이 Mac 의 문서를 끌어올 수 있다.
/// 여기서는 글을 읽어 UTF-8 로 넘기고, 페이지 폴더 밖에서는 그림·스타일시트·글꼴만 준다.
final class WebPageFiles: NSObject, WKURLSchemeHandler {
    /// 어디까지 읽게 할지
    enum Reach {
        /// 사용자의 웹 페이지: 옆에 둔 파일과 서버의 그림까지
        case page
        /// 받은 문서로 만든 페이지: 그 폴더 안만. 서버에는 묻지 않는다.
        case sealed
    }

    static let scheme = "toktok-page"

    private struct Reply: Sendable {
        let data: Data
        let type: String
        var isPage = false

        func headers(for reach: Reach) -> [String: String] {
            var policy: String?
            if reach == .sealed { policy = "default-src \(scheme): data: 'unsafe-inline'" }
            // 틀 안에 연 XML 은 XSLT 로 옆 파일을 읽어 서버로 보낼 수 있다: 출처가 없는 문서로 연다
            else if !isPage { policy = "sandbox" }
            return ["Content-Type": type, "Content-Security-Policy": policy].compactMapValues { $0 }
        }
    }

    private let folder: String
    private let reach: Reach
    private var active: Set<ObjectIdentifier> = []

    init(folder: URL, reach: Reach) throws {
        guard let path = Self.realPath(folder.path) else { throw DocumentFormatError.unreadable(folder.lastPathComponent) }
        self.folder = path.hasSuffix("/") ? path : path + "/"
        self.reach = reach
    }

    /// 파일을 여는 주소
    static func address(of file: URL) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "local"
        parts.path = file.path
        return parts.url
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let id = ObjectIdentifier(task)
        active.insert(id)
        guard let url = task.request.url else { return }
        let folder = folder, reach = reach
        Task { @MainActor in
            let reply = await Task.detached { Self.reply(to: url, folder: folder, reach: reach) }.value
            // 멈춘 요청에 답하면 WebKit 이 예외를 던진다
            guard active.remove(id) != nil else { return }
            // 빈 답을 주면 없는 페이지가 빈 PDF 가 된다
            guard let reply, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: reply.headers(for: reach)) else {
                return task.didFailWithError(URLError(.fileDoesNotExist))
            }
            task.didReceive(response)
            task.didReceive(reply.data)
            task.didFinish()
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        active.remove(ObjectIdentifier(task))
    }

    private nonisolated static func reply(to url: URL, folder: String, reach: Reach) -> Reply? {
        guard let path = realPath(url.path(percentEncoded: false)) else { return nil }
        let file = URL(fileURLWithPath: path)
        let type = UTType(filenameExtension: file.pathExtension)
        let isInside = path.hasPrefix(folder)
        if DocumentPDFRenderer.sourceKind(for: file) == .html {
            guard isInside, let text = try? DocumentPDFRenderer.readText(file) else { return nil }
            return Reply(data: Data((reach == .sealed ? withFallbackFont(text) : text).utf8), type: "text/html; charset=utf-8", isPage: true)
        }
        let isDecoration = [UTType.image, .font, .css].contains { type?.conforms(to: $0) == true }
        guard isInside || (reach == .page && isDecoration), let data = try? Data(contentsOf: file) else { return nil }
        return Reply(data: data, type: type?.preferredMIMEType ?? "application/octet-stream")
    }

    /// 빠른 보기는 문서의 글꼴 이름만 적는다. 이 Mac 에 없으면 한글이 명조로 나오므로 고딕을 뒤에 붙인다.
    nonisolated static func withFallbackFont(_ html: String) -> String {
        html.replacing(/font-family:(?:\s*"[^":<>;{}]*"|[^":<>;{}]+)(?=[;}])/) { "\($0.output), sans-serif" }
    }

    private nonisolated static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
