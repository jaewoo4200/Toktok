import AppKit
import Foundation
import ToktokCore

/// pandoc 백엔드 (brew install pandoc): Markdown/HTML/DOCX/ODT/EPUB/RTF 상호 변환, 일반 텍스트로.
@MainActor
final class PandocBackend: ConverterBackend {
    let kind = ConverterKind.pandoc
    private let settings: DragWheelSettings

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    var executable: URL? {
        ToolLocator.executable(named: ["pandoc"], override: settings.toolPath(for: kind))
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.toolPath(for: kind))
    }

    /// pandoc 은 언제나 --sandbox 로 돌린다: 명령줄의 입력 파일 말고는 어떤 파일도 읽지 않는다.
    /// 샌드박스가 없으면 문서가 가리키는 아무 로컬 파일(../../.ssh/id_rsa, 절대 경로, 메타데이터 css·cover-image …)이 결과에 실려 나간다.
    /// 결과에 그림을 넣는 대상(HTML·EPUB·DOCX·ODT·RTF)은 세 단계로 한다:
    /// 1) 읽기: 입력 → JSON AST (docx·odt·epub·rtf 의 그림은 작업 폴더로 꺼낸다)
    /// 2) 거르기(PandocResourceFilter): 입력 폴더 안(또는 꺼낸 그림 폴더)의 그림만 남기고 나머지 로컬 참조는 지운다.
    ///    HTML 은 그림을 data URI 로 넣는다. DOCX·ODT·EPUB·RTF 는 그림을 작업 폴더에 짧은 이름(embed/0001.png …)으로 복사하고
    ///    AST 의 대상을 그 이름으로 바꾼다 (DOCX writer 는 그림 대상을 document.xml 에 그대로 적으므로 data URI 를 넘기지 않는다).
    /// 3) 쓰기: JSON → 대상. 샌드박스는 그대로 두고, 복사해 둔 그림만 Lua 필터가 mediabag 에 넣는다.
    /// 빠진 그림(폴더 밖·형식·크기 …)은 ConversionNotes 로 결과 안내에 알린다.
    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard let pandoc = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        guard let reader = Self.reader(for: request.inputFormat), let writer = Self.writer(for: request.target) else {
            throw ActionError.failed("pandoc 으로 \(request.inputFormat.displayName) → \(request.target.displayName) 변환을 할 수 없습니다")
        }
        var options: [String] = []
        switch request.target {
        case .html:
            options += ["--standalone", "--embed-resources", "--metadata=pagetitle:\(request.baseName)"]
        case .rtf, .epub:
            options += ["--standalone"]
        default:
            break
        }
        // 제목이 없는 Markdown·HTML 로 EPUB 을 만들면 pandoc 이 경고하고 "Untitled" 를 쓴다
        if request.target == .epub, [.markdown, .html].contains(request.inputFormat) {
            options += ["--metadata=title:\(request.baseName)"]
        }
        let inputDirectory = request.input.deletingLastPathComponent()
        guard Self.embedsResources(request.target) else {
            // Markdown·텍스트는 파일을 넣지 않는다: 한 번에
            let args = ["--sandbox", "-f", reader, "-t", writer, "-o", request.output.path] + options + [request.input.path]
            let result = try await Shell.run(pandoc, args, currentDirectory: inputDirectory, timeout: .seconds(300))
            try Shell.check(result, tool: "pandoc")
            request.progress(1)
            return try BackendSupport.requireOutput(request.output, tool: "pandoc")
        }
        let work = try BackendSupport.makeWorkDirectory("pandoc")
        defer { BackendSupport.removeWorkDirectory(work) }
        // 1) 읽기
        let ast = work.appending(path: "ast.json")
        let media = work.appending(path: "media", directoryHint: .isDirectory)
        let isContainer = !Self.plainTextReaders.contains(request.inputFormat)
        var readArgs = ["--sandbox", "-f", reader, "-t", "json", "-o", ast.path]
        if isContainer { readArgs.append("--extract-media=\(media.path)") }
        let read = try await Shell.run(pandoc, readArgs + [request.input.path], currentDirectory: inputDirectory, timeout: .seconds(300))
        try Shell.check(read, tool: "pandoc")
        request.progress(0.3)
        // 2) 거르기
        let roots = isContainer
            ? [PandocResourceFilter.Root(directory: media, mediaOnly: false)]
            : [PandocResourceFilter.Root(directory: inputDirectory, mediaOnly: true)]
        let filtered = work.appending(path: "filtered.json")
        let luaFilter = work.appending(path: "media.lua")
        let embedding: PandocResourceFilter.Embedding = request.target == .html ? .dataURI : .mediaBag(folder: Self.mediaFolder)
        let outcome = try await runDetached { () throws -> (dropped: [String], note: String?, hasMedia: Bool) in
            let output = try PandocResourceFilter.filter(
                try Data(contentsOf: ast), baseDirectory: inputDirectory, roots: roots, embedding: embedding
            )
            try output.json.write(to: filtered)
            if !output.media.isEmpty {
                let entries = try Self.stageMedia(output.media, in: work)
                try Data(PandocResourceFilter.mediaBagFilter(entries).utf8).write(to: luaFilter)
            }
            return (output.dropped, output.skippedNote, !output.media.isEmpty)
        }
        if !outcome.dropped.isEmpty {
            DebugLog.log("pandoc: dropped \(outcome.dropped.count) local reference(s) outside \(inputDirectory.lastPathComponent)")
        }
        // 작업 지역값(ConversionNotes.current)은 runDetached 안에서 보이지 않으므로 여기서
        if let note = outcome.note { ConversionNotes.add(note) }
        request.progress(0.5)
        // 3) 쓰기
        let mediaArgs = outcome.hasMedia ? ["--lua-filter", luaFilter.path] : []
        let args = ["--sandbox", "-f", "json", "-t", writer, "-o", request.output.path] + mediaArgs + options + [filtered.path]
        let result = try await Shell.run(pandoc, args, currentDirectory: work, timeout: .seconds(300))
        try Shell.check(result, tool: "pandoc")
        request.progress(1)
        return try BackendSupport.requireOutput(request.output, tool: "pandoc")
    }

    /// 결과 안에 그림 등을 넣는 대상
    nonisolated static func embedsResources(_ target: FileFormat) -> Bool {
        [.html, .epub, .docx, .odt, .rtf].contains(target)
    }

    /// mediabag 으로 넣을 그림의 사본을 두는 작업 폴더 안 폴더 (--extract-media 의 "media" 와 겹치지 않게)
    nonisolated static let mediaFolder = "embed"

    /// mediabag 으로 넣을 그림을 작업 폴더에 복사(APFS 면 복제)하고, Lua 필터에 넘길 (사본 경로, 이름, MIME) 목록을 돌려준다.
    /// 사본이 일반 파일이 아니면(검사와 복사 사이에 원본이 링크로 바뀐 경우 등) 변환을 멈춘다: Lua 필터가 작업 폴더 밖을 읽지 않게.
    nonisolated static func stageMedia(_ media: [PandocResourceFilter.MediaFile], in work: URL) throws -> [(path: String, name: String, mimeType: String)] {
        let fm = FileManager.default
        return try media.map { file in
            let copy = work.appending(path: file.name, directoryHint: .notDirectory)
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            switch file.contents {
            case .file(let source):
                try fm.copyItem(at: source, to: copy)
                // 잠긴 그림이면 사본도 잠겨 작업 폴더가 지워지지 않는다
                try BackendSupport.clearDeletionLocks(in: copy)
            case .data(let data):
                try data.write(to: copy, options: .withoutOverwriting)
            }
            var info = stat()
            guard lstat(copy.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                throw ActionError.failed("pandoc: 그림을 작업 폴더에 복사하지 못했습니다 (\(file.name))")
            }
            return (copy.path, file.name, file.mimeType)
        }
    }

    /// 그림을 안에 담지 않는 입력 (상대 경로는 입력 폴더 기준)
    nonisolated static let plainTextReaders: Set<FileFormat> = [.markdown, .html]

    nonisolated static func reader(for format: FileFormat) -> String? {
        switch format {
        case .markdown: return "markdown"
        case .html: return "html"
        case .docx: return "docx"
        case .odt: return "odt"
        case .epub: return "epub"
        case .rtf: return "rtf"
        default: return nil
        }
    }

    nonisolated static func writer(for format: FileFormat) -> String? {
        switch format {
        case .markdown: return "gfm"
        case .html: return "html5"
        case .docx: return "docx"
        case .odt: return "odt"
        case .epub: return "epub3"
        case .rtf: return "rtf"
        case .txt: return "plain"
        default: return nil
        }
    }
}

