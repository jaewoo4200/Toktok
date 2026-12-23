import Foundation

/// 검색창에 친 글이 웹 주소 모양인지 판정한다 (SPEC F-09, Alfred 의 "URL 을 치면 그 주소를 연다"). 순수 함수.
///
/// 규칙 (공백이 하나라도 있으면 주소가 아니다):
/// 1. `scheme://…` : 허용한 scheme(http, https, ftp, sftp, ssh, smb, afp, vnc)이고 host 가 있으면 그대로.
/// 2. scheme 이 없으면 `host[:port][/경로][?질의][#조각]`. `@` 가 있으면(이메일, 사용자 정보) 아니다.
///    - host 는 `.` 로 나뉜 두 마디 이상, 마디는 ASCII 영숫자와 `-` (앞뒤 `-` 금지, 63자 이하).
///    - 마지막 마디(TLD)는 알파벳 두 자 이상이고 `knownTLDs` 에 있어야 한다 (`report.pdf`, `node.js`, `v1.2` 는 아니다).
///    - TLD 가 흔한 파일 확장자와 겹치면(`ambiguousTLDs`: md, py, sh, app, zip, ai …) 경로·포트·질의가 있거나, `www.` 로 시작하거나,
///      `co.` 같은 2단계 도메인 아래일 때만 주소로 본다 (`README.md`, `Safari.app`, `main.py` 는 파일 이름, `claude.ai/` 는 주소).
///    - 결과 주소는 `https://` 를 붙인다.
/// 3. `localhost`, IPv4 주소는 포트나 경로가 있을 때만 (`localhost:3000`, `192.168.0.1/admin`) `http://` 를 붙인다.
public enum URLDetector {
    /// 판정한 주소. 아니면 nil.
    public static func url(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength, !trimmed.contains(where: \.isWhitespace) else { return nil }
        // `://` 앞이 scheme 모양일 때만 scheme 이다 (`web.archive.org/web/2020/https://…` 의 `://` 는 경로 안)
        if let separator = trimmed.range(of: "://"), isSchemeName(trimmed[..<separator.lowerBound]) {
            return schemedURL(trimmed, scheme: trimmed[..<separator.lowerBound].lowercased())
        }
        return schemelessURL(trimmed)
    }

    /// 주소로 볼 최대 길이 (긴 붙여넣기 글은 주소 판정을 하지 않는다)
    static let maxLength = 2048

    static let allowedSchemes: Set<String> = ["http", "https", "ftp", "sftp", "ssh", "smb", "afp", "vnc"]

    /// RFC 3986 scheme: 글자로 시작하고 글자·숫자·`+ - .` 만
    private static func isSchemeName(_ text: Substring) -> Bool {
        guard let first = text.first, first.isASCII, first.isLetter else { return false }
        return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
    }

    private static func schemedURL(_ text: String, scheme: String) -> URL? {
        guard allowedSchemes.contains(scheme),
              let components = URLComponents(string: text),
              let host = components.host, !host.isEmpty
        else { return nil }
        return components.url
    }

    private static func schemelessURL(_ text: String) -> URL? {
        guard !text.contains("@") else { return nil }
        let authorityEnd = text.firstIndex(where: { "/?#".contains($0) }) ?? text.endIndex
        let authority = text[..<authorityEnd]
        let hasPath = authorityEnd != text.endIndex
        var hostPart = authority
        var hasPort = false
        if let colon = authority.lastIndex(of: ":") {
            let port = authority[authority.index(after: colon)...]
            guard !port.isEmpty, port.count <= 5, port.allSatisfy(\.isASCIIDigit) else { return nil }
            hostPart = authority[..<colon]
            hasPort = true
        }
        let host = hostPart.lowercased()
        let isQualified = hasPort || hasPath
        if host == "localhost" || isIPv4(host) {
            return isQualified ? make("http://" + text) : nil
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, labels.allSatisfy(isValidLabel), let tld = labels.last,
              tld.count >= 2, tld.allSatisfy({ $0.isASCII && $0.isLetter }), knownTLDs.contains(tld)
        else { return nil }
        if ambiguousTLDs.contains(tld) {
            let underSecondLevel = labels.count >= 3 && secondLevelLabels.contains(labels[labels.count - 2])
            guard isQualified || labels.first == "www" || underSecondLevel else { return nil }
        }
        return make("https://" + text)
    }

    private static func make(_ string: String) -> URL? {
        guard let url = URL(string: string, encodingInvalidCharacters: true), url.host?.isEmpty == false else { return nil }
        return url
    }

    private static func isValidLabel(_ label: String) -> Bool {
        guard !label.isEmpty, label.count <= 63, label.first != "-", label.last != "-" else { return false }
        return label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard (1...3).contains(part.count), part.allSatisfy(\.isASCIIDigit), let value = Int(part) else { return false }
            return value <= 255
        }
    }

    /// 흔한 파일 확장자와 겹치는 TLD. 경로·포트·`www.`·2단계 도메인이 있을 때만 주소로 본다.
    static let ambiguousTLDs: Set<String> = [
        "ac", "ai", "am", "app", "as", "au", "cc", "cl", "cu", "gd", "gs", "in", "info", "md", "mk", "ml", "mm", "mo", "mobi", "mov", "one",
        "pl", "pm", "pro", "ps", "py", "rs", "sh", "so", "tf", "zip",
    ]

    /// 2단계 도메인으로 흔한 마디 (`google.co.in`, `gov.pl`)
    static let secondLevelLabels: Set<String> = ["co", "com", "net", "org", "gov", "edu", "ac", "go", "or", "ne"]

    /// 주소로 인정하는 TLD: 국가 코드 전부 + 흔한 일반 TLD
    static let knownTLDs: Set<String> = countryTLDs.union(genericTLDs)

    private static let countryTLDs: Set<String> = Set("""
    ac ad ae af ag ai al am ao aq ar as at au aw ax az ba bb bd be bf bg bh bi bj bm bn bo br bs bt bw by bz ca cc cd cf cg ch ci ck cl cm cn co cr \
    cu cv cw cx cy cz de dj dk dm do dz ec ee eg er es et eu fi fj fk fm fo fr ga gd ge gf gg gh gi gl gm gn gp gq gr gs gt gu gw gy hk hm hn hr ht hu \
    id ie il im in io iq ir is it je jm jo jp ke kg kh ki km kn kp kr kw ky kz la lb lc li lk lr ls lt lu lv ly ma mc md me mg mh mk ml mm mn mo mp mq \
    mr ms mt mu mv mw mx my mz na nc ne nf ng ni nl no np nr nu nz om pa pe pf pg ph pk pl pm pn pr ps pt pw py qa re ro rs ru rw sa sb sc sd se sg sh \
    si sk sl sm sn so sr ss st su sv sx sy sz tc td tf tg th tj tk tl tm tn to tr tt tv tw tz ua ug uk us uy uz va vc ve vg vi vn vu wf ws ye yt za zm zw
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    private static let genericTLDs: Set<String> = Set("""
    com net org edu gov mil int info biz name pro aero coop museum mobi asia tel travel jobs \
    app dev xyz site online store shop blog tech cloud page link news wiki live life world today space website fun top club design art studio \
    email systems digital network works tools media video music game games zone social chat agency company academy school guru ninja expert \
    solutions services center group global plus one new how
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
