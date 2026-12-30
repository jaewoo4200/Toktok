import Foundation

/// 변환을 실제로 하는 백엔드의 종류. 구현은 앱 어댑터(Toktok/Convert/Backends)에 있고, Core 는 무엇을 무엇으로 바꾸는지와 경로 고르기만 안다.
/// 선언 순서가 비용이 같을 때의 우선순위다 (내장이 먼저).
public enum ConverterKind: String, CaseIterable, Sendable, Hashable, Codable {
    /// ImageIO·NSImage (이미지 읽기/쓰기, 이미지 → PDF)
    case imageIO
    /// PDFKit (PDF → 이미지/텍스트/Markdown/HTML/PPTX/XLSX)
    case pdfKit
    /// AVFoundation·afconvert (QuickTime 계열 영상, 음성)
    case avFoundation
    /// macOS textutil (TXT/RTF/HTML/DOC/DOCX/ODT/웹 아카이브)
    case textutil
    /// 톡톡 내장 변환기 (CSV/TSV, SRT/VTT, Markdown↔HTML, EPUB, XLSX 읽기/쓰기, 문서 → PDF 렌더링, 텍스트 클리핑)
    case builtinText
    /// WebKit 과 빠른 보기 (웹 문서, PPTX·PPT·XLS → PDF)
    case webKit
    /// ditto·zip·tar·gzip (압축 형식 바꾸기)
    case archiver
    case ffmpeg
    /// WebP 인코더 (libwebp)
    case cwebp
    case imageMagick
    case pandoc
    case libreOffice
    case pages
    case numbers
    case keynote
    /// The Unarchiver 명령행 (RAR, 7z 등 풀기)
    case unar
    /// 한글 문서 읽기·쓰기 (HWP, HWPX)
    case rhwp

    /// macOS 에 들어 있어 설치가 필요 없는지
    public var isBuiltin: Bool {
        switch self {
        case .imageIO, .pdfKit, .avFoundation, .textutil, .builtinText, .webKit, .archiver: return true
        default: return false
        }
    }

    public var displayName: String {
        switch self {
        case .imageIO: return "ImageIO"
        case .pdfKit: return "PDFKit"
        case .avFoundation: return "AVFoundation"
        case .textutil: return "textutil"
        case .builtinText: return "톡톡 내장"
        case .webKit: return "WebKit·빠른 보기"
        case .archiver: return "ditto·tar"
        case .ffmpeg: return "ffmpeg"
        case .cwebp: return "cwebp"
        case .imageMagick: return "ImageMagick"
        case .pandoc: return "pandoc"
        case .libreOffice: return "LibreOffice"
        case .pages: return "Pages"
        case .numbers: return "Numbers"
        case .keynote: return "Keynote"
        case .unar: return "unar"
        case .rhwp: return "rhwp"
        }
    }

    /// 설치 안내 (터미널에 붙여 넣을 명령 또는 문장). 내장은 nil.
    public var installHint: String? {
        switch self {
        case .imageIO, .pdfKit, .avFoundation, .textutil, .builtinText, .webKit, .archiver: return nil
        case .ffmpeg: return "brew install ffmpeg"
        case .cwebp: return "brew install webp"
        case .imageMagick: return "brew install imagemagick"
        case .pandoc: return "brew install pandoc"
        case .libreOffice: return "brew install --cask libreoffice"
        case .pages: return "App Store 에서 Pages 설치"
        case .numbers: return "App Store 에서 Numbers 설치"
        case .keynote: return "App Store 에서 Keynote 설치"
        case .unar: return "brew install unar"
        case .rhwp: return "github.com/edwardkim/rhwp/releases 에서 받아 /usr/local/bin 에 넣기"
        }
    }
}

