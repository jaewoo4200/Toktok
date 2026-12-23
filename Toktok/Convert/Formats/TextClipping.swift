import AppKit
import Foundation

/// macOS 텍스트 클리핑(.textClipping: Finder 로 글을 끌어 놓으면 생기는 파일) 읽기 (내장 변환, F-31 의 입력).
///
/// 형식은 두 가지다.
/// - 요즘 것: 데이터 포크가 속성 목록이고 "UTI-Data" 사전에 형식별 내용이 들어 있다.
///   키는 public.utf8-plain-text, public.utf16-plain-text, public.utf16-external-plain-text, public.plain-text,
///   com.apple.traditional-mac-plain-text, public.rtf, com.apple.flat-rtfd, public.html, com.apple.webarchive …,
///   값은 Data 또는 String.
/// - 옛것: 데이터 포크는 비어 있고 내용이 리소스 포크(`경로/..namedfork/rsrc`)에 'utf8'·'ut16'(또는 'utxt')·'TEXT'(Mac Roman)·'RTF '
///   리소스로 들어 있다. 고전 리소스 맵(머리말 → 형식 목록 → 참조 목록 → 데이터)을 직접 풀어 읽는다 (망가졌으면 건너뛴다).
/// 두 곳 모두 읽을 것이 없으면 DocumentFormatError.
enum TextClipping {
    struct Contents: Sendable, Equatable {
        var plainText: String?
        var rtf: Data?
        var html: String?

        var isEmpty: Bool { plainText == nil && rtf == nil && html == nil }
    }

    /// 클리핑의 내용. 속성 목록에서 먼저 찾고, 빠진 것은 리소스 포크에서 채운다.
    static func read(_ url: URL) throws -> Contents {
        let name = url.lastPathComponent
        guard FileManager.default.fileExists(atPath: url.path) else { throw DocumentFormatError.unreadable(name) }
        var contents = Contents()
        if let data = try? Data(contentsOf: url), !data.isEmpty, let parsed = propertyListContents(data) {
            contents = parsed
        }
        if contents.plainText == nil || contents.rtf == nil, let fork = try? Data(contentsOf: resourceForkURL(of: url)), !fork.isEmpty,
           let legacy = resourceForkContents(fork) {
            contents.plainText = contents.plainText ?? legacy.plainText
            contents.rtf = contents.rtf ?? legacy.rtf
            contents.html = contents.html ?? legacy.html
        }
        guard !contents.isEmpty else { throw DocumentFormatError.emptyClipping(name) }
        return contents
    }

