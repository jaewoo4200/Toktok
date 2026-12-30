import Foundation

/// 파일의 큰 분류. 변환·도구 액션의 적용 가능 판정(ConversionRules)에 쓴다.
/// 앱 어댑터가 UTType 적합성(public.image, public.movie …)으로 정하고, 모르는 형식은 `.other` 다.
public enum MediaFamily: String, Sendable, Codable, CaseIterable, Hashable {
    case image
    case pdf
    /// 텍스트 계열 문서 (TXT, RTF, DOCX, HTML, Markdown, EPUB, Pages, HWP …)
    case document
    /// 프레젠테이션 (PPTX, PPT, Keynote, ODP)
    case presentation
    /// 스프레드시트·표 (XLSX, XLS, ODS, Numbers, CSV, TSV)
    case spreadsheet
    /// 자막 (SRT, VTT)
    case subtitle
    case video
    case audio
    case archive
    /// 패키지가 아닌 보통 폴더
    case folder
    case other
}

/// 변환 엔진이 아는 구체 형식. 확장자와 UTType 식별자 양쪽에서 알아낸다 (UTType 자체는 앱 어댑터가 다룬다. Core 는 Foundation 만 쓴다).
public enum FileFormat: String, Sendable, Codable, CaseIterable, Hashable {
    // 이미지 (svg 는 읽기만: NSImage 로 래스터화, cameraRaw 는 ImageIO 가 읽는 카메라 RAW 들)
    case heic, png, jpeg, webp, tiff, gif, bmp, avif, svg, cameraRaw
    // 문서
    case pdf, docx, doc, rtf, rtfd, html, txt, markdown, odt, webarchive, epub, pages, textClipping, hwp, hwpx
    // 프레젠테이션
    case pptx, ppt, keynote, odp
    // 스프레드시트
    case xlsx, xls, ods, numbers, csv, tsv
    // 자막
    case srt, vtt
    // 영상
    case mov, mp4, m4v, mkv, webm, avi, wmv
    // 음성
    case mp3, m4a, wav, aiff, flac, aac, ogg, opus, wma
    // 압축 (gzip 은 파일 하나를 감싼 .gz, tarGzip 은 .tar.gz/.tgz)
    case zip, tar, tarGzip, gzip, rar, sevenZip

    public var family: MediaFamily {
        switch self {
        case .heic, .png, .jpeg, .webp, .tiff, .gif, .bmp, .avif, .svg, .cameraRaw: return .image
        case .pdf: return .pdf
        case .docx, .doc, .rtf, .rtfd, .html, .txt, .markdown, .odt, .webarchive, .epub, .pages, .textClipping, .hwp, .hwpx: return .document
        case .pptx, .ppt, .keynote, .odp: return .presentation
        case .xlsx, .xls, .ods, .numbers, .csv, .tsv: return .spreadsheet
        case .srt, .vtt: return .subtitle
        case .mov, .mp4, .m4v, .mkv, .webm, .avi, .wmv: return .video
        case .mp3, .m4a, .wav, .aiff, .flac, .aac, .ogg, .opus, .wma: return .audio
        case .zip, .tar, .tarGzip, .gzip, .rar, .sevenZip: return .archive
        }
    }