/// 형식 하나를 다른 형식 하나로 바꾸는 변환기의 능력 (그래프의 간선).
public struct ConversionEdge: Sendable, Hashable {
    public var from: FileFormat
    public var to: FileFormat
    public var converter: ConverterKind
    /// 낮을수록 좋다 (품질·속도). 내장 직접 변환이 대략 10.
    public var cost: Int
    /// 사용자에게 보일 품질 안내 ("텍스트만" 등)
    public var note: String?
    /// 결과를 다시 다음 변환의 입력으로 써도 되는지. 그림으로 그려 내는 변환(이미지 → PDF, PDF → 이미지 폴더)은 마지막 단계로만 쓴다.
    public var chainable: Bool

    public init(from: FileFormat, to: FileFormat, converter: ConverterKind, cost: Int, note: String? = nil, chainable: Bool = true) {
        self.from = from
        self.to = to
        self.converter = converter
        self.cost = cost
        self.note = note
        self.chainable = chainable
    }
}

/// 입력 형식에서 대상 형식까지의 변환 단계들
public struct ConversionRoute: Sendable, Hashable {
    public var steps: [ConversionEdge]

    public init(steps: [ConversionEdge]) {
        self.steps = steps
    }

    public var cost: Int { steps.reduce(0) { $0 + $1.cost } }
    /// 쓰는 변환기들 (단계 순, 중복 없음)
    public var converters: [ConverterKind] {
        var seen: [ConverterKind] = []
        for step in steps where !seen.contains(step.converter) { seen.append(step.converter) }
        return seen
    }
    /// 단계들의 품질 안내 (중복 없음)
    public var notes: [String] {
        var seen: [String] = []
        for note in steps.compactMap(\.note) where !seen.contains(note) { seen.append(note) }
        return seen
    }

    /// `index` 번째 단계가 만든 문서에 든 그림이 뒤따르는 단계를 거쳐 끝까지 남는지.
    /// Markdown 과 텍스트에는 그림을 담을 수 없고, 내장 EPUB 읽기·쓰기와 textutil 의 HTML 읽기는 그림을 옮기지 않는다.
    public func keepsPictures(after index: Int) -> Bool {
        steps.dropFirst(index + 1).allSatisfy { step in
            switch (step.converter, step.from, step.to) {
            case (_, _, .markdown), (_, _, .txt), (.builtinText, _, .epub), (.builtinText, .epub, _), (.textutil, .html, _): return false
            default: return true
            }
        }
    }
}

/// 변환 메뉴의 대상 하나. 사용할 수 없으면 무엇을 설치하면 되는지 알려 준다.
public struct ConversionOption: Sendable, Hashable {
    public var target: FileFormat
    public var isAvailable: Bool
    /// 사용할 수 없을 때 설치하면 되는 변환기들 (가장 싼 경로 기준)
    public var missing: [ConverterKind]
    /// 고른 경로의 품질 안내 (첫 입력 기준)
    public var note: String?

    public init(target: FileFormat, isAvailable: Bool, missing: [ConverterKind] = [], note: String? = nil) {
        self.target = target
        self.isAvailable = isAvailable
        self.missing = missing
        self.note = note
    }
}

/// 변환 경로 고르기 (SPEC F-31). 값 입력 → 값 출력.
///
/// 규칙:
/// - 직접 변환이 없으면 다른 형식을 거친다 (최대 `maxSteps` 단계). 비용 합이 가장 작은 경로, 같으면 단계가 적은 쪽, 그다음 변환기 선언 순.
/// - 중간 단계는 `chainable` 인 간선만 쓴다. 같은 형식을 두 번 지나지 않는다.
/// - `available` 에 없는 변환기는 쓰지 않는다. `idealRoute` 는 모든 변환기가 있다고 치고 고른다 (설치 안내용).
public struct ConversionPlanner: Sendable {
    public var edges: [ConversionEdge]
    public var available: Set<ConverterKind>
    public var maxSteps: Int

    private let outgoing: [FileFormat: [ConversionEdge]]