/// LibreOffice 백엔드 (brew install --cask libreoffice): `soffice --headless --convert-to`.
/// 오피스 문서·프레젠테이션·스프레드시트 → PDF 와 서로 변환, PDF → DOCX/PPTX (레이아웃 근사), iWork 가져오기.
/// 매번 따로 만든 사용자 프로필로 띄워 이미 열려 있는 LibreOffice 와 부딪치지 않게 한다.
/// 문서 밖 그림은 읽지 못하게 막고 (`DocumentSandbox`) 빠진 수를 알린다 (`OutsidePictures`).
@MainActor
final class LibreOfficeBackend: ConverterBackend {
    let kind = ConverterKind.libreOffice
    private let settings: DragWheelSettings
    private static let timeout: Duration = .seconds(300)

    static let applicationPaths = [
        "/Applications/LibreOffice.app/Contents/MacOS/soffice",
        "~/Applications/LibreOffice.app/Contents/MacOS/soffice",
    ]

    init(settings: DragWheelSettings) {
        self.settings = settings
    }

    var executable: URL? {
        let override = settings.toolPath(for: kind).trimmingCharacters(in: .whitespaces)
        if !override.isEmpty {
            // LibreOffice.app 자체를 골랐으면 안의 soffice (끝의 공백·"/" 는 무시)
            var expanded = (override as NSString).expandingTildeInPath
            while expanded.count > 1, expanded.hasSuffix("/") { expanded.removeLast() }
            if expanded.hasSuffix(".app") {
                return ToolLocator.executable(named: [], override: expanded + "/Contents/MacOS/soffice")
            }
            return ToolLocator.executable(named: [], override: override)
        }
        for path in Self.applicationPaths {
            let expanded = (path as NSString).expandingTildeInPath
            if ToolLocator.isRunnableFile(expanded) { return URL(fileURLWithPath: expanded) }
        }
        return ToolLocator.executable(named: ["soffice"], override: "")
    }

