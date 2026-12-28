import AppKit
import Foundation

/// 웹 아카이브에 든 자원들. 아카이브 밖의 것(이 Mac 의 파일, 원격 그림)이 변환 결과에 실리지 않게 하는 데 쓴다.
struct WebArchiveContents: Sendable {
    private let addresses: Set<String>
    private let resources: Set<Data>

    init(_ url: URL) throws {
        let list = try PropertyListSerialization.propertyList(from: Data(contentsOf: url, options: .mappedIfSafe), format: nil)
        guard let archive = list as? [String: Any] else { throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url]) }
        let found = Self.resources(in: archive)
        addresses = Set(found.compactMap { $0["WebResourceURL"] as? String }.map(Self.normalized))
        resources = Set(found.compactMap { $0["WebResourceData"] as? Data })
    }

    func contains(_ address: URL) -> Bool { addresses.contains(Self.normalized(address.absoluteString)) }

    func contains(_ data: Data) -> Bool { resources.contains(data) }

    /// 아카이브에는 `[1]`, `|`, 짝 없는 `%` 가 그대로 적히지만 요청의 주소에는 퍼센트로 적힌다. 이미 퍼센트로 적힌 것은 그대로 둔다.
    private static func normalized(_ address: String) -> String {
        let escaped = address.replacing(#/%(?![0-9A-Fa-f]{2})/#, with: "%25")
        return standardized(escaped.addingPercentEncoding(withAllowedCharacters: plainCharacters) ?? escaped)
    }

    /// 요청의 주소는 이름의 대소문자, 기본 포트, `..`, 한글 도메인이 표준 꼴로 바뀌어 온다
    private static func standardized(_ address: String) -> String {
        guard let url = URL(string: address), let host = url.host(percentEncoded: false), !host.isEmpty,
              var parts = URLComponents(url: url.standardized, resolvingAgainstBaseURL: false) else { return address }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = host.lowercased()
        if let scheme = parts.scheme, parts.port == defaultPorts[scheme] { parts.port = nil }
        if parts.path.isEmpty { parts.path = "/" }
        return parts.string ?? address
    }

    private static let defaultPorts = ["http": 80, "https": 443]

    private static let plainCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~:/?#@!$&'()*+,;=%"))

    /// 틀(frame) 안의 아카이브까지
    private static func resources(in archive: [String: Any]) -> [[String: Any]] {
        [archive["WebMainResource"] as? [String: Any]].compactMap { $0 }
            + (archive["WebSubresources"] as? [[String: Any]] ?? [])
            + (archive["WebSubframeArchives"] as? [[String: Any]] ?? []).flatMap(resources)
    }
}

/// `NSAttributedString` 이 웹 아카이브를 읽는 동안 아카이브 밖으로 나가는 요청을 막는다. 느린 서버를 기다리지도 않는다.
/// 막아도 AppKit 은 `file://` 그림을 스스로 읽으므로, 첨부의 내용은 `contains` 로 따로 확인해야 한다.
final class WebArchiveLoader: NSObject {
    private let contents: WebArchiveContents
    /// 문서에 `data:` 주소로 적힌 자원
    private var inlineResources = Set<Data>()

    init(_ contents: WebArchiveContents) { self.contents = contents }

    /// 아카이브가 품고 있던 내용인지
    func contains(_ data: Data) -> Bool { contents.contains(data) || inlineResources.contains(data) }

    /// 아카이브 밖에 있던 첨부와 내용을 알 수 없는 첨부를 `text` 에서 지우고, 지운 수를 돌려준다
    func removeOutsideAttachments(from text: NSMutableAttributedString) -> Int {
        var outside: [NSRange] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let attachment = value as? NSTextAttachment, !contains(attachment) else { return }
            outside.append(range)
        }
        var removed = 0
        // 뒤에서부터 지워야 앞의 자리가 밀리지 않는다
        for range in outside.reversed() {
            // 첨부 속성은 뒤따르는 문단 끝까지 걸쳐 있기도 하다: 글은 남기고 첨부가 놓인 글자만 지운다
            text.removeAttribute(.attachment, range: range)
            let character = (text.string as NSString).range(of: "\u{FFFC}", range: range)
            guard character.location != NSNotFound else { continue }
            text.deleteCharacters(in: character)
            removed += 1
        }
        return removed
    }

    private func contains(_ attachment: NSTextAttachment) -> Bool {
        // 폴더 래퍼에 regularFileContents 를 물으면 예외가 난다
        let wrapper = attachment.fileWrapper.flatMap { $0.isRegularFile ? $0 : nil }
        return (wrapper?.regularFileContents ?? attachment.contents).map(contains) ?? false
    }

    @objc(webView:resource:willSendRequest:redirectResponse:fromDataSource:)
    func send(_ view: AnyObject, resource: AnyObject, request: NSURLRequest, redirect: URLResponse?, source: AnyObject?) -> NSURLRequest? {
        guard let url = request.url else { return nil }
        if url.scheme?.lowercased() == "data" {
            inlineResources.formUnion(Self.inlineContents(url))
            return request
        }
        guard contents.contains(url), let local = request.mutableCopy() as? NSMutableURLRequest else { return nil }
        // 아카이브와 본문이 같은 주소를 다르게 적으면 WebKit 이 아카이브에서 찾지 못하고 서버로 나간다
        local.cachePolicy = .returnCacheDataDontLoad
        return local
    }

    /// `data:` 주소가 품은 내용. 요청에는 조각의 `#` 도 `%23` 으로 적혀 와 내용에 든 `%23` 과 구별되지 않고,
    /// Foundation 은 WebKit 과 달리 끝의 `=` 를 뺀 base64 를 읽지 못한다. 모두 문서에 적힌 것이므로 가능한 대로 다 받아들인다.
    private static func inlineContents(_ url: URL) -> [Data] {
        let address = url.absoluteString
        let read = (try? Data(contentsOf: url)) ?? looselyDecoded(address[...])
        // 그림 하나가 수십 MB 일 수 있어 정규식으로 훑지 않는다
        let fragment = ["#", "%23"].compactMap { address.range(of: $0, options: .literal)?.lowerBound }.min()
        return [read, fragment.flatMap { looselyDecoded(address[..<$0]) }].compactMap { $0 }
    }

    private static func looselyDecoded(_ address: Substring) -> Data? {
        let parts = address.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let payload = parts[1].removingPercentEncoding?.utf8 else { return nil }
        guard parts[0].lowercased().hasSuffix(";base64") else { return Data(payload) }
        var digits = Data(payload)
        digits.removeAll { $0 == UInt8(ascii: "=") || $0 <= UInt8(ascii: " ") }
        return Data(base64Encoded: digits + Data(repeating: UInt8(ascii: "="), count: (4 - digits.count % 4) % 4))
    }
}
