import Foundation

/// External Trigger 를 부르는 URL 해석 (workflows-21). 순수 함수, 실행은 앱 엔진이 맡는다.
///
/// 모양 (공개 도움말 Triggers › External): `alfred://runtrigger/<번들 ID>/<트리거 ID>/?argument=<값>`. 톡톡은 같은 모양을 `toktok://` 로도 받는다.
/// - 스킴·호스트는 대소문자를 가리지 않는다. 끝 슬래시는 있어도 없어도 된다. 경로 조각·질의 값은 퍼센트 디코딩한다 (`+` 는 공백이 아니다).
/// - `argument` 는 없으면 nil, `?argument=` 나 `?argument` 는 빈 문자열. 여러 번 나오면 처음 것.
/// - 변수: `[가정]` 도움말에 URL 로 변수를 넘기는 문법이 없어 `{var:이름}` 을 본떠 `var:이름=값` 질의 항목으로 받는다 (톡톡 확장).
///   이름은 ASCII 글자·숫자·`_` 만. 이름이 틀리면 URL 전체를 거절한다. 같은 이름은 처음 것. 그 밖의 질의 항목·조각(#)은 무시한다.
/// - 거절(nil): 다른 스킴·호스트, 사용자·암호·포트가 붙은 주소, ID 가 비었거나 남는 경로 조각, `.`·`..`·`/`·`\`·제어 문자가 든 ID,
///   번들 ID 에 ASCII 글자·숫자·`.`·`-`·`_` 밖의 글자나 빈 마디(`a..b`, 앞뒤 `.`), `maxIdentifierLength` 보다 긴 ID.
public struct AlfredExternalTriggerURL: Sendable, Equatable {
    /// 받는 스킴 (소문자)
    public static let acceptedSchemes: Set<String> = ["toktok", "alfred"]
    public static let host = "runtrigger"
    /// 변수 질의 항목 이름 앞머리 `[가정]`
    public static let variablePrefix = "var:"
    /// 번들 ID·트리거 ID 의 최대 글자 수 (잡것을 막는 상한)
    public static let maxIdentifierLength = 256

    public let bundleID: String
    public let triggerID: String
    public let argument: String?
    public let variables: [String: String]

    public init(bundleID: String, triggerID: String, argument: String? = nil, variables: [String: String] = [:]) {
        self.bundleID = bundleID
        self.triggerID = triggerID
        self.argument = argument
        self.variables = variables
    }

    public init?(string: String) {
        guard let url = URL(string: string) else { return nil }
        self.init(url: url)
    }

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(), Self.acceptedSchemes.contains(scheme),
              components.host?.lowercased() == Self.host,
              components.user == nil, components.password == nil, components.port == nil,
              let ids = Self.identifiers(percentEncodedPath: components.percentEncodedPath),
              let query = Self.query(components.queryItems ?? []) else { return nil }
        self.init(bundleID: ids.bundleID, triggerID: ids.triggerID, argument: query.argument, variables: query.variables)
    }

    // MARK: - 경로

    /// `/<번들>/<트리거>` 또는 `/<번들>/<트리거>/` → 디코딩한 두 ID
    private static func identifiers(percentEncodedPath path: String) -> (bundleID: String, triggerID: String)? {
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.first?.isEmpty == true else { return nil }
        let parts = Array(segments.dropFirst())
        let ids = parts.count == 3 && parts[2].isEmpty ? Array(parts.prefix(2)) : parts
        guard ids.count == 2,
              let bundleID = ids[0].removingPercentEncoding, isValidBundleID(bundleID),
              let triggerID = ids[1].removingPercentEncoding, isValidTriggerID(triggerID) else { return nil }
        return (bundleID, triggerID)
    }

    private static func isValidBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= maxIdentifierLength,
              !id.hasPrefix("."), !id.hasSuffix("."), !id.contains("..") else { return false }
        return id.unicodeScalars.allSatisfy { isASCIIWordScalar($0) || $0 == "." || $0 == "-" }
    }

    private static func isValidTriggerID(_ id: String) -> Bool {
        guard id.count <= maxIdentifierLength, id != ".", id != "..",
              !id.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
        return !id.unicodeScalars.contains { $0 == "/" || $0 == "\\" || CharacterSet.controlCharacters.contains($0) }
    }

    // MARK: - 질의

    private static func query(_ items: [URLQueryItem]) -> (argument: String?, variables: [String: String])? {
        let argument = items.first { $0.name == "argument" }.map { $0.value ?? "" }
        var variables: [String: String] = [:]
        for item in items where item.name.hasPrefix(variablePrefix) {
            let name = String(item.name.dropFirst(variablePrefix.count))
            guard isValidVariableName(name) else { return nil }
            if variables[name] == nil { variables[name] = item.value ?? "" }
        }
        return (argument, variables)
    }

    private static func isValidVariableName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= maxIdentifierLength && name.unicodeScalars.allSatisfy(isASCIIWordScalar)
    }

    /// ASCII 글자·숫자·`_`
    private static func isASCIIWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar) || scalar == "_")
    }
}