    public init(edges: [ConversionEdge] = ConversionCatalog.edges, available: Set<ConverterKind>, maxSteps: Int = 3) {
        self.edges = edges
        self.available = available
        self.maxSteps = maxSteps
        outgoing = Dictionary(grouping: edges, by: \.from)
    }

    /// 사용 가능한 변환기만으로 가장 좋은 경로
    public func route(from: FileFormat, to: FileFormat) -> ConversionRoute? {
        routes(from: from, to: to, limit: 1).first
    }

    /// 사용 가능한 변환기만으로 좋은 순서의 경로들 (변환기 조합이 서로 다른 것만, 최대 `limit` 개). 앞 경로가 실패하면 다음 경로로 다시 시도하는 데 쓴다.
    public func routes(from: FileFormat, to: FileFormat, limit: Int = 3) -> [ConversionRoute] {
        candidates(from: from, to: to, allowed: available, limit: limit)
    }

    /// 모든 변환기가 있다고 칠 때의 가장 좋은 경로. 새로 설치할 변환기가 적은 경로를 먼저 고른다 (설치 안내가 최소가 되게).
    public func idealRoute(from: FileFormat, to: FileFormat) -> ConversionRoute? {
        candidates(from: from, to: to, allowed: Set(ConverterKind.allCases), limit: 1, penalized: true).first
    }

    /// 메뉴에 보일 대상들 (SPEC F-31: 입력 유형에 맞는 출력 형식).
    /// - 모든 입력이 형식을 알아야 하고, 대상은 각 입력의 메뉴 대상(ConversionCatalog.menuTargets)의 교집합이다 (첫 입력의 순서).
    /// - 모든 입력이 이미 그 형식이면 뺀다 ("A → A" 숨김). 일부만 그 형식이면 남기고, 그 파일은 실행 때 건너뛴다.
    /// - 이미 그 형식인 파일을 뺀 모든 입력에 경로가 있어야 사용 가능. 하나라도 없으면 비활성 + 설치할 변환기.
    /// - 도구를 다 설치해도 경로가 없는 대상은 보이지 않는다.
    public func options(for files: [FileDescriptor]) -> [ConversionOption] {
        let formats = files.map(\.format)
        guard !formats.isEmpty, !files.contains(where: \.isDirectory) else { return [] }
        let known = formats.compactMap { $0 }
        guard known.count == formats.count, let first = known.first else { return [] }
        let others = known.dropFirst().map { Set(ConversionCatalog.menuTargets(for: $0)) }
        let targets = ConversionCatalog.menuTargets(for: first).filter { target in others.allSatisfy { $0.contains(target) } }
        // 입력 형식마다 한 번만 그래프를 펼친다
        let distinct = Array(Set(known)).sorted { $0.rawValue < $1.rawValue }
        let everything = Set(ConverterKind.allCases)
        var usable: [FileFormat: [FileFormat: ConversionRoute]] = [:]
        var ideal: [FileFormat: [FileFormat: ConversionRoute]] = [:]
        for source in distinct {
            usable[source] = bestRoutes(from: source, allowed: available, penalized: false)
            ideal[source] = bestRoutes(from: source, allowed: everything, penalized: true)
        }
        var options: [ConversionOption] = []
        for target in targets {
            let sources = distinct.filter { $0 != target }
            guard !sources.isEmpty else { continue }
            var missing: [ConverterKind] = []
            var reachable = true
            var isAvailable = true
            for source in sources {
                if usable[source]?[target] != nil { continue }
                isAvailable = false
                guard let route = ideal[source]?[target] else {
                    reachable = false
                    break
                }
                for kind in route.converters where !available.contains(kind) && !missing.contains(kind) {
                    missing.append(kind)
                }
            }
            guard reachable else { continue }
            let noteSource = known.first { $0 != target } ?? first
            let chosen = isAvailable ? usable[noteSource]?[target] : ideal[noteSource]?[target]
            let note = chosen.flatMap { $0.notes.isEmpty ? nil : $0.notes.joined(separator: ", ") }
            options.append(ConversionOption(target: target, isAvailable: isAvailable, missing: missing, note: note))
        }
        return options
    }

