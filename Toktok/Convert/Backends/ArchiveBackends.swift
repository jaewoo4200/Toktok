import Foundation
import ToktokCore

/// 압축 파일 풀기·묶기 (내장 ditto·zip·tar·gzip). /usr/bin/tar 는 libarchive(bsdtar)라 RAR(5 포함)·7z 도 읽는다.
enum ArchiveEngine {
    static let tar = URL(fileURLWithPath: "/usr/bin/tar")
    static let gunzip = URL(fileURLWithPath: "/usr/bin/gunzip")

    /// `input` 을 `directory` 안에 푼다 (directory 는 비어 있어야 한다). 다른 도구가 만든 ZIP 의 __MACOSX 는 버린다.
    static func extract(_ input: URL, format: FileFormat, into directory: URL, baseName: String) async throws {
        switch format {
        case .zip:
            let result = try await Shell.run(ExternalTools.ditto, ["-x", "-k", input.path, directory.path])
            try Shell.check(result, tool: "ditto")
        case .gzip:
            // .gz 하나는 파일 하나: 이름은 .gz 를 뗀 것
            let output = directory.appending(path: baseName.isEmpty ? "압축 풀림" : baseName)
            let result = try await Shell.run(gunzip, ["-c", input.path], stdoutFile: output)
            try Shell.check(result, tool: "gunzip")
        default:
            let result = try await Shell.run(tar, tarExtractArguments(input, into: directory))
            try Shell.check(result, tool: "tar")
        }
        try? FileManager.default.removeItem(at: directory.appending(path: "__MACOSX", directoryHint: .isDirectory))
        // gunzip 결과처럼 도구가 격리를 옮기지 않는 경로도 있으므로 원본의 격리를 직접 옮긴다
        propagateQuarantine(from: input, to: directory)
    }

    /// bsdtar 풀기 인자. macOS tar 가 담은 확장 속성(Finder 태그·색 라벨·설명·리소스 포크 …)은 보통 그대로 되살린다.
    /// 원본이 격리(인터넷에서 받음)돼 있을 때만 --no-mac-metadata 로 되살리지 않는다: 되살리면 bsdtar 가 붙인 격리 속성이
    /// 그 파일에서 지워지거나 압축 안에 든 위조 격리 값이 남아 Gatekeeper 확인을 건너뛸 수 있다.
    /// 격리 없는 원본에서는 지킬 격리가 없으므로(bsdtar 도, propagateQuarantine 도 격리를 만들지 않는다) 메타데이터를 버릴 까닭이 없다.
    static func tarExtractArguments(_ input: URL, into directory: URL) -> [String] {
        let metadata = quarantineValue(of: input) == nil ? [] : ["--no-mac-metadata"]
        return metadata + ["-xf", input.path, "-C", directory.path]
    }

    static let quarantineAttribute = "com.apple.quarantine"