    func status() -> ConverterStatus {
        ToolLocator.status(for: executable, override: settings.toolPath(for: kind))
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard let soffice = executable else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        let work = try BackendSupport.makeWorkDirectory("soffice")
        defer { try? FileManager.default.removeItem(at: work) }
        let outDirectory = work.appending(path: "out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
        let profile = work.appending(path: "profile", directoryHint: .isDirectory)
        var args = [
            "-env:UserInstallation=\(profile.absoluteString)",
            "--headless", "--invisible", "--norestore", "--nolockcheck", "--nologo", "--nodefault",
        ]
        if let filter = Self.importFilter(from: request.inputFormat, to: request.target) {
            args.append("--infilter=\(filter)")
        }
        args += ["--convert-to", Self.exportSpec(for: request.target), "--outdir", outDirectory.path, request.input.path]
        let result = try await run(soffice, args, request: request, workDirectory: work)
        try Shell.check(result, tool: "LibreOffice")
        let produced = try FileManager.default.contentsOfDirectory(at: outDirectory, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
        let ext = request.target.preferredExtension
        guard let output = Self.pickOutput(produced, inputStem: request.input.deletingPathExtension().lastPathComponent, ext: ext) else {
            if !produced.isEmpty {
                DebugLog.log("LibreOffice produced \(produced.map(\.lastPathComponent)) but no .\(ext) for \(request.input.lastPathComponent)")
                throw ActionError.failed("LibreOffice 결과에서 \(ext.uppercased()) 파일을 찾지 못했습니다")
            }
            let detail = Shell.tail(result.stderr)
            throw ActionError.failed(detail.isEmpty ? "LibreOffice 가 결과를 만들지 못했습니다" : "LibreOffice: \(detail)")
        }
        if produced.count > 1 {
            DebugLog.log("LibreOffice extra outputs dropped: \(produced.filter { $0 != output }.map(\.lastPathComponent))")
        }
        try FileManager.default.moveItem(at: output, to: request.output)
        if request.keepsPictures, ![.txt, .csv].contains(request.target) {
            let input = request.input
            if let note = OutsidePictures.note(missing: try await runDetached { OutsidePictures.count(in: input) }) {
                ConversionNotes.add("\(request.baseName): \(note)")
            }
        }
        request.progress(1)
        return [request.output]
    }

    /// 문서가 가리키는 다른 파일과 서버에 닿지 못하게 띄운다. 웹 페이지는 옆에 둔 CSS 와 그림을 쓰는 것이 정상이라 막지 않는다:
    /// LibreOffice 는 `<img>` 는 넣지 않지만 `background` 속성의 그림은 어디에 있든 넣는다.
    private func run(_ soffice: URL, _ args: [String], request: ConversionRequest, workDirectory: URL) async throws -> (status: Int32, stderr: String) {
        let input = request.input
        let fonts = try await runDetached { try LibreOfficeFonts.configuration() }
        if request.inputFormat == .html, try await runDetached({ OutsidePictures.isWebPage(input) }) {
            return try await Shell.run(soffice, args, environment: ["FONTCONFIG_FILE": fonts.path], timeout: Self.timeout)
        }
        // LibreOffice 는 임시 파일을 다시 읽는다: 읽을 수 있는 작업 폴더에 두게 한다
        let temporary = workDirectory.appending(path: "tmp", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let sandbox = try DocumentSandbox.arguments(running: soffice, input: input, workDirectory: workDirectory, resources: fonts.deletingLastPathComponent())
        let environment = ["TMPDIR": temporary.path + "/", "FONTCONFIG_FILE": fonts.path]
        return try await Shell.run(DocumentSandbox.launcher, sandbox + args, environment: environment, timeout: Self.timeout, tool: "LibreOffice")
    }

    /// LibreOffice 결과 폴더에서 진짜 결과 고르기: 입력 이름(확장자 뺀 것) + 대상 확장자.
    /// 폴더 목록 순서는 정해져 있지 않고 HTML 내보내기는 그림 파일("이름_html_해시.png")을 옆에 쓸 수 있어 첫 항목을 쓰면 안 된다.
    nonisolated static func pickOutput(_ produced: [URL], inputStem: String, ext: String) -> URL? {
        produced.first {
            $0.deletingPathExtension().lastPathComponent == inputStem && $0.pathExtension.lowercased() == ext.lowercased()
        }
    }

    /// PDF 를 Writer/Impress 로 가져오는 필터, CSV 는 UTF-8 쉼표로
    nonisolated static func importFilter(from input: FileFormat, to target: FileFormat) -> String? {
        switch (input, target) {
        case (.pdf, .docx), (.pdf, .odt), (.pdf, .doc), (.pdf, .rtf): return "writer_pdf_import"
        case (.pdf, .pptx), (.pdf, .odp), (.pdf, .ppt): return "impress_pdf_import"
        case (.csv, _): return "CSV:44,34,76,1"
        default: return nil
        }
    }

    /// `--convert-to` 의 "확장자:필터" (필터를 정해 두지 않으면 문서 종류에 따라 LibreOffice 가 고른다)
    nonisolated static func exportSpec(for target: FileFormat) -> String {
        switch target {
        case .docx: return "docx:MS Word 2007 XML"
        case .doc: return "doc:MS Word 97"
        case .txt: return "txt:Text (encoded):UTF8"
        // EmbedImages: 문서 속 그림을 옆 파일로 쓰지 않고 data URI 로 HTML 안에 넣는다 (결과가 한 파일)
        case .html: return "html:HTML (StarWriter):EmbedImages"
        case .pptx: return "pptx:Impress MS PowerPoint 2007 XML"
        case .ppt: return "ppt:MS PowerPoint 97"
        case .xlsx: return "xlsx:Calc MS Excel 2007 XML"
        case .xls: return "xls:MS Excel 97"
        case .csv: return "csv:Text - txt - csv (StarCalc):44,34,76,1"
        default: return target.preferredExtension
        }
    }
}

/// Pages·Numbers·Keynote 백엔드 (App Store 앱이 있을 때): AppleScript 로 열어 내보내거나 저장한다.
/// 처음 쓸 때 macOS 가 "톡톡이 Pages 를 제어하려고 합니다" 권한을 묻는다.
/// 원본은 열지 않는다: 새 작업 폴더에 만든 사본을 열고, 끝나면 그 사본 문서만 닫는다. 사용자가 원본을 열어 두었어도
/// 그 창과 저장하지 않은 편집은 그대로 남는다. 작업 폴더는 성공·실패·취소 어느 쪽이든 지운다 (원본이 잠겨 있어도: 사본의 잠금을 푼다).
/// 앱 종료는 변환 스크립트가 아니라 여기서 정한다 (`IWorkSessionLedger`): 톡톡이 띄운 앱이고 그 앱을 쓰는 톡톡 변환이 모두 끝난 뒤
/// `quitDelay` 동안 새 변환이 없을 때만 종료 스크립트를 보낸다 (여러 파일을 차례로 변환하면 마지막 파일 뒤에 한 번).
/// 종료 스크립트는 남은 문서가 없을 때만 종료한다: 톡톡의 사본은 이미 닫았으므로 남은 문서는 사용자가 그 사이 연 것이다.
/// 종료를 보낸 뒤 시작하는 변환은 앱이 실제로 끝날 때까지 기다렸다가 처음처럼 다시 판정한다 (종료 중인 앱에 스크립트를 보내지 않게).
@MainActor
final class IWorkBackend: ConverterBackend {
    enum App {
        case pages, numbers, keynote

        var kind: ConverterKind {
            switch self {
            case .pages: return .pages
            case .numbers: return .numbers
            case .keynote: return .keynote
            }
        }

        var bundleIdentifier: String {
            switch self {
            case .pages: return "com.apple.iWork.Pages"
            case .numbers: return "com.apple.iWork.Numbers"
            case .keynote: return "com.apple.iWork.Keynote"
            }
        }

        /// 이 앱의 문서 형식 (대상이 이것이면 "save", 아니면 "export")
        var nativeFormat: FileFormat {
            switch self {
            case .pages: return .pages
            case .numbers: return .numbers
            case .keynote: return .keynote
            }
        }
    }

    /// osascript 한 번의 결과 (`Shell.run` 과 같은 꼴)
    typealias ScriptResult = (status: Int32, stderr: String)
    /// osascript 를 인자(["-e", 스크립트, argv …])로 돌린다. 테스트는 가짜로 바꿔 osascript·iWork 앱을 띄우지 않는다.
    typealias ScriptRunner = @Sendable (_ arguments: [String]) async throws -> ScriptResult
    /// 그 번들 ID 의 앱이 지금 떠 있는지
    typealias RunningCheck = @MainActor (_ bundleIdentifier: String) -> Bool
    /// 주어진 시간만큼 기다린다 (취소되면 던진다). 테스트는 가짜로 바꿔 몇 초를 실제로 기다리지 않는다.
    typealias Sleeper = @Sendable (_ duration: Duration) async throws -> Void

    let app: App
    private let settings: DragWheelSettings
    private let runScript: ScriptRunner
    private let isAppRunning: RunningCheck
    private let sleep: Sleeper
    nonisolated static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")
    /// 스크립트 한 번의 제한 시간 (큰 문서 내보내기)
    nonisolated static let scriptTimeout: Duration = .seconds(300)
    /// 마지막 변환이 끝난 뒤 종료를 미루는 시간: 여러 파일을 차례로 변환할 때 파일 사이에 앱을 끄지 않게
    nonisolated static let quitDelay: Duration = .milliseconds(2500)
    /// 종료를 보낸 앱이 실제로 끝났는지 다시 보는 간격
    nonisolated static let terminationPollInterval: Duration = .milliseconds(100)
    /// 종료를 보낸 앱이 끝나기를 기다리는 최대 시간. 넘기면 떠 있는 앱으로 다시 판정한다 (톡톡이 끄지 않는다).
    /// 아래 문서 수 제한 시간보다 넉넉히 길다: 기다리던 세션이 종료 스크립트가 끄기로 정하기 전에 포기하고 같은 앱에 변환을 보내지 않게
    nonisolated static let terminationWaitLimit: Duration = .seconds(15)
    /// 종료 스크립트가 남은 문서 수를 묻는 제한 시간 (초, AppleScript `with timeout`). 앱이 답하지 않으면 종료하지 않는다
    nonisolated static let documentCountTimeoutSeconds = 5

    /// 앱마다 톡톡 변환 세션과 미룬 종료 (세 IWorkBackend 가 함께 쓴다): 겹친 변환 하나가 끝나며 다른 변환이 쓰는 앱을 종료하지 않게,
    /// 여러 파일 변환의 파일 사이에 앱을 끄지 않게
    static var sessionLedger = IWorkSessionLedger()

    var kind: ConverterKind { app.kind }

    init(
        app: App,
        settings: DragWheelSettings,
        runScript: @escaping ScriptRunner = { try await IWorkBackend.runOsascript($0) },
        isAppRunning: @escaping RunningCheck = { IWorkBackend.isApplicationRunning($0) },
        sleep: @escaping Sleeper = { try await Task.sleep(for: $0) }
    ) {
        self.app = app
        self.settings = settings
        self.runScript = runScript
        self.isAppRunning = isAppRunning
        self.sleep = sleep
    }

    var applicationURL: URL? {
        let override = (settings.toolPath(for: kind) as NSString).expandingTildeInPath
        if !override.isEmpty {
            return FileManager.default.fileExists(atPath: override) ? URL(fileURLWithPath: override) : nil
        }
        return ToolLocator.application(bundleIdentifier: app.bundleIdentifier)
    }

    func status() -> ConverterStatus {
        if let url = applicationURL { return .found(url) }
        return settings.toolPath(for: kind).isEmpty ? .missing() : .missing("지정한 경로에 앱이 없음")
    }

    func convert(_ request: ConversionRequest) async throws -> [URL] {
        guard applicationURL != nil else { throw ActionError.failed(ConverterRegistry.missingMessage([kind])) }
        guard let action = Self.scriptAction(app: app, target: request.target) else {
            throw ActionError.failed("\(kind.displayName) 로 \(request.target.displayName) 을(를) 만들 수 없습니다")
        }
        // 세션은 사본 만들기부터 센다: 여러 파일 변환에서 큰 문서를 복사하는 동안 미룬 종료가 앞 파일의 앱을 끄지 않게.
        // 성공·실패·취소 어느 쪽이든 세션을 끝낸다 (defer 는 거꾸로 돈다: 작업 폴더를 먼저 지운 뒤 세션을 끝낸다)
        try await beginSession()
        defer { endSession() }
        let work = try BackendSupport.makeWorkDirectory(Self.workFolderLabel)
        defer { BackendSupport.removeWorkDirectory(work) }
        let copy = try await makeWorkingCopy(of: request.input, in: work)
        // 경로는 스크립트 글에 넣지 않고 argv 로 넘긴다: 1 열 사본, 2 결과, 3 이 변환의 작업 폴더
        let script = Self.conversionScript(bundleIdentifier: app.bundleIdentifier, action: action)
        let result: ScriptResult
        do {
            result = try await runScript(["-e", script, copy.path, request.output.path, work.path])
        } catch {
            // osascript 가 끝까지 돌지 못했다(취소·시간 초과): 스크립트 안의 사본 닫기가 돌지 않아 사본 문서가 열린 채일 수 있다.
            // 작업 폴더를 지우기 전에 이 변환의 작업 폴더 안 문서만 저장하지 않고 닫는다 (리뷰 H V1)
            await closeLeftoverCopies(in: work)
            throw error
        }
        try checkConversionResult(result)
        request.progress(1)
        // Numbers 의 CSV 내보내기는 표가 여럿이면 폴더를 만든다
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: request.output.path, isDirectory: &isDirectory), isDirectory.boolValue,
           request.target != app.nativeFormat {
            return try Self.flattenExportFolder(request.output, request: request)
        }
        return try BackendSupport.requireOutput(request.output, tool: kind.displayName)
    }

    /// 원본 대신 열 사본을 작업 폴더에 만든다 (메인 액터 밖에서). 실패는 사용자에게 보일 말로 바꾼다.
    private func makeWorkingCopy(of input: URL, in work: URL) async throws -> URL {
        do {
            return try await runDetached { try IWorkBackend.copyForConversion(input, into: work) }
        } catch {
            throw ActionError.failed("\(kind.displayName): 작업 사본을 만들지 못했습니다 (\(error.localizedDescription))")
        }
    }

    /// 이 변환의 작업 폴더 안 문서를 닫는다 (사본 닫기 스크립트). 취소를 물려받지 않는 새 작업에서 끝까지 기다린다:
    /// 취소된 작업 안에서는 Shell.run 이 시작도 하지 않는다. 실패는 변환 결과를 바꾸지 않는다 (로그만).
    private func closeLeftoverCopies(in work: URL) async {
        let arguments = ["-e", Self.closeCopiesScript(bundleIdentifier: app.bundleIdentifier), Self.normalizedPath(work.path) + "/"]
        let runScript = runScript
        let bundleIdentifier = app.bundleIdentifier
        await Task {
            do {
                let result = try await runScript(arguments)
                if result.status != 0 {
                    DebugLog.log("iWork \(bundleIdentifier) leftover copy not closed: \(Shell.tail(result.stderr))")
                }
            } catch {
                DebugLog.log("iWork \(bundleIdentifier) leftover copy not closed: \(error.localizedDescription)")
            }
        }.value
    }

    /// 세션 하나를 시작한다. 이 앱에 종료를 이미 보냈으면 앱이 실제로 끝날 때까지 기다린 뒤 처음처럼 판정한다.
    /// 종료를 미뤄 둔 중이면 장부가 그 종료를 취소하고 "톡톡이 띄움" 을 이어 간다. 기다리는 동안 취소되면 세션 없이 CancellationError.
    private func beginSession() async throws {
        try await waitUntilQuitFinishes()
        let bundleIdentifier = app.bundleIdentifier
        Self.sessionLedger.begin(app: bundleIdentifier, isRunning: isAppRunning(bundleIdentifier))
    }

    /// 세션 하나를 끝낸다. 톡톡이 띄운 앱을 쓰는 마지막 세션이면 `quitDelay` 뒤에 종료를 보낸다 (그 사이 새 세션이 시작하면 장부가 취소한다).
    /// 미룬 종료는 변환 작업의 취소를 물려받지 않는 새 작업에서 기다리고 보낸다: 취소된 작업 안에서는 Shell.run 이 시작도 하지 않는다.
    private func endSession() {
        guard let ticket = Self.sessionLedger.end(app: app.bundleIdentifier) else { return }
        Task { @MainActor in
            await self.quitAfterDelay(ticket: ticket)
        }
    }

    /// 미룬 시간이 지난 뒤에도 이 예약이 살아 있으면 종료 스크립트를 보내고, 앱이 실제로 끝날 때까지 지켜본다.
    /// 종료하지 못했으면(남은 문서, 권한, 응답 없음 — 스크립트가 0 이 아닌 상태로 끝난다) 장부를 바로 처음 상태로 돌려
    /// 다음 세션이 앱이 끝나기를 기다리지 않게 한다. 실패는 변환 결과를 바꾸지 않는다 (로그만).
    private func quitAfterDelay(ticket: IWorkSessionLedger.Ticket) async {
        let bundleIdentifier = app.bundleIdentifier
        do {
            try await sleep(Self.quitDelay)
        } catch {
            // 기다리지 못했다: 끄지 않는 쪽으로 둔다 (다음 세션이 이 예약을 취소하고 이어 간다)
            DebugLog.log("iWork quit \(bundleIdentifier) not scheduled: \(error.localizedDescription)")
            return
        }
        guard Self.sessionLedger.quitDelayElapsed(app: bundleIdentifier, ticket: ticket) else { return }
        do {
            let result = try await runScript(["-e", Self.quitScript(bundleIdentifier: bundleIdentifier), Self.copiesPrefix])
            guard result.status == 0 else {
                DebugLog.log("iWork quit \(bundleIdentifier) skipped: \(Shell.tail(result.stderr))")
                Self.sessionLedger.quitFinished(app: bundleIdentifier)
                return
            }
            try await waitUntilQuitFinishes()
        } catch {
            DebugLog.log("iWork quit \(bundleIdentifier) failed: \(error.localizedDescription)")
            Self.sessionLedger.quitFinished(app: bundleIdentifier)
        }
    }

    /// 종료를 보낸 앱이면 실제로 끝날 때까지 기다린다 (`terminationPollInterval` 마다 확인, 최대 `terminationWaitLimit`).
    /// 끝났거나 시간이 다 되면 장부를 처음 상태로 돌린다: 그 뒤의 세션은 처음처럼 판정한다 (아직 떠 있으면 사용자의 앱으로 보고 끄지 않는다).
    /// 종료를 보낸 작업과 그동안 시작하려는 세션이 함께 부를 수 있다: 먼저 확인한 쪽이 장부를 돌리고 나머지는 그대로 빠져나온다.
    private func waitUntilQuitFinishes() async throws {
        let bundleIdentifier = app.bundleIdentifier
        var waited: Duration = .zero
        while Self.sessionLedger.phase(app: bundleIdentifier) == .quitSent {
            guard isAppRunning(bundleIdentifier) else {
                Self.sessionLedger.quitFinished(app: bundleIdentifier)
                return
            }
            guard waited < Self.terminationWaitLimit else {
                DebugLog.log("iWork \(bundleIdentifier) still running \(Self.terminationWaitLimit) after quit; judging afresh")
                Self.sessionLedger.quitFinished(app: bundleIdentifier)
                return
            }
            try await sleep(Self.terminationPollInterval)
            waited += Self.terminationPollInterval
        }
    }

    private func checkConversionResult(_ result: ScriptResult) throws {
        guard result.status != 0 else { return }
        let detail = Shell.tail(result.stderr)
        if detail.contains("-1743") {
            throw ActionError.failed("\(kind.displayName) 제어 권한이 없습니다 (시스템 설정 > 개인정보 보호 및 보안 > 자동화)")
        }
        throw ActionError.failed(detail.isEmpty ? "\(kind.displayName) 내보내기 실패" : "\(kind.displayName): \(detail)")
    }

    /// 실제 osascript 실행 (Shell.run: 작업이 취소되면 프로세스를 끝내고, 제한 시간이 지나면 오류)
    nonisolated static func runOsascript(_ arguments: [String]) async throws -> ScriptResult {
        try await Shell.run(osascript, arguments, timeout: scriptTimeout)
    }

    nonisolated static func isApplicationRunning(_ bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    /// 작업 폴더 안에 원본과 같은 이름의 사본을 만든다 (문서 이름·내보낸 결과의 제목이 원본과 같게).
    /// iWork 문서는 패키지 폴더일 수도 있다: copyItem 이 통째로 (APFS 면 복제로) 복사한다.
    /// 원본이 심볼릭 링크면 링크가 가리키는 문서를 복사한다: 링크를 복사하면 앱이 결국 원본을 연다.
    /// copyItem 은 원본의 잠금(Finder 의 '잠금', uchg)까지 복사한다: 사본(패키지면 안의 항목까지)의 잠금을 풀어야 작업 폴더를 지울 수 있다.
    nonisolated static func copyForConversion(_ input: URL, into folder: URL) throws -> URL {
        let copy = folder.appending(path: input.lastPathComponent, directoryHint: .notDirectory)
        try FileManager.default.copyItem(at: input.resolvingSymlinksInPath(), to: copy)
        try BackendSupport.clearDeletionLocks(in: copy)
        return copy
    }

    /// 스크립트 안의 동작 (형식 상수는 우리 표에서만 온다)
    nonisolated static func scriptAction(app: App, target: FileFormat) -> String? {
        if target == app.nativeFormat { return "save theDoc in outFile" }
        let format: String?
        switch (app, target) {
        case (_, .pdf): format = "PDF"
        case (.pages, .docx): format = "Microsoft Word"
        case (.pages, .rtf): format = "formatted text"
        case (.pages, .txt): format = "unformatted text"
        case (.pages, .epub): format = "EPUB"
        case (.numbers, .xlsx): format = "Microsoft Excel"
        case (.numbers, .csv): format = "CSV"
        case (.keynote, .pptx): format = "Microsoft PowerPoint"
        default: format = nil
        }
        return format.map { "export theDoc to outFile as \($0)" }
    }

    /// 변환 스크립트. `bundleIdentifier` 는 `App` 의 상수, `action` 은 `scriptAction` 의 결과만 넣는다 (사용자 값은 넣지 않는다).
    /// argv: 1 열 문서(사본), 2 결과, 3 이 변환의 작업 폴더. 앱을 종료하지 않는다 (종료는 `IWorkSessionLedger` 로 Swift 가 정한다).
    /// 닫기 조건 (이 스크립트가 연 문서만 닫는다):
    /// - 열기 전에 같은 파일의 문서가 이미 열려 있었으면 닫지 않는다 (`open` 이 사용자의 그 문서를 돌려준다).
    /// - 닫을 문서의 파일이 작업 폴더 안, 결과 경로(`save … in` 뒤), 또는 없음(가져온 새 문서)일 때만 닫는다.
    ///   문서 참조가 이름으로 풀려 같은 이름의 다른 문서(사용자가 열어 둔 원본)를 가리키면 그 문서는 닫지 않는다.
    /// 경로 비교: 앞의 "/private" 와 끝의 "/" 는 떼고 견준다 (AppleScript 의 글 비교는 대소문자·NFC/NFD 를 가리지 않는다).
    /// 이 닫기 판단은 경로를 스크립트 안에서만 알 수 있어 스크립트가 한다. 같은 규칙을 Swift 로 옮긴 것이 `shouldClose` 이고,
    /// 테스트가 규칙은 `shouldClose` 의 표로, 스크립트는 `closeOwnDocument`·`documentPath`·`normalizedPath` 처리기 전문으로 고정한다:
    /// 한쪽을 바꾸면 다른 쪽과 그 테스트도 함께 바꾼다.
    /// 닫기는 뒷정리라 실패해도 변환 결과나 원래 오류를 가리지 않는다 (표준 오류에 남기기만).
    nonisolated static func conversionScript(bundleIdentifier: String, action: String) -> String {
        """
        on run argv
            set inFile to POSIX file (item 1 of argv)
            set outFile to POSIX file (item 2 of argv)
            set inPath to my normalizedPath(item 1 of argv)
            set outPath to my normalizedPath(item 2 of argv)
            set ownedFolder to my normalizedPath(item 3 of argv) & "/"
            tell application id "\(bundleIdentifier)"
                set wasOpen to false
                repeat with existingDoc in (get every document)
                    try
                        if my documentPath(contents of existingDoc) is inPath then set wasOpen to true
                    end try
                end repeat
                set theDoc to open inFile
                try
                    \(action)
                on error errMsg number errNum
                    my closeOwnDocument(theDoc, wasOpen, ownedFolder, outPath)
                    error errMsg number errNum
                end try
                my closeOwnDocument(theDoc, wasOpen, ownedFolder, outPath)
            end tell
        end run

        \(documentPathHandler(bundleIdentifier: bundleIdentifier))

        on closeOwnDocument(theDoc, wasOpen, ownedFolder, outPath)
            if wasOpen then return
            try
                set docPath to my documentPath(theDoc)
                if docPath is "" or docPath is outPath or docPath starts with ownedFolder then
                    tell application id "\(bundleIdentifier)" to close theDoc saving no
                end if
            on error errMsg
                log "close skipped: " & errMsg
            end try
        end closeOwnDocument

        \(normalizedPathHandler)
        """
    }

    /// 문서의 파일 경로 처리기 (`normalizedPath` 로 맞춘 경로, 파일이 없으면 ""). 변환·사본 닫기·종료 스크립트가 같은 글을 쓴다.
    nonisolated static func documentPathHandler(bundleIdentifier: String) -> String {
        """
        on documentPath(theDoc)
            tell application id "\(bundleIdentifier)" to set docFile to file of theDoc
            if docFile is missing value then return ""
            return my normalizedPath(POSIX path of docFile)
        end documentPath
        """
    }

    /// 경로 정규화 처리기 (Swift 의 `normalizedPath(_:)` 와 같은 규칙)
    nonisolated static var normalizedPathHandler: String {
        """
        on normalizedPath(thePath)
            set thePath to thePath as text
            if thePath starts with "/private/" then set thePath to text 9 thru -1 of thePath
            if (length of thePath) > 1 and thePath ends with "/" then set thePath to text 1 thru -2 of thePath
            return thePath
        end normalizedPath
        """
    }

    /// 톡톡 사본 닫기 처리기: 파일 경로가 `copiesPrefix`(정규화한 경로)로 시작하는 문서만 저장하지 않고 닫는다.
    /// 파일 없는 문서(사용자의 새 문서일 수 있다)와 다른 문서는 그대로 둔다. 앱이 답하지 않으면 `documentCountTimeoutSeconds` 뒤에 넘어간다.
    nonisolated static func closeCopiesHandler(bundleIdentifier: String) -> String {
        """
        on closeToktokCopies(copiesPrefix)
            with timeout of \(documentCountTimeoutSeconds) seconds
                tell application id "\(bundleIdentifier)" to set openDocuments to every document
            end timeout
            repeat with theDoc in openDocuments
                try
                    set docPath to my documentPath(contents of theDoc)
                    if docPath is not "" and docPath starts with copiesPrefix then
                        with timeout of \(documentCountTimeoutSeconds) seconds
                            tell application id "\(bundleIdentifier)" to close (contents of theDoc) saving no
                        end timeout
                    end if
                on error errMsg
                    log "close skipped: " & errMsg
                end try
            end repeat
        end closeToktokCopies
        """
    }

    /// 사본 닫기 스크립트: 앱이 떠 있으면 argv 1(정규화한 폴더 경로 + "/") 안의 문서만 닫는다.
    /// 변환 스크립트가 끝까지 돌지 못했을 때(취소·시간 초과) 그 변환의 작업 폴더로 부른다. 앱을 띄우지 않는다.
    nonisolated static func closeCopiesScript(bundleIdentifier: String) -> String {
        """
        on run argv
            if application id "\(bundleIdentifier)" is running then my closeToktokCopies(item 1 of argv)
        end run

        \(closeCopiesHandler(bundleIdentifier: bundleIdentifier))

        \(documentPathHandler(bundleIdentifier: bundleIdentifier))

        \(normalizedPathHandler)
        """
    }

    /// 톡톡의 모든 iWork 작업 폴더 경로의 앞부분 (정규화한 임시 폴더 + "/toktok-iwork-"). 종료 스크립트가 남은 사본을 닫을 때 쓴다:
    /// 종료는 그 앱을 쓰는 톡톡 변환이 없을 때만 보내므로, 이 앞부분으로 시작하는 문서는 모두 끝난(또는 죽은) 변환의 사본이다.
    nonisolated static var copiesPrefix: String {
        normalizedPath(FileManager.default.temporaryDirectory.path) + "/toktok-\(workFolderLabel)-"
    }

    /// 작업 폴더 이름표 (`BackendSupport.makeWorkDirectory` 가 "toktok-<이름표>-…" 로 만든다)
    nonisolated static let workFolderLabel = "iwork"

    /// 변환 스크립트의 닫기 판단(`closeOwnDocument`)을 Swift 로 옮긴 것 (규칙의 기준이자 표 테스트의 대상. 실행 때는 스크립트가 판단한다).
    /// 스크립트가 열어 받은 문서를 닫을지: 열기 전에 같은 파일의 문서가 이미 열려 있었으면(`wasOpen`) 닫지 않는다.
    /// 아니면 문서 파일이 없거나(가져온 새 문서) 결과 경로이거나 작업 폴더 안일 때만 닫는다 (원본, 이름만 같은 다른 문서는 닫지 않는다).
    /// 경로는 `normalizedPath` 로 맞춘 뒤 대소문자를 가리지 않고 견준다 (AppleScript 의 `is`·`starts with` 처럼).
    nonisolated static func shouldClose(documentPath: String, wasOpen: Bool, workFolder: String, outputPath: String) -> Bool {
        if wasOpen { return false }
        let docPath = normalizedPath(documentPath).lowercased()
        let outPath = normalizedPath(outputPath).lowercased()
        let ownedFolder = (normalizedPath(workFolder) + "/").lowercased()
        return docPath.isEmpty || docPath == outPath || docPath.hasPrefix(ownedFolder)
    }

    /// 스크립트의 `normalizedPath` 와 같은 규칙: 앞의 "/private" 를 떼고 ("/private/var/…" → "/var/…"), 끝의 "/" 를 뗀다 ("/" 하나는 그대로).
    nonisolated static func normalizedPath(_ path: String) -> String {
        var normalized = path
        if normalized.hasPrefix("/private/") { normalized.removeFirst("/private".count) }
        if normalized.count > 1, normalized.hasSuffix("/") { normalized.removeLast() }
        return normalized
    }

    /// 앱 종료 스크립트 (argv 1 = `copiesPrefix`): 앱이 떠 있으면 먼저 톡톡의 사본 문서(작업 폴더 안)를 저장하지 않고 닫고 —
    /// 변환이 취소·시간 초과로 죽어 스크립트 안의 닫기가 돌지 못한 사본이 남아 있을 수 있다 (리뷰 H V1) — 그 뒤 **남은 문서가 없을 때만**
    /// 보통의 종료를 보내고, 종료의 답은 기다리지 않는다 (앱의 대화상자에 묶이지 않게). 남은 문서는 사용자가 그 사이 연 것이다:
    /// 있으면 종료하지 않고 0 이 아닌 상태로 끝낸다 (백엔드는 그걸 보고 앱이 끝나기를 기다리지 않는다).
    /// 문서 수를 묻는 데는 답이 필요해 `documentCountTimeoutSeconds` 로 묶는다. `bundleIdentifier` 는 `App` 의 상수만 넣는다.
    nonisolated static func quitScript(bundleIdentifier: String) -> String {
        """
        on run argv
            if application id "\(bundleIdentifier)" is running then
                my closeToktokCopies(item 1 of argv)
                with timeout of \(documentCountTimeoutSeconds) seconds
                    tell application id "\(bundleIdentifier)" to set remainingDocuments to (count of documents)
                end timeout
                if remainingDocuments is 0 then
                    ignoring application responses
                        tell application id "\(bundleIdentifier)" to quit
                    end ignoring
                else
                    error "documents remain: " & remainingDocuments
                end if
            end if
        end run

        \(closeCopiesHandler(bundleIdentifier: bundleIdentifier))

        \(documentPathHandler(bundleIdentifier: bundleIdentifier))

        \(normalizedPathHandler)
        """
    }

    /// 앱이 끝날 때 (AppDelegate.applicationWillTerminate): 미뤄 둔 iWork 종료를 기다리지 않고 바로 보낸다 (리뷰 H V4).
    /// 미룬 시간을 기다리던 작업은 톡톡과 함께 사라지므로, 그대로면 톡톡이 띄운 앱이 켜진 채 남는다.
    /// `launch` 는 osascript 를 Shell 이 아닌 따로 띄운 프로세스로 보내고 기다리지 않는다 (톡톡이 끝날 때 Shell.terminateAll 이 끝내지 않게).
    /// `launch` 가 nil 이면 `launchDetachedOsascript` (테스트는 기록만 하는 함수를 넘긴다).
    static func sendPendingQuitsNow(launch: ((_ arguments: [String]) -> Void)? = nil) {
        // 테스트 host 는 실제 osascript 를 띄우지 않는다: 테스트가 장부에 남긴 미룬 종료가 사용자의 iWork 앱에 닿지 않게 (주입한 launch 는 그대로 쓴다)
        guard launch != nil || !AppDataLocation.isHostingTests else { return }
        for bundleIdentifier in sessionLedger.takePendingQuits() {
            DebugLog.log("iWork quit \(bundleIdentifier) sent at termination")
            let arguments = ["-e", quitScript(bundleIdentifier: bundleIdentifier), copiesPrefix]
            if let launch { launch(arguments) } else { launchDetachedOsascript(arguments) }
        }
    }

    /// osascript 를 띄우고 기다리지 않는다 (출력은 버린다). 톡톡이 끝난 뒤에도 그 프로세스는 끝까지 돈다.
    static func launchDetachedOsascript(_ arguments: [String]) {
        let process = Process()
        process.executableURL = osascript
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            DebugLog.log("iWork quit at termination not launched: \(error.localizedDescription)")
        }
    }

    /// 폴더로 나온 결과: 여러 결과를 받을 수 있으면 그 파일들, 아니면 첫 파일만 결과 경로로
    private static func flattenExportFolder(_ folder: URL, request: ConversionRequest) throws -> [URL] {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let first = files.first else { throw ActionError.failed("내보낸 파일이 없습니다") }
        if let directory = request.multipleOutputDirectory, files.count > 1 {
            var moved: [URL] = []
            for file in files {
                let target = OutputLocation.uniqueURL(in: directory, preferred: "\(request.baseName) - \(file.lastPathComponent)")
                try fm.moveItem(at: file, to: target)
                moved.append(target)
            }
            try? fm.removeItem(at: folder)
            return moved
        }
        let temporary = folder.deletingLastPathComponent().appending(path: ".\(UUID().uuidString)")
        try fm.moveItem(at: first, to: temporary)
        try fm.removeItem(at: folder)
        try fm.moveItem(at: temporary, to: request.output)
        return [request.output]
    }
}

/// iWork 앱마다 톡톡 변환 세션과 미룬 종료의 장부 (순수 값, 앱 번들 ID 별). 앱을 종료할지와 언제 보낼지를 정한다.
/// 시간은 다루지 않는다: 미룬 시간이 지났다는 것(`quitDelayElapsed`)과 종료가 끝났다는 것(`quitFinished`)은 백엔드가 알려 준다.
/// - 앱의 첫 세션이 시작할 때 앱이 떠 있지 않았으면 "톡톡이 띄움"으로 적는다. 이미 떠 있었으면 끝나도 종료하지 않는다.
/// - 마지막 세션이 끝나면: 톡톡이 띄운 앱이면 종료를 미루고 `end` 가 그 예약표를 돌려준다. 아니면 기록을 지운다.
/// - 미룬 동안 새 세션이 시작하면 종료를 취소하고 "톡톡이 띄움" 을 이어 간다 (여러 파일 변환은 마지막 파일 뒤에 한 번 종료).
///   취소된 예약표는 다시 맞지 않는다: 늦게 깬 앞 예약이 뒤 예약보다 먼저 종료하지 않는다.
/// - 미룬 시간이 지나면(`quitDelayElapsed` 가 참) 종료를 보낸 상태: 새 세션은 앱이 끝나기를 기다렸다가(`quitFinished`) 처음처럼 다시 판정한다.
struct IWorkSessionLedger: Equatable, Sendable {
    /// 미룬 종료 하나의 예약표
    typealias Ticket = UUID

    enum Phase: Equatable, Sendable {
        /// 기록 없음: 다음 세션은 처음처럼 판정한다
        case idle
        /// 세션이 진행 중
        case active(sessions: Int, launchedByToktok: Bool)
        /// 마지막 세션이 끝나 종료를 미뤄 둔 중 (톡톡이 띄운 앱만)
        case quitPending(ticket: Ticket)
        /// 종료를 보냈다: 앱이 끝날 때까지 새 세션은 기다린다
        case quitSent
    }

    private var phases: [String: Phase] = [:]

    func phase(app: String) -> Phase {
        phases[app] ?? .idle
    }

    /// 그 앱을 쓰고 있는 세션 수
    func activeSessions(app: String) -> Int {
        guard case .active(let sessions, _) = phase(app: app) else { return 0 }
        return sessions
    }

    /// 세션 하나를 시작한다. `isRunning` 은 이 순간 앱이 떠 있는지 (처음처럼 판정할 때만 본다).
    mutating func begin(app: String, isRunning: Bool) {
        switch phase(app: app) {
        case .active(let sessions, let launchedByToktok):
            set(app, .active(sessions: sessions + 1, launchedByToktok: launchedByToktok))
        case .quitPending:
            // 미룬 종료를 취소한다. 지금 앱이 떠 있는 것은 톡톡이 띄웠기 때문이다: 기록을 이어 간다
            set(app, .active(sessions: 1, launchedByToktok: true))
        case .idle, .quitSent:
            // quitSent 는 백엔드가 앱이 끝나기를 기다린 뒤(quitFinished)라 오지 않는다. 오더라도 처음처럼 판정한다
            set(app, .active(sessions: 1, launchedByToktok: !isRunning))
        }
    }

    /// 세션 하나를 끝낸다. 예약표를 돌려주면 그 앱의 종료를 미뤄 둔 것이다 (시간이 지나면 `quitDelayElapsed` 로 확인).
    /// 진행 중인 세션이 없는 앱이면 아무것도 바꾸지 않고 nil.
    mutating func end(app: String) -> Ticket? {
        guard case .active(let sessions, let launchedByToktok) = phase(app: app) else { return nil }
        guard sessions <= 1 else {
            set(app, .active(sessions: sessions - 1, launchedByToktok: launchedByToktok))
            return nil
        }
        guard launchedByToktok else {
            set(app, .idle)
            return nil
        }
        let ticket = Ticket()
        set(app, .quitPending(ticket: ticket))
        return ticket
    }

    /// 미룬 시간이 지났다. 참이면 지금 종료를 보낸다 (그 사이 새 세션이 시작했거나 다른 예약으로 바뀌었으면 거짓, 바꾸지 않는다).
    mutating func quitDelayElapsed(app: String, ticket: Ticket) -> Bool {
        guard phase(app: app) == .quitPending(ticket: ticket) else { return false }
        set(app, .quitSent)
        return true
    }

    /// 미뤄 둔 종료를 모두 지금 보낸 것으로 바꾸고 그 앱들을 돌려준다 (앱이 끝날 때: 기다리던 작업이 사라지므로, 번들 ID 순).
    mutating func takePendingQuits() -> [String] {
        let pending = phases.compactMap { app, phase -> String? in
            if case .quitPending = phase { return app }
            return nil
        }.sorted()
        for app in pending { set(app, .quitSent) }
        return pending
    }

    /// 보낸 종료가 끝났다 (앱이 꺼졌거나, 종료하지 않았거나, 기다릴 만큼 기다렸다): 다음 세션은 처음처럼 판정한다.
    mutating func quitFinished(app: String) {
        guard phase(app: app) == .quitSent else { return }
        set(app, .idle)
    }

    /// 기록 없음(.idle)은 저장하지 않는다: 모든 앱이 처음 상태면 `IWorkSessionLedger()` 와 같다
    private mutating func set(_ app: String, _ phase: Phase) {
        phases[app] = phase == .idle ? nil : phase
    }
}

extension BackendSupport {
    /// 작업 폴더를 지운다. 실패(잠긴 항목 등)는 조용히 넘기지 않고 DebugLog 에 남긴다: 문서 사본이 임시 폴더에 남았다는 뜻이다.
    static func removeWorkDirectory(_ url: URL) {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            DebugLog.log("work folder not removed \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// copyItem 이 원본에서 옮겨 온, 지우기를 막는 플래그(잠금 uchg, 덧붙이기만 uappnd)를 사본에서 푼다. 폴더(패키지)면 안의 항목까지 모두.
    /// 심볼릭 링크는 따라가지 않는다 (링크 자체의 플래그만, 폴더 안으로 내려가지 않는다). 다른 플래그(숨김 등)는 그대로 둔다.
    nonisolated static func clearDeletionLocks(in url: URL) throws {
        try clearDeletionLocks(atPath: url.path)
        guard let enumerator = FileManager.default.enumerator(atPath: url.path) else { return }
        for case let subpath as String in enumerator {
            try clearDeletionLocks(atPath: url.appending(path: subpath).path)
        }
    }

    private nonisolated static func clearDeletionLocks(atPath path: String) throws {
        var info = stat()
        guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
        let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
        guard info.st_flags & locks != 0 else { return }
        guard lchflags(path, info.st_flags & ~locks) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPERM) }
    }
}