    // MARK: - 경로 탐색

    private func candidates(
        from: FileFormat, to: FileFormat, allowed: Set<ConverterKind>, limit: Int, penalized: Bool = false
    ) -> [ConversionRoute] {
        guard from != to, limit > 0 else { return [] }
        let better = comparator(penalized: penalized)
        let found = explore(from: from, allowed: allowed, target: to, keepPerNode: 4, isBetter: better)[to] ?? []
        // 같은 변환기들만 쓰는 경로는 하나만 (다시 시도할 가치가 없다)
        var seen: Set<Set<ConverterKind>> = []
        var result: [ConversionRoute] = []
        for route in found.sorted(by: better) where seen.insert(Set(route.converters)).inserted {
            result.append(route)
            if result.count == limit { break }
        }
        return result
    }

    /// 모든 형식까지의 가장 좋은 경로 하나씩
    private func bestRoutes(from: FileFormat, allowed: Set<ConverterKind>, penalized: Bool) -> [FileFormat: ConversionRoute] {
        let better = comparator(penalized: penalized)
        return explore(from: from, allowed: allowed, target: nil, keepPerNode: penalized ? 3 : 1, isBetter: better)
            .compactMapValues { $0.min(by: better) }
    }

    /// 경로 비교. `penalized` 면 지금 없는 변환기 수가 적은 경로가 먼저 (그다음 비용).
    private func comparator(penalized: Bool) -> (ConversionRoute, ConversionRoute) -> Bool {
        guard penalized else { return Self.isBetter }
        let available = available
        return { a, b in
            let ma = Set(a.converters).subtracting(available).count
            let mb = Set(b.converters).subtracting(available).count
            if ma != mb { return ma < mb }
            return Self.isBetter(a, b)
        }
    }

    /// 단계 수를 하나씩 늘리며 경로를 펼친다 (형식 ~60, 간선 ~1000, 최대 3 단계).
    /// 같은 형식에 같은 단계 수로 도착한 부분 경로는 좋은 순으로 `keepPerNode` 개만 남겨 폭발을 막는다 (가장 싼 경로는 1 개만 남겨도 찾는다).
    /// `target` 을 주면 그 형식에 닿는 경로만 모은다.
    private func explore(
        from: FileFormat, allowed: Set<ConverterKind>, target: FileFormat?, keepPerNode: Int,
        isBetter: (ConversionRoute, ConversionRoute) -> Bool
    ) -> [FileFormat: [ConversionRoute]] {
        var found: [FileFormat: [ConversionRoute]] = [:]
        var frontier: [ConversionRoute] = [ConversionRoute(steps: [])]
        for _ in 0..<maxSteps {
            var next: [FileFormat: [ConversionRoute]] = [:]
            for partial in frontier {
                if let last = partial.steps.last, !last.chainable { continue }
                let here = partial.steps.last?.to ?? from
                for edge in outgoing[here] ?? [] where allowed.contains(edge.converter) {
                    // 같은 형식을 두 번 지나지 않는다 (출발 형식 포함)
                    if edge.to == from || partial.steps.contains(where: { $0.to == edge.to }) { continue }
                    // 슬라이드를 PDF 로 그렸다가 다시 PPTX 로 담으면 고칠 수 없는 그림이 된다: 원본이 PDF 일 때만
                    if edge.from == .pdf, edge.to == .pptx, !partial.steps.isEmpty { continue }
                    let extended = ConversionRoute(steps: partial.steps + [edge])
                    if target == nil || edge.to == target {
                        found[edge.to, default: []].append(extended)
                    }
                    if edge.to != target, edge.chainable {
                        next[edge.to, default: []].append(extended)
                    }
                }
            }
            frontier = next.values.flatMap { routes in
                // 변환기 조합마다 가장 좋은 것, 그중 앞의 몇 개
                var seen: Set<Set<ConverterKind>> = []
                return routes.sorted(by: isBetter)
                    .filter { seen.insert(Set($0.converters)).inserted }
                    .prefix(keepPerNode)
            }
        }
        return found
    }