    /// 가장 알맞은 일반 텍스트: 일반 텍스트 → RTF 를 푼 글 → HTML 을 푼 글. 끝의 NUL 문자는 지운다.
    /// HTML 을 풀 때 WebKit 을 쓰므로 메인 스레드 전용.
    @MainActor
    static func plainText(_ url: URL) throws -> String {
        let contents = try read(url)
        if let text = contents.plainText.map(trimTrailingNULs), !text.isEmpty { return text }
        if let rtf = contents.rtf, let text = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string {
            let trimmed = trimTrailingNULs(text)
            if !trimmed.isEmpty { return trimmed }
        }
        if let html = contents.html, let text = try? DocumentPDFRenderer.attributedString(html: html, baseURL: nil).string {
            // HTML 읽기는 끝에 줄바꿈을 붙인다
            let trimmed = trimTrailingNULs(text).replacingOccurrences(of: #"\n+$"#, with: "", options: .regularExpression)
            if !trimmed.isEmpty { return trimmed }
        }
        throw DocumentFormatError.emptyClipping(url.lastPathComponent)
    }

    static func resourceForkURL(of url: URL) -> URL {
        URL(fileURLWithPath: url.path + "/..namedfork/rsrc")
    }

    static func trimTrailingNULs(_ text: String) -> String {
        var result = text
        while result.hasSuffix("\u{0}") { result.removeLast() }
        return result
    }

    // MARK: - 속성 목록 (요즘 형식)

    /// "UTI-Data" 사전에서 형식별 내용을 꺼낸다. 속성 목록이 아니거나 읽을 것이 없으면 nil.
    static func propertyListContents(_ data: Data) -> Contents? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let items = plist["UTI-Data"] as? [String: Any] ?? plist
        var contents = Contents()

        let textKeys: [(String, (Data) -> String?)] = [
            ("public.utf8-plain-text", { String(data: $0, encoding: .utf8) }),
            ("public.utf16-plain-text", { decodeUTF16($0, defaultBigEndian: false) }),
            ("public.utf16-external-plain-text", { decodeUTF16($0, defaultBigEndian: true) }),
            ("public.plain-text", { String(data: $0, encoding: .utf8) ?? String(data: $0, encoding: .macOSRoman) }),
            ("com.apple.traditional-mac-plain-text", { String(data: $0, encoding: .macOSRoman) }),
            ("NSStringPboardType", { String(data: $0, encoding: .utf8) }),
        ]
        for (key, decode) in textKeys {
            if let text = value(items[key], decode: decode).map(trimTrailingNULs), !text.isEmpty {
                contents.plainText = text
                break
            }
        }

        if let rtf = items["public.rtf"].flatMap(dataValue), !rtf.isEmpty {
            contents.rtf = rtf
        } else if let rtfd = items["com.apple.flat-rtfd"].flatMap(dataValue),
                  let text = NSAttributedString(rtfd: rtfd, documentAttributes: nil),
                  let rtf = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]) {
            contents.rtf = rtf
        }

        if let html = value(items["public.html"], decode: { String(data: $0, encoding: .utf8) ?? DocumentPDFRenderer.decodeText($0) }),
           !html.isEmpty {
            contents.html = html
        } else if let archive = items["com.apple.webarchive"].flatMap(dataValue), let html = webArchiveHTML(archive) {
            contents.html = html
        }

        // 링크만 끌어 놓은 클리핑
        if contents.plainText == nil, contents.rtf == nil, contents.html == nil {
            for key in ["public.url", "public.file-url"] {
                if let text = value(items[key], decode: { String(data: $0, encoding: .utf8) }).map(trimTrailingNULs), !text.isEmpty {
                    contents.plainText = text
                    break
                }
            }
        }
        return contents.isEmpty ? nil : contents
    }

    private static func value(_ raw: Any?, decode: (Data) -> String?) -> String? {
        if let string = raw as? String { return string }
        if let data = raw as? Data { return decode(data) }
        return nil
    }

    private static func dataValue(_ raw: Any) -> Data? {
        if let data = raw as? Data { return data }
        if let string = raw as? String { return Data(string.utf8) }
        return nil
    }

    /// 웹 아카이브(속성 목록)의 주 리소스 → HTML 문자열
    private static func webArchiveHTML(_ data: Data) -> String? {
        guard let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let main = archive["WebMainResource"] as? [String: Any],
              let body = main["WebResourceData"] as? Data else { return nil }
        if let name = main["WebResourceTextEncodingName"] as? String {
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cfEncoding != kCFStringEncodingInvalidId {
                let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
                if let text = String(data: body, encoding: encoding) { return text }
            }
        }
        return DocumentPDFRenderer.decodeText(body)
    }

    /// UTF-16: BOM 이 있으면 그것을 따르고, 없으면 기본 바이트 순서로 (붙여넣기 판의 public.utf16-plain-text 는 이 Mac 의 순서 = little endian)
    static func decodeUTF16(_ data: Data, defaultBigEndian: Bool) -> String? {
        let bytes = [UInt8](data.prefix(2))
        if bytes == [0xFE, 0xFF] || bytes == [0xFF, 0xFE] { return String(data: data, encoding: .utf16) }
        return String(data: data, encoding: defaultBigEndian ? .utf16BigEndian : .utf16LittleEndian)
    }

    // MARK: - 리소스 포크 (옛 형식)

    /// 리소스 포크의 내용. 일반 텍스트는 'utf8' → 'ut16'/'utxt' → 'TEXT' 순으로 고른다.
    static func resourceForkContents(_ data: Data) -> Contents? {
        let resources = parseResourceFork(data)
        guard !resources.isEmpty else { return nil }
        var contents = Contents()
        if let utf8 = resources["utf8"]?.first, let text = String(data: utf8, encoding: .utf8) {
            contents.plainText = trimTrailingNULs(text)
        } else if let utf16 = resources["ut16"]?.first ?? resources["utxt"]?.first, let text = decodeUTF16Guessing(utf16) {
            contents.plainText = trimTrailingNULs(text)
        } else if let classic = resources["TEXT"]?.first {
            contents.plainText = (String(data: classic, encoding: .utf8) ?? String(data: classic, encoding: .macOSRoman)).map(trimTrailingNULs)
        }
        if contents.plainText?.isEmpty == true { contents.plainText = nil }
        if let rtf = resources["RTF "]?.first, !rtf.isEmpty { contents.rtf = rtf }
        return contents.isEmpty ? nil : contents
    }

    /// BOM 이 없는 리소스 UTF-16 은 바이트 순서를 모른다: 두 순서로 풀어 보고 흔한 글자(ASCII·한글·한자·가나)가 더 많은 쪽
    private static func decodeUTF16Guessing(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(2))
        if bytes == [0xFE, 0xFF] || bytes == [0xFF, 0xFE] { return String(data: data, encoding: .utf16) }
        let candidates = [String(data: data, encoding: .utf16BigEndian), String(data: data, encoding: .utf16LittleEndian)].compactMap { $0 }
        func score(_ text: String) -> Int {
            text.unicodeScalars.reduce(0) { total, scalar in
                switch scalar.value {
                case 0x09, 0x0A, 0x0D, 0x20...0x7E, 0xA0...0x17F, 0x3000...0x30FF, 0x4E00...0x9FFF, 0xAC00...0xD7A3: return total + 1
                default: return total
                }
            }
        }
        return candidates.max { score($0) < score($1) }
    }

    /// 고전 Mac 리소스 맵 풀기 → 형식(4글자) → 리소스 데이터들 (참조 목록 순서).
    ///
    /// 머리말 16바이트: 데이터 시작, 맵 시작, 데이터 길이, 맵 길이 (모두 big endian UInt32).
    /// 맵: 머리말 사본 16 + 다음 맵 4 + 파일 번호 2 + 속성 2, 그다음 형식 목록 위치(맵 기준) 2, 이름 목록 위치 2.
    /// 형식 목록: (형식 수 - 1) 2, 그리고 형식마다 [형식 4, (개수 - 1) 2, 참조 목록 위치(형식 목록 기준) 2].
    /// 참조: [ID 2, 이름 위치 2, 속성 1 + 데이터 위치 3(데이터 시작 기준), 예약 4]. 데이터: 길이 4 + 내용.
    /// 범위를 벗어나는 항목은 버린다.
    static func parseResourceFork(_ data: Data) -> [String: [Data]] {
        let bytes = [UInt8](data)
        func u16(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 2 <= bytes.count else { return nil }
            return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }
        func u32(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            return Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
        }
        guard let dataStart = u32(0), let mapStart = u32(4),
              let typeListRelative = u16(mapStart + 24) else { return [:] }
        let typeList = mapStart + typeListRelative
        guard let typeCountMinusOne = u16(typeList) else { return [:] }
        let typeCount = typeCountMinusOne == 0xFFFF ? 0 : typeCountMinusOne + 1
        var result: [String: [Data]] = [:]
        for typeIndex in 0..<min(typeCount, 1024) {
            let entry = typeList + 2 + typeIndex * 8
            guard entry + 8 <= bytes.count, let countMinusOne = u16(entry + 4), let referenceRelative = u16(entry + 6) else { break }
            let type = String(bytes: bytes[entry..<(entry + 4)], encoding: .macOSRoman) ?? ""
            let references = typeList + referenceRelative
            for referenceIndex in 0..<min(countMinusOne + 1, 4096) {
                let reference = references + referenceIndex * 12
                guard let packed = u32(reference + 4) else { break }
                let start = dataStart + (packed & 0x00FF_FFFF)
                guard let length = u32(start), start + 4 + length <= bytes.count else { continue }
                result[type, default: []].append(Data(bytes[(start + 4)..<(start + 4 + length)]))
            }
        }
        return result
    }
}
