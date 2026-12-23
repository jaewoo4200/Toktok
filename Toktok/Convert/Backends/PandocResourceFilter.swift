import Foundation
import UniformTypeIdentifiers

/// pandoc 결과에 넣을 로컬 파일 고르기 (SPEC F-31, 리뷰 SEC-A-2).
///
/// pandoc 은 문서가 가리키는 로컬 파일(그림·날 HTML 의 src, 메타데이터의 css·cover-image …)을 결과 HTML·EPUB·DOCX·ODT·RTF 에 그대로 넣는다.
/// 남이 보낸 문서가 `../../.ssh/id_rsa` 나 절대 경로를 가리키면 그 파일이 결과에 실려 나간다.
/// 그래서 PandocBackend 는 pandoc 을 `--sandbox`(명령줄의 입력 파일 말고는 읽지 않음)로 돌리고, 결과에 넣어도 되는 파일만
/// 이 필터가 골라 넣는다. 그 밖의 로컬 참조는 지운다 (그림은 대체 텍스트만 남긴다).
/// 넣는 방법(`Embedding`): HTML 은 AST 안에서 data URI 로, DOCX·ODT·EPUB·RTF 는 작업 폴더 안의 짧은 이름으로 바꾸고
/// 그 파일들을 쓰기 단계의 Lua 필터가 pandoc 의 mediabag 에 넣는다 (`mediaBagFilter`).
///
/// 넣어도 되는 파일: 허용 폴더(입력 파일의 폴더, 또는 docx·odt·epub 에서 꺼낸 그림 폴더) 아래의 일반 파일.
/// 링크를 풀어 본 실제 위치가 그 폴더 밖이거나, 그 아래 경로에 숨김 성분(".ssh" 등)이 있으면 안 된다.
/// 입력 폴더의 파일은 그림·소리·영상 형식만 넣는다 (같은 폴더의 메모·키 파일이 그림인 척 실려 나가지 않게).
/// http·https·data 같은 URL 은 data URI 로 넣을 때(HTML) 그대로 둔다 (샌드박스라 pandoc 이 가져오지 않는다).
/// mediabag 으로 넣을 때는 data URI 를 파일로 바꾸고, 인터넷 주소의 그림은 대체 텍스트만 남긴다 (가져올 수 없으므로).
/// 빼낸 그림은 까닭별로 세어(`Output.skipped`) PandocBackend 가 결과 안내로 알린다.
///
/// 값 입력 → 값 출력: 파일을 읽는 일은 `load` 로 받는다 (링크 풀기·존재 확인만 파일 시스템을 본다).
enum PandocResourceFilter {
    /// 결과에 넣어도 되는 파일이 있는 폴더
    struct Root: Sendable {
        let directory: URL
        /// 그림·소리·영상 형식만 받을지 (입력 폴더는 true, 문서에서 꺼낸 그림 폴더는 false)
        let mediaOnly: Bool
    }

    /// 크기 상한. 입력 폴더의 파일은 넘으면 넣지 않는다 (문서가 큰 영상 파일 등을 가리켜도 메모리를 다 쓰지 않게).
    /// 문서(docx·odt·epub)에서 꺼낸 그림은 원래 문서의 일부라 빼지 않는다: mediabag 으로 넣을 때는 상한이 없고,
    /// data URI 로 넣을 때(HTML)는 넘으면 변환을 실패로 알린다 (`FilterError.containerMediaTooLarge`).
    struct Limits: Sendable {
        var perResourceBytes = 100 << 20
        var totalBytes = 300 << 20
    }