    private static func isBetter(_ a: ConversionRoute, _ b: ConversionRoute) -> Bool {
        if a.cost != b.cost { return a.cost < b.cost }
        if a.steps.count != b.steps.count { return a.steps.count < b.steps.count }
        let ra = a.steps.map { ConverterKind.allCases.firstIndex(of: $0.converter) ?? 0 }
        let rb = b.steps.map { ConverterKind.allCases.firstIndex(of: $0.converter) ?? 0 }
        if ra != rb { return ra.lexicographicallyPrecedes(rb) }
        let fa = a.steps.map(\.to.rawValue)
        let fb = b.steps.map(\.to.rawValue)
        return fa.lexicographicallyPrecedes(fb)
    }
}

/// 변환기별 능력표와 입력 유형별 메뉴 대상 (Tangerine 공개 지원 목록 범위: tangerineformac.com).
public enum ConversionCatalog {
    // MARK: - 형식 묶음

    /// ImageIO 가 읽는 래스터 이미지 (+ NSImage 로 그리는 SVG)
    public static let readableImages: [FileFormat] = [.jpeg, .png, .heic, .tiff, .bmp, .gif, .webp, .avif, .cameraRaw, .svg]
    /// ImageIO 가 쓰는 이미지 (이 Mac 에서 실제로 쓸 수 있는지는 앱이 한 번 더 확인한다)
    public static let imageIOWritable: [FileFormat] = [.jpeg, .png, .heic, .tiff, .bmp, .gif, .avif]
    /// AVFoundation 이 읽는 영상
    public static let quickTimeVideo: [FileFormat] = [.mov, .mp4, .m4v]
    /// AVFoundation·afconvert 가 읽는 음성
    public static let coreAudioReadable: [FileFormat] = [.mp3, .m4a, .wav, .aiff, .aac, .flac]
    public static let allVideo: [FileFormat] = [.mp4, .mov, .m4v, .mkv, .webm, .avi, .wmv]
    public static let allAudio: [FileFormat] = [.mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .wma, .aac]
    /// textutil 이 읽고 쓰는 형식
    public static let textutilFormats: [FileFormat] = [.txt, .rtf, .rtfd, .html, .doc, .docx, .odt, .webarchive]
    public static let presentations: [FileFormat] = [.pptx, .ppt, .keynote, .odp]
    public static let spreadsheets: [FileFormat] = [.xlsx, .xls, .ods, .numbers, .csv, .tsv]
    /// 다시 묶을 수 있는 압축 형식
    public static let packableArchives: [FileFormat] = [.zip, .tar, .tarGzip]

    // MARK: - 메뉴 대상

