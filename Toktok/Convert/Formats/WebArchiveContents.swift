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
        return escaped.addingPercentEncoding(withAllowedCharacters: plainCharacters) ?? escaped
    }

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

    @objc(webView:resource:willSendRequest:redirectResponse:fromDataSource:)
    func send(_ view: AnyObject, resource: AnyObject, request: NSURLRequest, redirect: URLResponse?, source: AnyObject?) -> NSURLRequest? {
        guard let url = request.url else { return nil }
        if url.scheme?.lowercased() == "data" {
            if let data = try? Data(contentsOf: url) { inlineResources.insert(data) }
            return request
        }
        guard contents.contains(url), let local = request.mutableCopy() as? NSMutableURLRequest else { return nil }
        // 아카이브와 본문이 같은 주소를 다르게 적으면 WebKit 이 아카이브에서 찾지 못하고 서버로 나간다
        local.cachePolicy = .returnCacheDataDontLoad
        return local
    }
}
