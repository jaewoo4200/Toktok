import AppKit
import Foundation
import ToktokCore

/// 변환기의 지금 상태 (설정 창의 도구 표, 휠의 비활성 이유).
struct ConverterStatus: Equatable {
    var isAvailable: Bool
    /// 찾은 위치 (실행 파일·앱 경로) 또는 내장 설명
    var location: String?
    /// 없을 때의 설명 ("설치되지 않음", "실행할 수 없는 경로" …) 또는 덧붙일 말
    var detail: String?

    static func builtin(_ description: String) -> ConverterStatus {
        ConverterStatus(isAvailable: true, location: description, detail: nil)
    }

    static func found(_ url: URL) -> ConverterStatus {
        ConverterStatus(isAvailable: true, location: url.path, detail: nil)
    }

    static func missing(_ detail: String = "설치되지 않음") -> ConverterStatus {
        ConverterStatus(isAvailable: false, location: nil, detail: detail)
    }
}

/// 변환 한 단계의 요청. 경로 하나의 여러 단계는 FormatConvertAction 이 차례로 만든다.
struct ConversionRequest {
    var input: URL
    let inputFormat: FileFormat
    let target: FileFormat
    /// 한 파일 결과를 쓸 경로 (아직 없다, 확장자는 대상 형식)
    let output: URL
    /// 마지막 단계이고 결과가 여러 개일 수 있으면 그 파일들을 둘 폴더 (PDF 쪽 → 이미지, 시트마다 CSV). nil 이면 반드시 `output` 하나만.
    let multipleOutputDirectory: URL?
    /// 결과 이름의 바탕 (원본 이름에서 확장자를 뺀 것)
    let baseName: String
    /// JPEG·HEIC 등 손실 형식 품질 (0…1)
    let quality: Double
    /// 이 단계 안의 진행률 0…1 (아무 스레드에서 불러도 된다)
    let progress: @Sendable (Double) -> Void
    /// PDF 쪽 → 이미지 해상도 (DPI, 설정의 `pdfRasterDPI`)
    var rasterDPI: Int = DragWheelSettings.defaultPDFRasterDPI
    /// 이 단계의 결과에 그림을 넣으면 끝까지 남는지 (`ConversionRoute.keepsPictures`)
    var keepsPictures = true

    /// 여러 결과를 둘 수 있는지
    var allowsMultipleOutputs: Bool { multipleOutputDirectory != nil }
}

/// 변환 백엔드 (SPEC F-31). 지원하는 입력·출력(Core 의 능력표 간선), 사용 가능 여부(도구 설치 확인), 변환 실행, 진행률.
/// 모두 메인 액터에서 부르고, 무거운 일은 각 백엔드가 runDetached·Shell.run 으로 메인 밖에서 한다.
@MainActor
protocol ConverterBackend: AnyObject {
    var kind: ConverterKind { get }
    /// 이 백엔드가 하는 변환. 기본은 Core 능력표의 이 변환기 몫이고, 이 Mac 에서 못 하는 것은 빼서 돌려준다.
    var edges: [ConversionEdge] { get }
    /// 지금 쓸 수 있는지 (설치 여부). 휠을 띄울 때마다 불리므로 가볍게 (파일 존재 확인 정도).
    func status() -> ConverterStatus
    /// 변환 하나. 한 파일이면 `request.output` 에 쓰고 [output], 여러 파일이면 `multipleOutputDirectory` 안에 쓰고 그 목록.
    func convert(_ request: ConversionRequest) async throws -> [URL]
}

extension ConverterBackend {
    var edges: [ConversionEdge] { ConversionCatalog.edges(for: kind) }
}

/// 외부 실행 파일·앱 찾기. 사용자 지정 경로 → Homebrew 기본 위치 → /usr/local/bin 순.
/// Finder 에서 띄운 앱은 셸의 PATH 를 모르므로 알려진 위치를 직접 본다.
@MainActor
enum ToolLocator {
    static let searchDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    /// `override` 가 비어 있지 않으면 그 경로만 본다 (틀린 경로를 지정했으면 "없음"이 맞다). 앞뒤 공백은 무시한다.
    static func executable(named names: [String], override: String) -> URL? {
        let custom = (override.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        if !custom.isEmpty {
            return isRunnableFile(custom) ? URL(fileURLWithPath: custom) : nil
        }
        for directory in searchDirectories {
            for name in names {
                let path = (directory as NSString).appendingPathComponent(name)
                if isRunnableFile(path) { return URL(fileURLWithPath: path) }
            }
        }
        return nil
    }

    /// 실행할 수 있는 파일인지. 폴더도 x 비트가 있어 isExecutableFile 만으로는 "실행 파일"로 보이므로 폴더는 뺀다 (심볼릭 링크는 따라간다).
    nonisolated static func isRunnableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    static func application(bundleIdentifier: String) -> URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
    }

    /// 사용자 지정 경로가 틀렸을 때의 상태 설명
    static func status(for url: URL?, override: String) -> ConverterStatus {
        if let url { return .found(url) }
        return override.trimmingCharacters(in: .whitespaces).isEmpty ? .missing() : .missing("지정한 경로에 실행 파일이 없음")
    }
}

/// 변환 백엔드 모음과 경로 계획기 (SPEC F-31). 휠·액션 목록·설정 창이 같은 인스턴스를 쓴다.
/// 사용 가능 여부는 잠깐(1초) 기억해 휠을 띄울 때 파일 시스템을 여러 번 보지 않게 한다.
@MainActor
final class ConverterRegistry {
    static let shared = ConverterRegistry(settings: .shared)