    /// 입력 형식 하나에 대해 변환 메뉴에 보일 대상 (표시 순서). 경로가 실제로 있는지는 ConversionPlanner 가 본다.
    public static func menuTargets(for format: FileFormat) -> [FileFormat] {
        switch format.family {
        case .image:
            var targets: [FileFormat] = [.jpeg, .png, .webp, .heic, .tiff, .avif, .bmp, .pdf]
            // 움직이는 GIF 는 영상으로도
            if format == .gif { targets += [.mp4, .webm, .mov] }
            return targets
        case .pdf:
            return [.docx, .pages, .pptx, .xlsx, .jpeg, .png, .epub, .txt, .markdown, .html, .rtf]
        case .document:
            let targets: [FileFormat] = [.docx, .pages, .odt, .rtf, .html, .markdown, .txt, .epub, .pdf]
            // 한글 문서로 바꾸는 것은 한글 문서끼리만. 둘을 섞어 끌 때를 위해 자기 형식도 넣는다.
            return [.hwp, .hwpx].contains(format) ? targets + [.hwpx, .hwp] : targets
        case .presentation:
            return [.pdf, .pptx, .keynote, .odp, .jpeg, .png]
        case .spreadsheet:
            return [.xlsx, .ods, .numbers, .csv, .tsv, .pdf, .html]
        case .subtitle:
            return [.srt, .vtt, .txt]
        case .video:
            return [.mp4, .mov, .mkv, .webm, .avi, .wmv, .gif] + [.mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .wma]
        case .audio:
            return [.mp3, .m4a, .wav, .flac, .ogg, .opus, .aiff, .wma]
        case .archive:
            // .gz 하나짜리는 형식 바꾸기 대상이 아니다 (도구의 "풀기"로)
            return format == .gzip ? [] : packableArchives
        case .folder, .other:
            return []
        }
    }

    // MARK: - 능력표

    /// 모든 변환기의 간선
    public static let edges: [ConversionEdge] = ConverterKind.allCases.flatMap(edges(for:))