    /// 출력 파일 이름에 붙이는 대표 확장자
    public var preferredExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .markdown: return "md"
        case .keynote: return "key"
        case .tarGzip: return "tar.gz"
        case .gzip: return "gz"
        case .sevenZip: return "7z"
        case .cameraRaw: return "dng"
        default: return rawValue
        }
    }

    /// 결과가 폴더(패키지)인 형식
    public var isPackage: Bool { self == .rtfd }

    /// 사용자에게 보이는 이름
    public var displayName: String {
        switch self {
        case .heic: return "HEIC"
        case .png: return "PNG"
        case .jpeg: return "JPG"
        case .webp: return "WebP"
        case .tiff: return "TIFF"
        case .gif: return "GIF"
        case .bmp: return "BMP"
        case .pdf: return "PDF"
        case .docx: return "DOCX"
        case .doc: return "DOC"
        case .rtf: return "RTF"
        case .rtfd: return "RTFD"
        case .html: return "HTML"
        case .txt: return "TXT"
        case .markdown: return "Markdown"
        case .odt: return "ODT"
        case .webarchive: return "웹 아카이브"
        case .mov: return "MOV"
        case .mp4: return "MP4"
        case .m4v: return "M4V"
        case .mkv: return "MKV"
        case .webm: return "WebM"
        case .avi: return "AVI"
        case .mp3: return "MP3"
        case .m4a: return "M4A"
        case .wav: return "WAV"
        case .aiff: return "AIFF"
        case .flac: return "FLAC"
        case .aac: return "AAC"
        case .avif: return "AVIF"
        case .svg: return "SVG"
        case .cameraRaw: return "RAW"
        case .epub: return "EPUB"
        case .pages: return "Pages"
        case .textClipping: return "텍스트 클리핑"
        case .hwp: return "HWP"
        case .hwpx: return "HWPX"
        case .pptx: return "PPTX"
        case .ppt: return "PPT"
        case .keynote: return "Keynote"
        case .odp: return "ODP"
        case .xlsx: return "XLSX"
        case .xls: return "XLS"
        case .ods: return "ODS"
        case .numbers: return "Numbers"
        case .csv: return "CSV"
        case .tsv: return "TSV"
        case .srt: return "SRT"
        case .vtt: return "VTT"
        case .wmv: return "WMV"
        case .ogg: return "OGG"
        case .opus: return "Opus"
        case .wma: return "WMA"
        case .zip: return "ZIP"
        case .tar: return "TAR"
        case .tarGzip: return "TAR.GZ"
        case .gzip: return "GZ"
        case .rar: return "RAR"
        case .sevenZip: return "7Z"
        }
    }

    /// 확장자로 판정 (대소문자 무시, 앞의 점 허용). 모르는 확장자는 nil.
    public init?(fileExtension: String) {
        var ext = fileExtension.lowercased()
        if ext.hasPrefix(".") { ext.removeFirst() }
        guard let format = Self.byExtension[ext] else { return nil }
        self = format
    }

    /// UTType 식별자로 판정 (예: "public.jpeg"). 모르는 식별자는 nil.
    public init?(typeIdentifier: String) {
        guard let format = Self.byTypeIdentifier[typeIdentifier.lowercased()] else { return nil }
        self = format
    }

    /// 식별자가 있으면 식별자로, 없거나 모르면 확장자로 판정한다.
    /// 여러 형식이 함께 쓰는 식별자(public.plain-text, org.xiph.ogg-audio 등)는 확장자가 더 구체적이면 확장자를 따른다 (.srt 가 plain-text, .opus 가 ogg 로 나오는 경우).
    public init?(typeIdentifier: String?, fileExtension: String) {
        let byExtension = FileFormat(fileExtension: fileExtension)
        if let typeIdentifier, let format = FileFormat(typeIdentifier: typeIdentifier) {
            if Self.ambiguousIdentifiers.contains(typeIdentifier.lowercased()), let byExtension {
                self = byExtension
            } else {
                self = format
            }
        } else if let byExtension {
            self = byExtension
        } else {
            return nil
        }
    }

    /// 파일 이름 전체로 판정: ".tar.gz" 처럼 두 겹 확장자를 먼저 본다.
    public init?(typeIdentifier: String?, fileName: String) {
        let lowered = fileName.lowercased()
        if let compound = Self.compoundExtensions.first(where: { lowered.hasSuffix(".\($0.key)") && lowered.count > $0.key.count + 1 }) {
            self = compound.value
            return
        }
        self.init(typeIdentifier: typeIdentifier, fileExtension: FileNaming.split(fileName).extension)
    }

    /// 두 겹 확장자 → 형식
    static let compoundExtensions: [String: FileFormat] = ["tar.gz": .tarGzip]

    /// 여러 형식이 같이 쓰는 UTType 식별자
    private static let ambiguousIdentifiers: Set<String> = [
        "public.plain-text", "public.utf8-plain-text", "public.text", "org.xiph.ogg-audio", "org.xiph.ogg", "public.xml",
    ]

    /// 이 형식을 뜻하는 확장자들 (대표 확장자가 첫 번째)
    public var fileExtensions: [String] {
        switch self {
        case .heic: return ["heic", "heif", "heics"]
        case .jpeg: return ["jpg", "jpeg", "jpe"]
        case .tiff: return ["tiff", "tif"]
        case .markdown: return ["md", "markdown", "mdown"]
        case .html: return ["html", "htm", "xhtml"]
        case .aiff: return ["aiff", "aif"]
        case .mp4: return ["mp4", "mpeg4"]
        case .svg: return ["svg"]
        case .cameraRaw: return ["dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2", "srw", "pef", "crw", "nrw"]
        case .textClipping: return ["textClipping"]
        case .keynote: return ["key"]
        case .tarGzip: return ["tar.gz", "tgz"]
        case .gzip: return ["gz", "gzip"]
        case .sevenZip: return ["7z"]
        case .vtt: return ["vtt", "webvtt"]
        case .ogg: return ["ogg", "oga"]
        default: return [rawValue]
        }
    }

    private static let byExtension: [String: FileFormat] = {
        var table: [String: FileFormat] = [:]
        for format in FileFormat.allCases {
            for ext in format.fileExtensions.map({ $0.lowercased() }) where table[ext] == nil {
                table[ext] = format
            }
        }
        return table
    }()

    /// UTType 식별자 → 형식. 동적 식별자(dyn.…)는 넣지 않는다; 그런 파일은 확장자로 떨어진다.
    private static let byTypeIdentifier: [String: FileFormat] = [
        "public.heic": .heic, "public.heif": .heic, "public.heics": .heic,
        "public.png": .png,
        "public.jpeg": .jpeg,
        "org.webmproject.webp": .webp, "public.webp": .webp,
        "public.tiff": .tiff,
        "com.compuserve.gif": .gif,
        "com.microsoft.bmp": .bmp,
        "com.adobe.pdf": .pdf,
        "org.openxmlformats.wordprocessingml.document": .docx,
        "com.microsoft.word.doc": .doc,
        "public.rtf": .rtf,
        "com.apple.rtfd": .rtfd,
        "public.html": .html,
        "public.plain-text": .txt, "public.utf8-plain-text": .txt, "public.text": .txt,
        "net.daringfireball.markdown": .markdown,
        "org.oasis-open.opendocument.text": .odt,
        "com.apple.webarchive": .webarchive,
        "com.apple.quicktime-movie": .mov,
        "public.mpeg-4": .mp4,
        "com.apple.m4v-video": .m4v,
        "org.matroska.mkv": .mkv,
        "org.webmproject.webm": .webm,
        "public.avi": .avi,
        "public.mp3": .mp3,
        "com.apple.m4a-audio": .m4a, "public.mpeg-4-audio": .m4a,
        "com.microsoft.waveform-audio": .wav,
        "public.aiff-audio": .aiff, "public.aifc-audio": .aiff,
        "org.xiph.flac": .flac,
        "public.aac-audio": .aac,
        "public.zip-archive": .zip, "com.pkware.zip-archive": .zip,
        "public.avif": .avif,
        "public.svg-image": .svg,
        "com.adobe.raw-image": .cameraRaw, "com.canon.cr2-raw-image": .cameraRaw, "com.canon.cr3-raw-image": .cameraRaw,
        "com.nikon.raw-image": .cameraRaw, "com.sony.arw-raw-image": .cameraRaw, "com.fuji.raw-image": .cameraRaw,
        "org.idpf.epub-container": .epub,
        "com.apple.iwork.pages.sffpages": .pages, "com.apple.iwork.pages.pages": .pages,
        "com.apple.finder.textclipping": .textClipping,
        "org.openxmlformats.presentationml.presentation": .pptx,
        "com.microsoft.powerpoint.ppt": .ppt,
        "com.apple.iwork.keynote.sffkey": .keynote, "com.apple.iwork.keynote.key": .keynote,
        "org.oasis-open.opendocument.presentation": .odp,
        "org.openxmlformats.spreadsheetml.sheet": .xlsx,
        "com.microsoft.excel.xls": .xls,
        "org.oasis-open.opendocument.spreadsheet": .ods,
        "com.apple.iwork.numbers.sffnumbers": .numbers, "com.apple.iwork.numbers.numbers": .numbers,
        "public.comma-separated-values-text": .csv,
        "public.tab-separated-values-text": .tsv,
        "org.w3.webvtt": .vtt,
        "com.microsoft.windows-media-wmv": .wmv,
        "org.xiph.ogg-audio": .ogg, "org.xiph.ogg": .ogg,
        "org.xiph.opus": .opus,
        "com.microsoft.windows-media-wma": .wma,
        "public.tar-archive": .tar,
        "org.gnu.gnu-zip-tar-archive": .tarGzip,
        "org.gnu.gnu-zip-archive": .gzip,
        "com.rarlab.rar-archive": .rar,
        "org.7-zip.7-zip-archive": .sevenZip,
    ]
}

/// 변환·도구 액션이 보는 파일 한 개의 요약. 앱 어댑터가 URL 과 UTType 으로 만들어 Core 에 넘긴다.
public struct FileDescriptor: Sendable, Hashable {
    /// 마지막 경로 요소 (확장자 포함)
    public var name: String
    /// 패키지가 아닌 보통 폴더
    public var isDirectory: Bool
    /// 아는 형식이면 그 형식
    public var format: FileFormat?
    /// 큰 분류. 형식을 알면 형식에서, 폴더면 `.folder`, 그 밖에는 어댑터가 UTType 적합성으로 넘긴 값(모르면 `.other`).
    public var family: MediaFamily

    public init(name: String, isDirectory: Bool = false, format: FileFormat? = nil, family: MediaFamily? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.format = isDirectory ? nil : format
        if isDirectory {
            self.family = .folder
        } else if let format {
            self.family = format.family
        } else {
            self.family = family ?? .other
        }
    }

    /// 확장자를 뺀 이름
    public var baseName: String { FileNaming.split(name).base }
    /// 확장자 (점 없이, 없으면 빈 문자열)
    public var fileExtension: String { FileNaming.split(name).extension }
}