    /// 허용된 파일을 결과에 넣는 방법
    enum Embedding: Sendable, Equatable {
        /// data URI 로 바꿔 AST 안에 넣는다 (HTML: 결과 자체가 data URI 를 담는다)
        case dataURI
        /// AST 에는 작업 폴더 기준의 짧은 이름("<folder>/0001.png")만 남기고, 넣을 파일은 `Output.media` 로 돌려준다 (DOCX·ODT·EPUB·RTF).
        /// data URI 를 넘기면 DOCX writer 가 그림 대상을 <pic:cNvPr descr> 에 그대로 써서 document.xml 에 그림의 base64 전체가 한 번 더 들어가고,
        /// 그림이 약 7.5MB 를 넘으면 macOS 의 DOCX 읽기기(textutil·TextEdit·NSAttributedString)가 파일을 열지 못한다.
        /// 문서에 data URI 로 들어 있던 그림도 같은 까닭으로 파일로 바꾼다. 인터넷 주소의 그림은 샌드박스라 가져올 수 없으므로 대체 텍스트만 남긴다.
        case mediaBag(folder: String)
    }

    /// mediabag 으로 넣을 파일 하나
    struct MediaFile: Sendable, Equatable {
        enum Contents: Sendable, Equatable {
            /// 허용 폴더 안의 일반 파일 (링크를 푼 실제 경로)
            case file(URL)
            /// 문서에 data URI 로 들어 있던 내용
            case data(Data)
        }

        /// AST 에 남긴 이름 (작업 폴더 기준 상대 경로, 글자는 [a-z0-9/.] 만)
        let name: String
        let mimeType: String
        let contents: Contents
    }

    /// 넣지 않은 그림의 까닭 (사용자 안내용)
    enum SkipReason: String, Sendable, CaseIterable {
        /// 입력 폴더(또는 문서에서 꺼낸 그림 폴더) 밖이거나, 그 아래의 숨김 경로
        case outsideFolder
        /// 입력 폴더의 파일인데 그림·소리·영상 형식이 아니거나 일반 파일이 아님
        case format
        /// 크기 상한을 넘음
        case size
        /// 없거나 읽을 수 없음
        case unreadable
        /// 인터넷 주소 (mediabag 대상: 샌드박스라 가져오지 않는다)
        case remote

        var label: String {
            switch self {
            case .outsideFolder: return "입력 폴더 밖"
            case .format: return "형식"
            case .size: return "크기 초과"
            case .unreadable: return "찾을 수 없음"
            case .remote: return "인터넷 주소"
            }
        }
    }

    enum FilterError: LocalizedError {
        /// 문서 안 그림이 data URI 로 넣기에는 너무 크다 (HTML 로 바꿀 때)
        case containerMediaTooLarge(Limits)

        var errorDescription: String? {
            switch self {
            case .containerMediaTooLarge(let limits):
                return "문서 안 그림이 너무 커서 HTML 로 바꿀 수 없습니다 (그림 하나 \(limits.perResourceBytes >> 20)MB, 모두 \(limits.totalBytes >> 20)MB 까지)"
            }
        }
    }

    /// 걸러낸 결과
    struct Output {
        let json: Data
        /// 넣은 파일 수 (같은 파일은 한 번)
        let embedded: Int
        /// 지운 참조 (로그용)
        let dropped: [String]
        /// mediabag 으로 넣을 파일 (Embedding.mediaBag 일 때만)
        let media: [MediaFile]
        /// 넣지 않은 그림 수 (까닭별, 같은 파일은 한 번)
        let skipped: [SkipReason: Int]

        /// 사용자에게 알릴 한 줄. 빠진 그림이 없으면 nil
        var skippedNote: String? { PandocResourceFilter.skippedNote(skipped) }
    }

    /// "그림 3개는 넣지 않았습니다 (입력 폴더 밖 2, 형식 1)"
    static func skippedNote(_ skipped: [SkipReason: Int]) -> String? {
        let parts = SkipReason.allCases.compactMap { reason -> (SkipReason, Int)? in
            guard let count = skipped[reason], count > 0 else { return nil }
            return (reason, count)
        }
        guard !parts.isEmpty else { return nil }
        let total = parts.reduce(0) { $0 + $1.1 }
        return "그림 \(total)개는 넣지 않았습니다 (\(parts.map { "\($0.0.label) \($0.1)" }.joined(separator: ", ")))"
    }

    /// 파일을 가리키는 메타데이터 키. 샌드박스에서는 읽을 수 없고 EPUB 은 못 읽으면 변환 전체가 실패하므로, 로컬 경로면 키를 지운다.
    static let fileMetadataKeys: Set<String> = ["css", "stylesheet", "cover-image", "epub-cover-image"]