    let settings: DragWheelSettings
    private(set) var backends: [ConverterKind: any ConverterBackend] = [:]

    private var cachedAt: Date?
    private var cachedAvailable: Set<ConverterKind> = []
    private var cachedPlanner: ConversionPlanner?
    /// 메뉴 대상 계산 결과 (입력 → 선택지). 사용 가능 집합이 바뀌면 비운다.
    private var optionCache: [[FileDescriptor]: [ConversionOption]] = [:]
    private static let cacheLifetime: TimeInterval = 1

    init(settings: DragWheelSettings, backends: [any ConverterBackend]? = nil) {
        self.settings = settings
        for backend in backends ?? Self.makeBackends(settings: settings) {
            self.backends[backend.kind] = backend
        }
    }

    static func makeBackends(settings: DragWheelSettings) -> [any ConverterBackend] {
        [
            ImageIOBackend(),
            PDFKitBackend(),
            AVFoundationBackend(),
            TextutilBackend(),
            BuiltinTextBackend(),
            WebKitBackend(),
            ArchiverBackend(),
            FFmpegBackend(settings: settings),
            CWebPBackend(settings: settings),
            ImageMagickBackend(settings: settings),
            PandocBackend(settings: settings),
            LibreOfficeBackend(settings: settings),
            IWorkBackend(app: .pages, settings: settings),
            IWorkBackend(app: .numbers, settings: settings),
            IWorkBackend(app: .keynote, settings: settings),
            UnarBackend(settings: settings),
            RhwpBackend(settings: settings),
        ]
    }

    func backend(_ kind: ConverterKind) -> (any ConverterBackend)? {
        backends[kind]
    }

    /// 변환기마다 상태 (선언 순)
    func statuses() -> [(kind: ConverterKind, status: ConverterStatus)] {
        ConverterKind.allCases.compactMap { kind in
            backends[kind].map { (kind, $0.status()) }
        }
    }

    /// 지금 쓸 수 있는 변환기들
    var available: Set<ConverterKind> {
        refreshIfNeeded()
        return cachedAvailable
    }

    /// 지금 쓸 수 있는 변환기로 경로를 고르는 계획기
    var planner: ConversionPlanner {
        refreshIfNeeded()
        if let cachedPlanner { return cachedPlanner }
        let planner = ConversionPlanner(edges: backends.values.flatMap(\.edges), available: cachedAvailable)
        cachedPlanner = planner
        return planner
    }

    /// 입력들의 변환 메뉴 대상 (같은 입력은 기억해 둔다: 휠은 칸마다 묻는다)
    func options(for descriptors: [FileDescriptor]) -> [ConversionOption] {
        let planner = planner
        if let cached = optionCache[descriptors] { return cached }
        let options = planner.options(for: descriptors)
        if optionCache.count > 32 { optionCache.removeAll() }
        optionCache[descriptors] = options
        return options
    }

    /// 설정을 바꿨을 때 (경로 지정) 바로 다시 보게
    func invalidate() {
        cachedAt = nil
        cachedPlanner = nil
        optionCache.removeAll()
        // ffmpeg 경로를 바꿨을 수 있으니 인코더 목록도 다시 읽는다
        FFmpegBackend.clearEncoderCache()
    }

    private func refreshIfNeeded() {
        if let cachedAt, Date().timeIntervalSince(cachedAt) < Self.cacheLifetime { return }
        let available = Set(backends.compactMap { kind, backend in backend.status().isAvailable ? kind : nil })
        if available != cachedAvailable || cachedPlanner == nil {
            cachedAvailable = available
            cachedPlanner = nil
            optionCache.removeAll()
        }
        cachedAt = Date()
    }

    /// 사용할 수 없는 대상의 안내 문구: "LibreOffice 필요 · brew install --cask libreoffice"
    static func missingMessage(_ missing: [ConverterKind]) -> String {
        guard let first = missing.first else { return "이 Mac 에서 할 수 없는 변환" }
        let names = missing.map(\.displayName).joined(separator: "·")
        guard let hint = first.installHint else { return "\(names) 필요" }
        return "\(names) 필요 · \(hint)"
    }
}

/// 백엔드 공용 도우미
enum BackendSupport {
    /// 임시 작업 폴더 (끝나면 호출자가 지운다)
    static func makeWorkDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "toktok-\(label)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 텍스트 파일 읽기: UTF-8 이 아니면 인코딩을 추측한다 (BOM 포함 UTF-16 도)
    nonisolated static func readText(_ url: URL) throws -> String {
        if let text = try? String(contentsOf: url, encoding: .utf8) { return text }
        var encoding: String.Encoding = .utf8
        if let text = try? String(contentsOf: url, usedEncoding: &encoding) { return text }
        // 한국어 문서에서 흔한 CP949(EUC-KR)
        let cp949 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosKorean.rawValue)))
        if let text = try? String(contentsOf: url, encoding: cp949) { return text }
        return try String(contentsOf: url, encoding: .isoLatin1)
    }

    /// UTF-8 로 쓰기
    nonisolated static func writeText(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    /// 결과 파일이 실제로 생겼는지 확인
    nonisolated static func requireOutput(_ url: URL, tool: String) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ActionError.failed("\(tool) 가 결과 파일을 만들지 않았습니다")
        }
        return [url]
    }
}