    /// 변환기 하나의 간선
    public static func edges(for converter: ConverterKind) -> [ConversionEdge] {
        switch converter {
        case .imageIO:
            return expand(converter, from: readableImages, to: imageIOWritable, cost: 10)
                + expand(converter, from: readableImages, to: [.pdf], cost: 10, chainable: false)
        case .cwebp:
            // 원본을 바로 세운 PNG 로 만든 뒤 cwebp 로 인코딩한다
            return expand(converter, from: readableImages, to: [.webp], cost: 12)
        case .imageMagick:
            return expand(converter, from: readableImages, to: [.webp, .avif, .jpeg, .png, .tiff, .bmp, .gif], cost: 30)
        case .pdfKit:
            return expand(converter, from: [.pdf], to: [.png, .jpeg], cost: 10, chainable: false)
                + expand(converter, from: [.pdf], to: [.txt, .markdown, .html], cost: 10, note: "텍스트만")
                + expand(converter, from: [.pdf], to: [.rtf], cost: 8, note: "텍스트만")
                + expand(converter, from: [.pdf], to: [.pptx], cost: 20, note: "쪽을 그림으로")
                + expand(converter, from: [.pdf], to: [.xlsx], cost: 20, note: "텍스트 줄을 칸으로")
        case .avFoundation:
            return expand(converter, from: quickTimeVideo, to: quickTimeVideo, cost: 10)
                + expand(converter, from: quickTimeVideo + coreAudioReadable, to: [.m4a], cost: 10)
                + expand(converter, from: coreAudioReadable, to: [.wav, .aiff, .flac], cost: 10)
        case .textutil:
            return expand(converter, from: textutilFormats, to: textutilFormats, cost: 10)
        case .builtinText:
            return expand(converter, from: [.markdown], to: [.html], cost: 10)
                + expand(converter, from: [.html], to: [.markdown], cost: 10)
                // 글자 그대로 옮기기라 서식이 있는 원본에서 거쳐 가면 서식을 잃는다: 비용을 높이고 마지막 단계로만
                + expand(converter, from: [.txt], to: [.markdown], cost: 12, chainable: false)
                + expand(converter, from: [.markdown], to: [.txt], cost: 12, chainable: false)
                + expand(converter, from: [.textClipping], to: [.txt, .rtf, .html], cost: 5)
                + expand(converter, from: [.csv, .tsv], to: [.csv, .tsv], cost: 5)
                + expand(converter, from: [.csv, .tsv], to: [.xlsx, .html], cost: 10)
                + expand(converter, from: [.xlsx], to: [.csv, .tsv], cost: 10, note: "시트마다 파일")
                + expand(converter, from: [.xlsx], to: [.html], cost: 10)
                + expand(converter, from: [.srt, .vtt], to: [.srt, .vtt], cost: 5)
                + expand(converter, from: [.srt, .vtt], to: [.txt], cost: 5, note: "대사만")
                + expand(converter, from: [.html], to: [.epub], cost: 10)
                + expand(converter, from: [.epub], to: [.html], cost: 10)
                // 내장 렌더러(NSAttributedString → PDF). 머리글·각주·가로 쪽을 담는 문서는 LibreOffice 가 먼저
                + expand(converter, from: [.txt, .rtfd, .webarchive], to: [.pdf], cost: 10, chainable: false)
                + expand(converter, from: [.html, .rtf, .doc, .docx, .odt], to: [.pdf], cost: 15, chainable: false)
        case .webKit:
            return expand(converter, from: [.html], to: [.pdf], cost: 8, chainable: false)
                // 머리글·그라데이션·돌린 글자를 잃는다: LibreOffice 가 없을 때만
                + expand(converter, from: [.pptx, .ppt], to: [.pdf], cost: 40, note: "배치 근사")
                + expand(converter, from: [.xls], to: [.pdf], cost: 40, note: "배치 근사", chainable: false)
        case .archiver:
            return expand(converter, from: packableArchives, to: packableArchives, cost: 10)
                + expand(converter, from: [.rar, .sevenZip], to: packableArchives, cost: 15)
        case .ffmpeg:
            return expand(converter, from: allVideo, to: allVideo, cost: 20)
                + expand(converter, from: allVideo, to: [.gif], cost: 20, chainable: false)
                + expand(converter, from: allVideo + allAudio, to: allAudio, cost: 20)
                + expand(converter, from: [.gif], to: [.mp4, .webm, .mov], cost: 20)
        case .pandoc:
            let readable: [FileFormat] = [.markdown, .html, .docx, .odt, .epub, .rtf]
            return expand(converter, from: readable, to: [.markdown, .html, .docx, .odt, .epub, .rtf, .txt], cost: 8)
        case .libreOffice:
            let writerDocs: [FileFormat] = [.doc, .docx, .odt, .rtf]
            return expand(converter, from: writerDocs + [.txt, .html], to: [.pdf], cost: 12, chainable: false)
                + expand(converter, from: writerDocs, to: writerDocs + [.html, .txt], cost: 25)
                + expand(converter, from: [.pages], to: [.pdf, .docx, .odt], cost: 25, note: "가져오기 근사")
                + expand(converter, from: [.ppt, .pptx, .odp], to: [.pdf], cost: 10)
                + expand(converter, from: [.ppt, .pptx, .odp], to: [.pptx, .odp, .ppt], cost: 10)
                + expand(converter, from: [.keynote], to: [.pdf, .pptx, .odp], cost: 25, note: "가져오기 근사")
                + expand(converter, from: [.xls, .xlsx, .ods], to: [.pdf], cost: 12, chainable: false)
                // 010… 의 앞 0 과 천 단위 쉼표를 지운다: 값을 그대로 두는 내장 표(CSV → HTML → PDF)를 먼저
                + expand(converter, from: [.csv], to: [.pdf], cost: 25, chainable: false)
                + expand(converter, from: [.xls, .xlsx, .ods, .csv], to: [.xlsx, .ods, .xls, .csv], cost: 15)
                + expand(converter, from: [.numbers], to: [.pdf, .xlsx, .ods, .csv], cost: 25, note: "가져오기 근사")
                + expand(converter, from: [.pdf], to: [.docx, .odt], cost: 15, note: "레이아웃 근사")
                + expand(converter, from: [.pdf], to: [.pptx, .odp], cost: 15, note: "레이아웃 근사")
        case .pages:
            return expand(converter, from: [.pages], to: [.pdf, .docx, .rtf, .txt, .epub], cost: 8)
                + expand(converter, from: [.docx, .doc, .rtf, .txt], to: [.pages], cost: 10)
        case .numbers:
            return expand(converter, from: [.numbers], to: [.pdf, .xlsx, .csv], cost: 8)
                + expand(converter, from: [.xlsx, .xls, .csv, .tsv], to: [.numbers], cost: 10)
        case .keynote:
            return expand(converter, from: [.keynote], to: [.pdf, .pptx], cost: 8)
                + expand(converter, from: [.pptx, .ppt], to: [.keynote], cost: 10)
        case .unar:
            return expand(converter, from: [.rar, .sevenZip, .zip, .tar, .tarGzip], to: packableArchives, cost: 25)
        case .rhwp:
            return expand(converter, from: [.hwp, .hwpx], to: [.pdf], cost: 10, chainable: false)
                // 제목·문단·표·그림만: 글꼴·색·쪽 모양은 남지 않는다
                + expand(converter, from: [.hwp, .hwpx], to: [.html], cost: 10, note: "서식 단순화")
                + expand(converter, from: [.hwp, .hwpx], to: [.hwp, .hwpx], cost: 10)
        }
    }