    /// 자원을 불러오는 날 HTML 속성 (허용되면 data URI 로 바꾸고, 아니면 지운다)
    static let resourceAttributes: Set<String> = ["src", "poster", "data", "srcset", "background", "lowsrc", "dynsrc"]
    /// 가리키기만 하는 속성 (폴더 밖 로컬 경로면 지운다). <a>·<area> 의 href 는 문서 안 링크라 그대로 둔다.
    static let linkAttributes: Set<String> = ["href", "xlink:href"]

    /// `load` 는 data URI 로 넣을 파일을 읽는다 (mediabag 으로 넣을 때는 파일을 읽지 않고 목록만 돌려준다).
    static func filter(
        _ json: Data, baseDirectory: URL, roots: [Root], embedding: Embedding = .dataURI, limits: Limits = Limits(),
        load: (URL) -> Data? = { try? Data(contentsOf: $0) }
    ) throws -> Output {
        let document = try JSONSerialization.jsonObject(with: json, options: [.fragmentsAllowed])
        return try withoutActuallyEscaping(load) { load in
            var walker = Walker(baseDirectory: baseDirectory, roots: roots, embedding: embedding, limits: limits, load: load)
            let filtered = walker.document(document)
            if walker.containerMediaTooLarge { throw FilterError.containerMediaTooLarge(limits) }
            let data = try JSONSerialization.data(withJSONObject: filtered, options: [.fragmentsAllowed])
            return Output(
                json: data, embedded: walker.embedded, dropped: walker.dropped, media: walker.media,
                skipped: walker.skippedReferences.mapValues(\.count)
            )
        }
    }

    // MARK: - mediabag 쓰기

    /// mediabag 으로 넣을 파일들을 pandoc 의 mediabag 에 넣는 Lua 필터 (쓰기 단계에 `--lua-filter` 로 넘긴다).
    /// `entries`: (작업 폴더 안 사본의 절대 경로, AST 의 이름, MIME). 모든 글자는 Lua 의 10진 이스케이프로 적어 어떤 경로도 코드가 되지 않는다.
    /// pandoc 의 --sandbox 는 읽기·쓰기 단계의 파일 읽기만 막고 필터의 IO 는 막지 않는다: 이 필터는 Toktok 이 작업 폴더에 복사한 파일만 읽고,
    /// 쓰기 단계는 샌드박스 그대로 mediabag 에 든 것 말고는 아무 파일도 읽지 않는다.
    static func mediaBagFilter(_ entries: [(path: String, name: String, mimeType: String)]) -> String {
        let rows = entries.map { "  {\(luaString($0.path)), \(luaString($0.name)), \(luaString($0.mimeType))}," }
        return """
        -- Toktok: 작업 폴더에 복사해 둔 그림만 mediabag 에 넣는다
        local files = {
        \(rows.joined(separator: "\n"))
        }
        function Pandoc(doc)
          for _, f in ipairs(files) do
            local handle = assert(io.open(f[1], "rb"))
            local contents = handle:read("a")
            handle:close()
            pandoc.mediabag.insert(f[2], f[3], contents)
          end
          return doc
        end

        """
    }