    /// 원본의 격리 속성 값 (없으면 nil)
    static func quarantineValue(of url: URL) -> Data? {
        let path = url.path
        let size = getxattr(path, quarantineAttribute, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var value = Data(count: size)
        let read = value.withUnsafeMutableBytes { getxattr(path, quarantineAttribute, $0.baseAddress, size, 0, 0) }
        guard read > 0 else { return nil }
        return value.prefix(read)
    }

    /// 인터넷에서 받은(격리된) 원본에서 나온 결과가 격리 없이 남지 않게, 원본의 격리 값을 `target` 과 (폴더면) 그 안의 모든 항목에 붙인다.
    /// 이미 격리가 있는 항목은 건드리지 않고(여러 번 불러도 된다), 심볼릭 링크는 따라가지 않는다 (링크 자신에만 붙인다).
    /// 원본에 격리가 없으면 아무것도 하지 않는다.
    static func propagateQuarantine(from input: URL, to target: URL) {
        guard let value = quarantineValue(of: input) else { return }
        func apply(_ path: String) {
            guard getxattr(path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) < 0 else { return }
            _ = value.withUnsafeBytes { setxattr(path, quarantineAttribute, $0.baseAddress, value.count, 0, XATTR_NOFOLLOW) }
        }
        apply(target.path)
        var info = stat()
        guard lstat(target.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { return }
        // 기본 열거는 숨김 항목을 포함하고 폴더를 가리키는 심볼릭 링크 안으로 들어가지 않는다
        guard let enumerator = FileManager.default.enumerator(at: target, includingPropertiesForKeys: nil, options: []) else { return }
        for case let url as URL in enumerator {
            apply(url.path)
        }
    }

    /// 폴더 안의 항목들 (숨김 .DS_Store 제외)
    static func entries(of directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".DS_Store" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// `directory` 안의 항목들을 `output` 하나로 묶는다 (ZIP/TAR/TAR.GZ).
    /// 항목 이름이 "-" 로 시작해도 옵션으로 읽히지 않게, tar 에서는 "@" 로 시작해도 "@압축 끼워 넣기"로 읽히지 않게 "./" 를 붙인다.
    static func pack(contentsOf directory: URL, to output: URL, format: FileFormat) async throws {
        let items = try entries(of: directory).map(\.lastPathComponent)
        guard !items.isEmpty else { throw ActionError.failed("빈 압축 파일입니다") }
        switch format {
        case .zip:
            // zip 은 "@" 로 시작하는 이름을 그대로 넣는다: "-" 만 막는다
            let names = items.map { $0.hasPrefix("-") ? "./" + $0 : $0 }
            let result = try await Shell.run(
                ExternalTools.zip, ["-r", "-y", "-q", output.path] + names + ["-x", "*.DS_Store"], currentDirectory: directory
            )
            try Shell.check(result, tool: "zip")
        case .tar, .tarGzip:
            let mode = format == .tar ? "-cf" : "-czf"
            // macOS 확장 속성을 ._ 파일로 넣지 않는다 (다른 OS 에서 쓰레기 파일이 된다)
            let result = try await Shell.run(tar, ["--no-mac-metadata"] + tarLiteralNameOptions + [mode, output.path, "-C", directory.path] + tarLiteralNames(items))
            try Shell.check(result, tool: "tar")
        default:
            throw ActionError.failed("\(format.displayName) 로 묶을 수 없습니다")
        }
    }

    /// bsdtar 만들기 모드는 "@이름" 인자를 "그 압축(또는 mtree) 파일의 항목을 끼워 넣기"로 읽고 "--" 로도 막을 수 없다.
    /// 그래서 모든 이름 앞에 "./" 를 붙여 넘기고, 저장할 때는 `tarLiteralNameOptions` 로 그 "./" 를 떼어 이름을 그대로 남긴다.
    static func tarLiteralNames(_ names: [String]) -> [String] {
        names.map { "./" + $0 }
    }

    /// 저장 이름 맨 앞의 "./" 를 뗀다. 끝의 S: 심볼릭 링크가 가리키는 경로는 바꾸지 않는다 (하드 링크 대상은 같은 이름이라 함께 바꾼다)
    static let tarLiteralNameOptions = ["-s", ",^\\./,,S"]
}

/// 압축 형식 바꾸기 백엔드 (내장): ZIP·TAR·TAR.GZ 끼리, RAR·7z → ZIP·TAR·TAR.GZ (bsdtar 로 풀어 다시 묶는다).
@MainActor
final class ArchiverBackend: ConverterBackend {
    let kind = ConverterKind.archiver

    func status() -> ConverterStatus { .builtin("/usr/bin/ditto·zip·tar") }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let work = try BackendSupport.makeWorkDirectory("archive")
        defer { try? FileManager.default.removeItem(at: work) }
        try await ArchiveEngine.extract(request.input, format: request.inputFormat, into: work, baseName: request.baseName)
        request.progress(0.5)
        try await ArchiveEngine.pack(contentsOf: work, to: request.output, format: request.target)
        request.progress(1)
        // 다시 묶은 압축 파일도 원본처럼 격리된 채로 (안 그러면 형식 바꾸기가 격리를 지우는 셈이 된다)
        ArchiveEngine.propagateQuarantine(from: request.input, to: request.output)
        return try BackendSupport.requireOutput(request.output, tool: "tar")
    }
}

/// The Unarchiver 명령행 (brew install unar). bsdtar 가 못 푸는 RAR·7z 의 대체.
@MainActor
final class UnarBackend: ConverterBackend {
    let kind = ConverterKind.unar
    private let settings: DragWheelSettings

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    var executable: URL? {
        ToolLocator.executable(named: ["unar"], override: settings.toolPath(for: kind))
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.toolPath(for: kind))
    }

    /// unar 풀기의 벽시계 상한. Shell.run 은 진행 여부와 상관없이 이 시간이 지나면 끝내므로 멈춤 대책일 뿐 넉넉히 잡는다:
    /// unar 의 7z PPMd 풀기는 내장 SSD 에서도 초당 약 3.7MB 라 600초면 2GB 남짓에서 정상 풀기가 끊겼다 (외장 디스크·NAS 는 더 작다).
    /// 사용자 취소는 Task 취소로 따로 된다.
    static let extractTimeout: Duration = .seconds(3600)

    /// unar 로 `directory` 안에 푼다 (감싸는 폴더를 만들지 않는다)
    func extract(_ input: URL, into directory: URL) async throws {
        guard let unar = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        let result = try await Shell.run(unar, ["-q", "-f", "-D", "-o", directory.path, input.path], timeout: Self.extractTimeout)
        try Shell.check(result, tool: "unar")
        // unar 는 격리를 옮기지만, 빠진 항목이 없게 한 번 더 (이미 있는 항목은 그대로)
        ArchiveEngine.propagateQuarantine(from: input, to: directory)
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        let work = try BackendSupport.makeWorkDirectory("unar")
        defer { try? FileManager.default.removeItem(at: work) }
        try await extract(request.input, into: work)
        request.progress(0.5)
        try await ArchiveEngine.pack(contentsOf: work, to: request.output, format: request.target)
        request.progress(1)
        ArchiveEngine.propagateQuarantine(from: request.input, to: request.output)
        return try BackendSupport.requireOutput(request.output, tool: "unar")
    }
}