    /// from × to 간선 (같은 형식끼리는 뺀다)
    static func expand(
        _ converter: ConverterKind, from: [FileFormat], to: [FileFormat], cost: Int, note: String? = nil, chainable: Bool = true
    ) -> [ConversionEdge] {
        from.flatMap { source in
            to.compactMap { target in
                source == target ? nil : ConversionEdge(from: source, to: target, converter: converter, cost: cost, note: note, chainable: chainable)
            }
        }
    }
}

/// 변환 메뉴 정리 (휠·액션 목록 2단 메뉴). 값 입력 → 값 출력.
public enum ConversionMenu {
    /// 대상의 묶음 (2단 메뉴의 첫 단)
    public enum Group: String, Sendable, Hashable, CaseIterable {
        case image, pdf, document, presentation, spreadsheet, subtitle, video, audio, archive

        public init(target: FileFormat) {
            switch target.family {
            case .image: self = .image
            case .pdf: self = .pdf
            case .document: self = .document
            case .presentation: self = .presentation
            case .spreadsheet: self = .spreadsheet
            case .subtitle: self = .subtitle
            case .video: self = .video
            case .audio: self = .audio
            case .archive, .folder, .other: self = .archive
            }
        }

        /// 첫 단에 보이는 이름
        public var title: String {
            switch self {
            case .image: return "이미지로"
            case .pdf: return "PDF로"
            case .document: return "문서로"
            case .presentation: return "슬라이드로"
            case .spreadsheet: return "표로"
            case .subtitle: return "자막으로"
            case .video: return "영상으로"
            case .audio: return "오디오로"
            case .archive: return "압축 형식으로"
            }
        }
    }

    /// 메뉴 한 칸: 대상 하나, 또는 묶음 (그 안의 대상들)
    public enum Entry: Sendable, Hashable {
        case single(FileFormat)
        case group(Group, [FileFormat])
    }

    /// 대상이 이 수 이하면 묶지 않고 한 단으로 보여 준다 (휠 한 링에 들어가는 수)
    public static let flatLimit = 6

    /// 대상들을 메뉴 칸으로. 대상이 `flatLimit` 이하면 모두 한 단, 넘으면 묶음별로 (대상이 하나뿐인 묶음은 그대로 한 칸). 첫 등장 순서를 지킨다.
    public static func arrange(_ targets: [FileFormat], flatLimit: Int = flatLimit) -> [Entry] {
        guard targets.count > flatLimit else { return targets.map(Entry.single) }
        var order: [Group] = []
        var members: [Group: [FileFormat]] = [:]
        for target in targets {
            let group = Group(target: target)
            if members[group] == nil { order.append(group) }
            members[group, default: []].append(target)
        }
        return order.map { group in
            let list = members[group] ?? []
            return list.count == 1 ? .single(list[0]) : .group(group, list)
        }
    }
}