    /// Lua 문자열 리터럴: ASCII 영숫자와 "/._-" 말고는 모든 바이트를 \ddd (3자리 10진) 로
    static func luaString(_ text: String) -> String {
        var literal = "\""
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "/"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "-"):
                literal.unicodeScalars.append(Unicode.Scalar(byte))
            default:
                let digits = String(byte)
                literal += "\\" + String(repeating: "0", count: 3 - digits.count) + digits
            }
        }
        return literal + "\""
    }

    /// `data:[MIME][;base64],내용` 풀기. 형식이 맞지 않거나 비었으면 nil
    static func decodeDataURI(_ reference: String) -> (mimeType: String, data: Data)? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("data:"), let comma = trimmed.firstIndex(of: ",") else { return nil }
        var parameters = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 5)..<comma]
            .split(separator: ";", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let isBase64 = parameters.last == "base64"
        if isBase64 { parameters.removeLast() }
        let payload = String(trimmed[trimmed.index(after: comma)...])
        let data: Data?
        if isBase64 {
            data = Data(base64Encoded: payload.removingPercentEncoding ?? payload, options: .ignoreUnknownCharacters)
        } else {
            data = payload.removingPercentEncoding.map { Data($0.utf8) }
        }
        guard let data, !data.isEmpty else { return nil }
        let declared = parameters.first ?? ""
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789+-./")
        let mimeType = !declared.isEmpty && declared.contains("/") && declared.allSatisfy(allowed.contains) ? declared : "application/octet-stream"
        return (mimeType, data)
    }

    /// mediabag 이름의 확장자: 원래 확장자가 짧은 영숫자면 그것, 아니면 MIME 에서, 그것도 없으면 "bin"
    static func mediaExtension(original: String, mimeType: String) -> String {
        func clean(_ text: String) -> String? {
            let lowered = text.lowercased()
            guard (1...8).contains(lowered.count), lowered.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return lowered
        }
        return clean(original) ?? UTType(mimeType: mimeType)?.preferredFilenameExtension.flatMap(clean) ?? "bin"
    }

    // MARK: - 참조 판정

    /// 참조 하나가 가리키는 것
    enum Reference: Equatable {
        /// URL(http·https·data·mailto …), 문서 안 위치(#…), 빈 값
        case external
        /// 로컬 파일 (절대 경로, "." 과 ".." 을 글자로 정리한 것. 링크는 아직 풀지 않았다)
        case local(URL)
    }

    /// 참조 문자열 → 로컬 경로인지. 퍼센트 인코딩은 pandoc 처럼 풀어서 본다 ("%2E%2E/" 도 "../").
    /// `decodingPercent` 가 거짓이면 글자 그대로 (이름에 "%" 가 든 파일을 찾을 때).
    static func classify(_ reference: String, baseDirectory: URL, decodingPercent: Bool = true) -> Reference {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("#") { return .external }
        if let scheme = scheme(of: trimmed) {
            guard scheme == "file" else { return .external }
            let path = URL(string: trimmed)?.path ?? ""
            return .local(URL(fileURLWithPath: normalize(path.isEmpty ? "/" : path)))
        }
        let decoded = decodingPercent ? (trimmed.removingPercentEncoding ?? trimmed) : trimmed
        let absolute = decoded.hasPrefix("/") ? decoded : baseDirectory.path + "/" + decoded
        return .local(URL(fileURLWithPath: normalize(absolute)))
    }

    /// "scheme:" (RFC 3986 의 글자만). 없으면 nil
    static func scheme(of reference: String) -> String? {
        guard let colon = reference.firstIndex(of: ":") else { return nil }
        let candidate = reference[..<colon]
        guard let first = candidate.first, first.isASCII, first.isLetter,
              candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }) else { return nil }
        return candidate.lowercased()
    }

    /// 파일 시스템을 보지 않고 "." 과 ".." 을 정리한 절대 경로 (맨 위에서 ".." 은 버린다)
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(component)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// 링크를 모두 푼 실제 경로 (realpath). 없는 경로면 nil
    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// 허용 폴더 아래이고 그 아래 경로에 숨김 성분이 없으면 그 폴더.
    /// 있는 파일은 링크를 푼 실제 위치로 본다 (폴더 안의 링크가 밖을 가리키면 밖). 없는 경로는 글자로만 본다.
    static func root(containing url: URL, roots: [Root]) -> Root? {
        let lexical = normalize(url.path)
        let actual = realPath(lexical)
        for root in roots {
            let rootLexical = normalize(root.directory.path)
            let rootActual = realPath(rootLexical) ?? rootLexical
            let pairs = actual.map { [($0, rootActual)] } ?? [(lexical, rootLexical), (lexical, rootActual)]
            for (path, base) in pairs {
                let prefix = base.hasSuffix("/") ? base : base + "/"
                guard path.hasPrefix(prefix) else { continue }
                let relative = path.dropFirst(prefix.count).split(separator: "/")
                guard !relative.isEmpty, !relative.contains(where: { $0.hasPrefix(".") }) else { continue }
                return root
            }
        }
        return nil
    }

    static func isMedia(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .audiovisualContent)
    }

    /// data URI 의 MIME. pandoc 은 이것으로 EPUB·DOCX 안의 그림 확장자를 정하므로 pandoc 의 표와 같은 이름을 먼저 쓴다.
    static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if let known = pandocMIMETypes[ext] { return known }
        return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
    }

    static let pandocMIMETypes: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "svg": "image/svg+xml",
        "webp": "image/webp", "avif": "image/avif", "tif": "image/tiff", "tiff": "image/tiff", "bmp": "image/bmp",
        "emf": "image/x-emf", "wmf": "image/x-wmf", "eps": "application/eps", "pdf": "application/pdf",
    ]

    // MARK: - AST 훑기

    private struct Walker {
        let baseDirectory: URL
        let roots: [Root]
        let embedding: Embedding
        let limits: Limits
        let load: (URL) -> Data?
        var embedded = 0
        var dropped: [String] = []
        var media: [MediaFile] = []
        /// 넣지 않은 그림 (까닭별, 경로나 주소로 한 번씩)
        var skippedReferences: [SkipReason: Set<String>] = [:]
        /// 문서에서 꺼낸 그림이 data URI 상한을 넘었다 (변환을 실패로)
        var containerMediaTooLarge = false
        private var totalBytes = 0
        private var cache: [String: Resolution] = [:]

        init(baseDirectory: URL, roots: [Root], embedding: Embedding, limits: Limits, load: @escaping (URL) -> Data?) {
            self.baseDirectory = baseDirectory
            self.roots = roots
            self.embedding = embedding
            self.limits = limits
            self.load = load
        }

        mutating func document(_ value: Any) -> Any {
            guard var object = value as? [String: Any], object["blocks"] != nil else { return node(value) }
            if let meta = object["meta"] as? [String: Any] {
                var filtered: [String: Any] = [:]
                for (key, metaValue) in meta {
                    if PandocResourceFilter.fileMetadataKeys.contains(key.lowercased()), pointsToLocalFile(metaValue) {
                        dropped.append("meta:\(key)")
                        continue
                    }
                    filtered[key] = node(metaValue)
                }
                object["meta"] = filtered
            }
            if let blocks = object["blocks"] {
                object["blocks"] = node(blocks)
            }
            return object
        }

        mutating func node(_ value: Any) -> Any {
            if let array = value as? [Any] {
                return array.map { node($0) }
            }
            guard var object = value as? [String: Any] else { return value }
            switch object["t"] as? String {
            case "Image":
                return image(object)
            case "RawInline", "RawBlock":
                if var content = object["c"] as? [Any], content.count == 2,
                   let format = content[0] as? String, let text = content[1] as? String, Self.isHTMLFormat(format) {
                    content[1] = sanitizeHTML(text)
                    object["c"] = content
                }
                return object
            case nil:
                // "t" 가 없는 사전 (MetaMap 의 내용 등): 모든 값
                for (key, child) in object {
                    object[key] = node(child)
                }
                return object
            default:
                if let content = object["c"] {
                    object["c"] = node(content)
                }
                return object
            }
        }

        /// Image: [attr, [대체 텍스트], [대상, 제목]]
        mutating func image(_ object: [String: Any]) -> Any {
            guard var content = object["c"] as? [Any], content.count == 3,
                  var target = content[2] as? [Any], target.count == 2, let source = target[0] as? String else {
                return object
            }
            let alternate = node(content[1])
            content[1] = alternate
            switch resource(source) {
            case .keep:
                break
            case .replace(let reference):
                target[0] = reference
                content[2] = target
            case .remove:
                dropped.append(source)
                // 그림 대신 대체 텍스트만 (Span 으로 감싸 인라인 자리를 그대로 둔다)
                let emptyAttr: [Any] = ["", [Any](), [Any]()]
                let span: [String: Any] = ["t": "Span", "c": [emptyAttr, alternate] as [Any]]
                return span
            }
            let result: [String: Any] = ["t": "Image", "c": content]
            return result
        }

        enum Decision { case keep, replace(String), remove }

        /// 넣을지 판정한 결과 (같은 파일은 한 번만 판정한다)
        enum Resolution {
            /// AST 에 넣을 참조 (data URI 또는 mediabag 이름)
            case embedded(String)
            case skipped(SkipReason)
        }

        mutating func decision(_ resolution: Resolution, key: String) -> Decision {
            switch resolution {
            case .embedded(let reference):
                return .replace(reference)
            case .skipped(let reason):
                skippedReferences[reason, default: []].insert(key)
                return .remove
            }
        }

        /// 자원 참조 판정: 넣어도 되는 로컬 파일은 넣고(data URI 또는 mediabag 이름), 나머지 로컬 참조는 지운다.
        /// URL 은 data URI 로 넣을 때는 그대로 두고, mediabag 으로 넣을 때는 data URI 를 파일로 바꾸고 인터넷 주소는 지운다.
        mutating func resource(_ reference: String) -> Decision {
            guard case .local(let url) = PandocResourceFilter.classify(reference, baseDirectory: baseDirectory) else {
                return external(reference)
            }
            // 퍼센트 인코딩을 푼 경로가 없으면 글자 그대로의 이름도 본다 (둘 다 같은 허용 판정을 거친다)
            var candidates = [url]
            if case .local(let literal) = PandocResourceFilter.classify(reference, baseDirectory: baseDirectory, decodingPercent: false),
               literal != url {
                candidates.append(literal)
            }
            let chosen = candidates.first { PandocResourceFilter.realPath($0.path) != nil } ?? url
            let resolution: Resolution
            if let cached = cache[chosen.path] {
                resolution = cached
            } else {
                resolution = embed(chosen)
                cache[chosen.path] = resolution
            }
            return decision(resolution, key: chosen.path)
        }

        /// URL 참조 (http·https·data …)
        mutating func external(_ reference: String) -> Decision {
            guard case .mediaBag = embedding else { return .keep }
            let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            switch PandocResourceFilter.scheme(of: trimmed) {
            case "data":
                if let cached = cache[trimmed] { return decision(cached, key: trimmed) }
                guard let decoded = PandocResourceFilter.decodeDataURI(trimmed) else { return .keep }
                let name = nextMediaName(extension: PandocResourceFilter.mediaExtension(original: "", mimeType: decoded.mimeType))
                media.append(MediaFile(name: name, mimeType: decoded.mimeType, contents: .data(decoded.data)))
                embedded += 1
                cache[trimmed] = .embedded(name)
                return .replace(name)
            case "http", "https", "ftp":
                return decision(.skipped(.remote), key: trimmed)
            default:
                return .keep
            }
        }

        mutating func embed(_ url: URL) -> Resolution {
            guard let root = PandocResourceFilter.root(containing: url, roots: roots) else { return .skipped(.outsideFolder) }
            guard let actual = PandocResourceFilter.realPath(url.path) else { return .skipped(.unreadable) }
            let file = URL(fileURLWithPath: actual)
            if root.mediaOnly, !PandocResourceFilter.isMedia(file) { return .skipped(.format) }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: actual),
                  let size = attributes[.size] as? Int else { return .skipped(.unreadable) }
            // 폴더·장치·FIFO 는 넣지 않는다
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return .skipped(.format) }
            let withinLimits = size <= limits.perResourceBytes && totalBytes + size <= limits.totalBytes
            switch embedding {
            case .dataURI:
                guard withinLimits else {
                    // 문서 안에 원래 있던 그림은 조용히 빼지 않는다
                    if !root.mediaOnly { containerMediaTooLarge = true }
                    return .skipped(.size)
                }
                guard let data = load(file) else { return .skipped(.unreadable) }
                guard data.count <= limits.perResourceBytes else {
                    if !root.mediaOnly { containerMediaTooLarge = true }
                    return .skipped(.size)
                }
                totalBytes += data.count
                embedded += 1
                return .embedded("data:\(PandocResourceFilter.mimeType(for: file));base64,\(data.base64EncodedString())")
            case .mediaBag:
                // 문서에서 꺼낸 그림은 상한 없이 (여기서는 읽지 않으므로 메모리를 쓰지 않는다)
                if root.mediaOnly, !withinLimits { return .skipped(.size) }
                guard FileManager.default.isReadableFile(atPath: actual) else { return .skipped(.unreadable) }
                totalBytes += size
                embedded += 1
                let mimeType = PandocResourceFilter.mimeType(for: file)
                let name = nextMediaName(extension: PandocResourceFilter.mediaExtension(original: file.pathExtension, mimeType: mimeType))
                media.append(MediaFile(name: name, mimeType: mimeType, contents: .file(file)))
                return .embedded(name)
            }
        }

        /// 다음 mediabag 이름: "<folder>/0001.png"
        func nextMediaName(extension ext: String) -> String {
            guard case .mediaBag(let folder) = embedding else { return "" }
            let number = String(media.count + 1)
            return "\(folder)/\(String(repeating: "0", count: max(0, 4 - number.count)))\(number).\(ext)"
        }

        /// 메타데이터 값 안에 로컬 경로(URL 이 아닌 글자)가 있는지
        func pointsToLocalFile(_ value: Any) -> Bool {
            PandocResourceFilter.metaStrings(value).contains { text in
                if case .local = PandocResourceFilter.classify(text, baseDirectory: baseDirectory) { return true }
                return false
            }
        }

        static func isHTMLFormat(_ format: String) -> Bool {
            let lowered = format.lowercased()
            return lowered.hasPrefix("html") || lowered.hasPrefix("epub") || lowered == "xhtml"
        }

        // MARK: 날 HTML

        mutating func sanitizeHTML(_ html: String) -> String {
            var result = ""
            var rest = html[...]
            while let range = rest.range(of: Self.tagPattern, options: .regularExpression) {
                result += rest[..<range.lowerBound]
                result += sanitizeTag(String(rest[range]))
                rest = rest[range.upperBound...]
            }
            result += rest
            return result
        }

        /// 여는 태그 하나 (따옴표 안의 ">" 는 태그 끝이 아니다)
        static let tagPattern = #"<[A-Za-z](?:[^>"']|"[^"]*"|'[^']*')*>"#
        static let attributeExpression = try! NSRegularExpression(
            pattern: #"(?<=[\s/"'])([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*("[^"]*"|'[^']*'|[^\s"'=<>`]+)"#
        )

        mutating func sanitizeTag(_ tag: String) -> String {
            let name = tag.dropFirst().prefix { $0.isLetter || $0.isNumber || $0 == ":" || $0 == "-" }.lowercased()
            let isAnchor = name == "a" || name == "area"
            let ns = tag as NSString
            var output = ""
            var cursor = 0
            for match in Self.attributeExpression.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
                let attribute = ns.substring(with: match.range(at: 1)).lowercased()
                let rawValue = ns.substring(with: match.range(at: 2))
                let replacement: String?
                if PandocResourceFilter.resourceAttributes.contains(attribute) {
                    replacement = resourceAttribute(attribute, value: Self.unquote(rawValue))
                } else if PandocResourceFilter.linkAttributes.contains(attribute), !isAnchor {
                    replacement = linkAttribute(value: Self.unquote(rawValue))
                } else {
                    continue
                }
                guard let replacement else { continue }
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                output += replacement
                cursor = match.range.location + match.range.length
            }
            output += ns.substring(from: cursor)
            return output
        }

        /// nil = 그대로, "" = 지움, 그 밖 = 바꾼 속성
        mutating func resourceAttribute(_ attribute: String, value: String) -> String? {
            let decoded = Self.decodeEntities(value)
            if attribute == "srcset" {
                // mediabag 대상: 샌드박스의 쓰기 단계는 srcset 의 후보를 가져오지 못한다 (src 가 대신한다)
                if case .mediaBag = embedding { return decoded.isEmpty ? nil : "" }
                // "그림 1x, 그림 2x": 하나라도 로컬이면 통째로 지운다 (샌드박스에서는 어차피 넣을 수 없다)
                let local = decoded.split(separator: ",").contains { candidate in
                    let url = candidate.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
                    if case .local = PandocResourceFilter.classify(url, baseDirectory: baseDirectory) { return true }
                    return false
                }
                if local { dropped.append(decoded) }
                return local ? "" : nil
            }
            switch resource(decoded) {
            case .keep: return nil
            case .replace(let reference): return "\(attribute)=\"\(reference)\""
            case .remove:
                dropped.append(decoded)
                return ""
            }
        }

        /// 가리키기만 하는 속성: 폴더 밖 로컬 경로면 지운다.
        /// mediabag 대상(DOCX·ODT·EPUB·RTF)에서는 결과 안에서 어차피 닿지 않는 로컬 경로이므로 폴더 안이어도 지운다 (AST 가 작업 폴더 밖을 가리키지 않게).
        mutating func linkAttribute(value: String) -> String? {
            let decoded = Self.decodeEntities(value)
            guard case .local(let url) = PandocResourceFilter.classify(decoded, baseDirectory: baseDirectory) else { return nil }
            if embedding == .dataURI, PandocResourceFilter.root(containing: url, roots: roots) != nil { return nil }
            dropped.append(decoded)
            return ""
        }

        static func unquote(_ value: String) -> String {
            if value.count >= 2, let first = value.first, first == "\"" || first == "'", value.last == first {
                return String(value.dropFirst().dropLast())
            }
            return value
        }

        static let namedEntities: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "sol": "/", "period": ".",
            "colon": ":", "percnt": "%", "num": "#", "quest": "?", "equals": "=", "bsol": "\\", "tab": "\t", "newline": "\n",
        ]

        /// HTML 문자 참조 풀기 (&#46; &#x2e; &period; …)
        static func decodeEntities(_ text: String) -> String {
            guard text.contains("&") else { return text }
            let expression = try! NSRegularExpression(pattern: #"&(#[0-9]+|#[xX][0-9A-Fa-f]+|[A-Za-z]+);?"#)
            let ns = text as NSString
            var output = ""
            var cursor = 0
            for match in expression.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let body = ns.substring(with: match.range(at: 1))
                var decoded: String?
                if body.hasPrefix("#x") || body.hasPrefix("#X") {
                    decoded = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else if body.hasPrefix("#") {
                    decoded = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
                } else {
                    decoded = namedEntities[body.lowercased()]
                }
                guard let decoded else { continue }
                output += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)) + decoded
                cursor = match.range.location + match.range.length
            }
            output += ns.substring(from: cursor)
            return output
        }
    }

    /// 메타데이터 값 안의 글자들 (MetaString, MetaInlines 의 Str·Space, MetaList 의 각 항목 …)
    static func metaStrings(_ value: Any) -> [String] {
        guard let object = value as? [String: Any], let type = object["t"] as? String else {
            if let array = value as? [Any] { return array.flatMap(metaStrings) }
            return []
        }
        switch type {
        case "MetaString":
            return (object["c"] as? String).map { [$0] } ?? []
        case "MetaInlines", "MetaBlocks":
            return [plainText(object["c"] ?? [Any]())]
        case "MetaList":
            return (object["c"] as? [Any] ?? []).flatMap(metaStrings)
        case "MetaMap":
            return (object["c"] as? [String: Any] ?? [:]).values.flatMap(metaStrings)
        default:
            return []
        }
    }

    /// 인라인들을 글자로 (Str, Space, 줄바꿈만)
    static func plainText(_ value: Any) -> String {
        if let array = value as? [Any] { return array.map(plainText).joined() }
        guard let object = value as? [String: Any], let type = object["t"] as? String else { return "" }
        switch type {
        case "Str": return object["c"] as? String ?? ""
        case "Space", "SoftBreak", "LineBreak": return " "
        default: return object["c"].map(plainText) ?? ""
        }
    }
}
