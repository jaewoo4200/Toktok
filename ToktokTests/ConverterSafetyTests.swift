import Foundation
import ImageIO
import Testing
import ToktokCore
@testable import Toktok

/// 변환 백엔드·결과 확정의 안전 회귀 테스트 (리뷰 묶음 B): 격리 속성, tar 이름, 결과 이름 확정, pandoc 의 로컬 파일, LibreOffice 결과 고르기 …
/// 모든 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다. 외부 도구가 없으면 그 테스트는 건너뛴다.
@Suite("변환 안전", .serialized)
@MainActor
struct ConverterSafetyTests {
    // MARK: - 도우미

    private func makeEnvironment() -> (settings: DragWheelSettings, converters: ConverterRegistry, cleanup: () -> Void) {
        let test = TestSupport.makeDefaults("safety")
        let settings = DragWheelSettings(defaults: test.defaults)
        return (settings, ConverterRegistry(settings: settings), test.cleanup)
    }

    private func makeDirectory() throws -> URL {
        try TestSupport.makeTemporaryDirectory()
    }

    private func convert(_ urls: [URL], to target: FileFormat, converters: ConverterRegistry, settings: DragWheelSettings) async throws -> [URL] {
        let action = FormatConvertAction(target: target, converters: converters, settings: settings)
        #expect(action.canHandle(urls), "\(urls.map(\.lastPathComponent)) → \(target) 가 메뉴에 없다")
        return try await action.perform(urls, progress: ConversionProgress())
    }

    private func names(in directory: URL) -> Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
    }

    private func expectNoLeftovers(in directory: URL, sourceLocation: SourceLocation = #_sourceLocation) {
        let leftovers = names(in: directory).filter { $0.contains("toktok-tmp") }
        #expect(leftovers.isEmpty, "임시 파일이 남음: \(leftovers)", sourceLocation: sourceLocation)
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func text(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    private func makeFolder(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// 압축 파일 안의 항목 이름들 (bsdtar 로 읽는다)
    private func archiveEntries(_ url: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-tf", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private func imageType(_ url: URL) -> String? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }
    }

    nonisolated static func installed(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }

    nonisolated static var hasPandoc: Bool { installed("/opt/homebrew/bin/pandoc") || installed("/usr/local/bin/pandoc") }
    nonisolated static var pandocPath: String { installed("/opt/homebrew/bin/pandoc") ? "/opt/homebrew/bin/pandoc" : "/usr/local/bin/pandoc" }
    nonisolated static var hasMagick: Bool { installed("/opt/homebrew/bin/magick") || installed("/usr/local/bin/magick") }
    nonisolated static var hasUnar: Bool { installed("/opt/homebrew/bin/unar") || installed("/usr/local/bin/unar") }
    nonisolated static var hasLibreOffice: Bool { installed("/Applications/LibreOffice.app/Contents/MacOS/soffice") }

    // MARK: - 격리(quarantine) 속성 (SEC-B-1)

    nonisolated static let quarantine = "com.apple.quarantine"
    nonisolated static let downloadedValue = "0083;6ae0280a;Safari;"

    private func setQuarantine(_ url: URL) throws {
        let result = Self.downloadedValue.withCString { setxattr(url.path, Self.quarantine, $0, strlen($0), 0, 0) }
        guard result == 0 else { throw SampleFiles.Failure(description: "setxattr 실패: \(errno)") }
    }

    private func isQuarantined(_ url: URL) -> Bool {
        getxattr(url.path, Self.quarantine, nil, 0, 0, XATTR_NOFOLLOW) > 0
    }

    /// 결과 자신과 그 아래 모든 항목 중 격리가 없는 것
    private func unquarantined(in url: URL) -> [String] {
        var missing: [String] = isQuarantined(url) ? [] : [url.lastPathComponent]
        if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in enumerator where !isQuarantined(item) {
                missing.append(item.lastPathComponent)
            }
        }
        return missing
    }

    @Test func extractingAndRepackingKeepQuarantine() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        // (a) macOS 기본 tar 로 만든 TAR.GZ: 확장 속성이 있는 파일은 AppleDouble(._a.txt) 항목이 함께 들어간다
        let source = try makeFolder(directory.appending(path: "src", directoryHint: .isDirectory))
        let note = source.appending(path: "a.txt")
        try write("hi", to: note)
        #expect("v".withCString { setxattr(note.path, "user.test", $0, 1, 0, 0) } == 0)
        let tgz = directory.appending(path: "mac.tar.gz")
        try SampleFiles.run("/usr/bin/tar", ["-czf", tgz.path, "-C", source.path, "a.txt"])
        // (b) GZ 하나 (gunzip 결과는 도구가 격리를 옮기지 않는다)
        let gz = directory.appending(path: "memo.txt.gz")
        try SampleFiles.run("/bin/sh", ["-c", "printf x | /usr/bin/gzip -c > '\(gz.path)'"])
        // (c) ZIP (ditto 는 원래 옮긴다)
        let zip = try SampleFiles.makeZip(in: directory)
        let extract = ExtractArchiveTool(settings: settings, converters: converters)
        for archive in [tgz, gz, zip] {
            try setQuarantine(archive)
            let outputs = try await extract.perform([archive], progress: ConversionProgress())
            #expect(outputs.count == 1, "\(archive.lastPathComponent)")
            for output in outputs {
                #expect(unquarantined(in: output).isEmpty, "\(archive.lastPathComponent): 격리 없음 \(unquarantined(in: output))")
            }
        }
        // 형식 바꾸기(풀어서 다시 묶기) 결과도 격리된 채로: 안 그러면 ZIP 으로 바꾸기만 해도 격리가 사라진다
        let rezipped = try await convert([tgz], to: .zip, converters: converters, settings: settings)
        #expect(isQuarantined(rezipped[0]))
        let retarred = try await convert([zip], to: .tarGzip, converters: converters, settings: settings)
        #expect(isQuarantined(retarred[0]))
        // 격리가 없는 원본에서는 격리를 만들지 않는다
        let plain = try SampleFiles.makeZip(in: directory, name: "plain.zip")
        let plainOutputs = try await extract.perform([plain], progress: ConversionProgress())
        #expect(plainOutputs.allSatisfy { !isQuarantined($0) })
        expectNoLeftovers(in: directory)
    }

    nonisolated static let userTags = "com.apple.metadata:_kMDItemUserTags"
    nonisolated static let finderInfo = "com.apple.FinderInfo"

    private func setAttribute(_ name: String, _ value: Data, on url: URL) throws {
        let result = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, 0) }
        guard result == 0 else { throw SampleFiles.Failure(description: "setxattr \(name) 실패: \(errno)") }
    }

    private func attribute(_ name: String, of url: URL) -> Data? {
        let size = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        var value = Data(count: size)
        let read = value.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read >= 0 ? value.prefix(read) : nil
    }

    /// 격리 없는 macOS tar 를 풀면 Finder 태그·색 라벨을 되살리고, 같은 압축이 격리돼 있으면 격리만 옮기고 메타데이터는 버린다 (A-backends-2)
    @Test func extractingMacTarKeepsFinderMetadataUnlessQuarantined() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let source = try makeFolder(directory.appending(path: "src/folder", directoryHint: .isDirectory))
        let note = source.appending(path: "a.txt")
        try write("hi", to: note)
        let tags = try PropertyListSerialization.data(fromPropertyList: ["Red\n6"], format: .binary, options: 0)
        try setAttribute(Self.userTags, tags, on: note)
        var label = Data(count: 32)
        label[9] = 0x0C  // 빨강 라벨
        try setAttribute(Self.finderInfo, label, on: note)
        // 터미널의 tar 처럼 macOS 메타데이터를 담아 묶는다
        let plain = directory.appending(path: "backup.tar.gz")
        try SampleFiles.run("/usr/bin/tar", ["-czf", plain.path, "-C", source.deletingLastPathComponent().path, "folder"])
        let quarantined = directory.appending(path: "downloaded.tar.gz")
        try FileManager.default.copyItem(at: plain, to: quarantined)
        try setQuarantine(quarantined)
        #expect(!ArchiveEngine.tarExtractArguments(plain, into: directory).contains("--no-mac-metadata"))
        #expect(ArchiveEngine.tarExtractArguments(quarantined, into: directory).contains("--no-mac-metadata"))

        let extract = ExtractArchiveTool(settings: settings, converters: converters)
        let kept = try await extract.perform([plain], progress: ConversionProgress())
        let keptNote = kept[0].appending(path: "a.txt")
        #expect(attribute(Self.userTags, of: keptNote) == tags, "Finder 태그가 사라짐")
        #expect(attribute(Self.finderInfo, of: keptNote) == label, "색 라벨이 사라짐")
        #expect(!isQuarantined(keptNote))

        let guarded = try await extract.perform([quarantined], progress: ConversionProgress())
        #expect(guarded[0] != kept[0])
        #expect(unquarantined(in: guarded[0]).isEmpty, "격리 없음: \(unquarantined(in: guarded[0]))")
        let guardedNote = guarded[0].appending(path: "a.txt")
        #expect(attribute(Self.userTags, of: guardedNote) == nil)
        #expect(attribute(Self.finderInfo, of: guardedNote) == nil)
        #expect(names(in: guarded[0]) == ["a.txt"], "AppleDouble 항목이 파일로 남음")
        expectNoLeftovers(in: directory)
    }

    @Test(.enabled(if: ConverterSafetyTests.hasUnar, "unar 가 없어 건너뜀 (brew install unar)"))
    func unarRepackKeepsQuarantine() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let zip = try SampleFiles.makeZip(in: directory)
        let sevenZip = directory.appending(path: "seven.7z")
        try SampleFiles.run("/usr/bin/tar", ["--format", "7zip", "-cf", sevenZip.path, "-C", directory.path, zip.lastPathComponent])
        try setQuarantine(sevenZip)
        let unar = UnarBackend(settings: settings)
        let onlyUnar = ConverterRegistry(settings: settings, backends: [unar])
        let repacked = try await convert([sevenZip], to: .tarGzip, converters: onlyUnar, settings: settings)
        #expect(isQuarantined(repacked[0]))
        let target = try makeFolder(directory.appending(path: "out", directoryHint: .isDirectory))
        try await unar.extract(sevenZip, into: target)
        #expect(unquarantined(in: target).isEmpty)
        // 큰 압축 풀기가 벽시계 상한에 끊기지 않게 (SEC-A-9)
        #expect(UnarBackend.extractTimeout == .seconds(3600))
    }

    // MARK: - tar 이름 (SEC-A-4, SEC-B-5)

    @Test func archiveRepackKeepsAtAndDashNamesLiteral() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let folder = try makeFolder(directory.appending(path: "in", directoryHint: .isDirectory))
        try write("at", to: folder.appending(path: "@note.txt"))
        try write("dash", to: folder.appending(path: "-x.txt"))
        let innerSource = try makeFolder(directory.appending(path: "inner-src", directoryHint: .isDirectory))
        try write("secret", to: innerSource.appending(path: "secret.txt"))
        let inner = folder.appending(path: "inner.tar")
        try SampleFiles.run("/usr/bin/tar", ["-cf", inner.path, "-C", innerSource.path, "secret.txt"])
        try FileManager.default.copyItem(at: inner, to: folder.appending(path: "@inner.tar"))
        let zip = directory.appending(path: "bundle.zip")
        try SampleFiles.run("/bin/sh", ["-c", "cd '\(folder.path)' && /usr/bin/zip -q -r '\(zip.path)' ./@note.txt ./-x.txt ./inner.tar ./@inner.tar"])
        for target in [FileFormat.tarGzip, .tar] {
            let outputs = try await convert([zip], to: target, converters: converters, settings: settings)
            let entries = Set(try archiveEntries(outputs[0]))
            // "@inner.tar" 가 "inner.tar 의 항목 끼워 넣기"로 읽혔다면 secret.txt 가 맨 위에 생기고 "@inner.tar" 가 빠진다
            #expect(entries == ["@note.txt", "-x.txt", "@inner.tar", "inner.tar"], "\(target)")
            #expect(!entries.contains("secret.txt"))
            let check = try makeFolder(directory.appending(path: "check-\(target.rawValue)", directoryHint: .isDirectory))
            try SampleFiles.run("/usr/bin/tar", ["-xf", outputs[0].path, "-C", check.path])
            #expect(try text(check.appending(path: "@note.txt")) == "at")
            #expect(try text(check.appending(path: "-x.txt")) == "dash")
        }
        expectNoLeftovers(in: directory)
    }

    @Test func archiveRepackDoesNotExpandMtreeEntries() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let secret = directory.appending(path: "secret.txt")
        try write("SAFETY-MTREE-SECRET", to: secret)
        let folder = try makeFolder(directory.appending(path: "evil", directoryHint: .isDirectory))
        // "@m" 를 넘기면 bsdtar 가 옆의 m 을 mtree 명세로 읽어 contents= 가 가리키는 로컬 파일을 결과에 넣는다
        try write("#mtree\nleak type=file contents=\(secret.path)\n", to: folder.appending(path: "m"))
        try write("decoy", to: folder.appending(path: "@m"))
        let zip = directory.appending(path: "in.zip")
        try SampleFiles.run("/bin/sh", ["-c", "cd '\(folder.path)' && /usr/bin/zip -q '\(zip.path)' ./m ./@m"])
        for target in [FileFormat.tarGzip, .tar] {
            let outputs = try await convert([zip], to: target, converters: converters, settings: settings)
            let entries = Set(try archiveEntries(outputs[0]))
            #expect(entries == ["@m", "m"], "\(target)")
            #expect(!entries.contains("leak"))
            let check = try makeFolder(directory.appending(path: "check-\(target.rawValue)", directoryHint: .isDirectory))
            try SampleFiles.run("/usr/bin/tar", ["-xf", outputs[0].path, "-C", check.path])
            for name in names(in: check) {
                #expect(!(try text(check.appending(path: name))).contains("SAFETY-MTREE-SECRET"), "\(name)")
            }
            #expect(try text(check.appending(path: "@m")) == "decoy")
        }
    }

    @Test func tarGzipToolKeepsAtNamesLiteral() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        // 진짜 tar 'a.tar' 옆의 글자 파일 '@a.tar'
        let a = try makeFolder(directory.appending(path: "a", directoryHint: .isDirectory))
        try write("inner", to: a.appending(path: "inner.txt"))
        try SampleFiles.run("/usr/bin/tar", ["-cf", directory.appending(path: "a.tar").path, "-C", directory.path, "a"])
        let at = directory.appending(path: "@a.tar")
        try write("user", to: at)
        let dash = directory.appending(path: "-x.txt")
        try write("dash", to: dash)
        let single = try await TarGzipAction(settings: settings).perform([at], progress: ConversionProgress())
        #expect(try archiveEntries(single[0]) == ["@a.tar"])
        let check = try makeFolder(directory.appending(path: "check", directoryHint: .isDirectory))
        try SampleFiles.run("/usr/bin/tar", ["-xzf", single[0].path, "-C", check.path])
        #expect(try text(check.appending(path: "@a.tar")) == "user")
        let several = try await TarGzipAction(settings: settings).perform([at, dash], progress: ConversionProgress())
        #expect(Set(try archiveEntries(several[0])) == ["@a.tar", "-x.txt"])
        expectNoLeftovers(in: directory)
    }

    // MARK: - 결과 확정: RENAME_EXCL 을 지원하지 않는 볼륨 (SEC-A-1)

    @Test func moveFallsBackWhenExclusiveRenameIsUnsupported() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = directory.appending(path: "photo.jpg")
        try write("old", to: existing)
        let staged = directory.appending(path: ".photo-x.toktok-tmp.jpg")
        try write("new", to: staged)
        // exFAT 처럼 RENAME_EXCL 이 늘 ENOTSUP
        let moved = try OutputLocation.moveWithoutOverwriting(staged, into: directory, preferredName: "photo.jpg") { _, _ in ENOTSUP }
        #expect(moved.lastPathComponent == "photo 2.jpg")
        #expect(try text(moved) == "new")
        #expect(try text(existing) == "old")
        var info = stat()
        #expect(lstat(staged.path, &info) != 0)
        #expect(names(in: directory) == ["photo.jpg", "photo 2.jpg"], "빈 자리 표시 파일이 남지 않는다")
    }

    @Test func moveFallbackSkipsNamesTakenMeanwhile() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("old", to: directory.appending(path: "photo.jpg"))
        let staged = directory.appending(path: ".photo-x.toktok-tmp.jpg")
        try write("new", to: staged)
        // 이름을 고른 뒤 예약하기 전에 다른 프로세스가 같은 이름을 만들었다
        var calls = 0
        let moved = try OutputLocation.moveWithoutOverwriting(staged, into: directory, preferredName: "photo.jpg") { _, target in
            calls += 1
            if calls == 1 { try? Data("other".utf8).write(to: URL(fileURLWithPath: target)) }
            return ENOTSUP
        }
        #expect(moved.lastPathComponent == "photo 3.jpg")
        #expect(try text(directory.appending(path: "photo 2.jpg")) == "other")
        #expect(try text(moved) == "new")
    }

    @Test func moveFallbackWorksForFolders() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = try makeFolder(directory.appending(path: "photo 쪽", directoryHint: .isDirectory))
        try write("keep", to: existing.appending(path: "keep.png"))
        let staged = try makeFolder(directory.appending(path: ".photo 쪽-x.toktok-tmp", directoryHint: .isDirectory))
        try write("1", to: staged.appending(path: "1.png"))
        try write("2", to: staged.appending(path: "2.png"))
        let moved = try OutputLocation.moveWithoutOverwriting(staged, into: directory, preferredName: "photo 쪽") { _, _ in EINVAL }
        #expect(moved.lastPathComponent == "photo 쪽 2")
        #expect(names(in: moved) == ["1.png", "2.png"])
        #expect(names(in: existing) == ["keep.png"])
        #expect(try text(existing.appending(path: "keep.png")) == "keep")
        #expect(names(in: directory) == ["photo 쪽", "photo 쪽 2"])
    }

    @Test func moveReportsOtherErrorsAndKeepsItem() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = directory.appending(path: ".photo-x.toktok-tmp.jpg")
        try write("new", to: staged)
        #expect(throws: POSIXError.self) {
            try OutputLocation.moveWithoutOverwriting(staged, into: directory, preferredName: "photo.jpg") { _, _ in EACCES }
        }
        #expect(FileManager.default.fileExists(atPath: staged.path))
        #expect(names(in: directory) == [".photo-x.toktok-tmp.jpg"])
    }

    // MARK: - 긴 이름 (SEC-A-8)

    @Test func longNamesFitTemporaryNameLimit() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 240자 이름: 예전 임시 이름(".이름-xxxxxx.toktok-tmp.txt")은 259자라 만들 수 없었다.
        // 한글은 파일 URL 이 자모로 풀어 넘기므로(한 글자 = 유니코드 2자) 120자면 최종 이름 244자, 예전 임시 이름 263자.
        for base in [String(repeating: "a", count: 236), String(repeating: "가", count: 120)] {
            let name = base + ".txt"
            let temporary = StagedOutput(directory: directory, preferredName: name).temporaryURL.lastPathComponent
            #expect(temporary.utf8.count <= 255, "\(temporary.utf8.count)")
            #expect(temporary.hasPrefix(".") && temporary.hasSuffix(".toktok-tmp.txt"))
            let output = try await StagedOutput.write(in: directory, name: name) { url in
                try Data("x".utf8).write(to: url)
            }
            #expect(output.lastPathComponent == name)
            #expect(try text(output) == "x")
        }
        // 확장자 없는 폴더 임시 이름 (형식 변환 작업 폴더·압축 풀기)
        let folderName = String(repeating: "b", count: 250)
        let staging = StagedOutput(directory: directory, preferredName: folderName)
        #expect(staging.temporaryURL.lastPathComponent.utf8.count <= 255)
        try FileManager.default.createDirectory(at: staging.temporaryURL, withIntermediateDirectories: false)
        #expect(try staging.commit().lastPathComponent == folderName)
        expectNoLeftovers(in: directory)
    }

    @Test func longArchiveNameExtracts() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        let source = try makeFolder(directory.appending(path: "src", directoryHint: .isDirectory))
        try write("1", to: source.appending(path: "one.txt"))
        try write("2", to: source.appending(path: "two.txt"))
        let base = String(repeating: "z", count: 245)
        let zip = directory.appending(path: base + ".zip")
        try SampleFiles.run("/bin/sh", ["-c", "cd '\(source.path)' && /usr/bin/zip -q '\(zip.path)' one.txt two.txt"])
        let outputs = try await ExtractArchiveTool(settings: settings, converters: converters).perform([zip], progress: ConversionProgress())
        #expect(outputs.map(\.lastPathComponent) == [base])
        #expect(names(in: outputs[0]) == ["one.txt", "two.txt"])
        expectNoLeftovers(in: directory)
    }

    // MARK: - pandoc 의 로컬 파일 (SEC-A-2)

    private func metaInlines(_ text: String) -> [String: Any] {
        ["t": "MetaInlines", "c": [["t": "Str", "c": text]]]
    }

    private func image(_ source: String, alt: String) -> [String: Any] {
        ["t": "Image", "c": [["", [Any](), [Any]()] as [Any], [["t": "Str", "c": alt]], [source, ""]] as [Any]]
    }

    /// AST 안의 모든 Image 대상 (순서대로)
    private func imageSources(_ value: Any) -> [String] {
        if let array = value as? [Any] { return array.flatMap(imageSources) }
        guard let object = value as? [String: Any] else { return [] }
        if object["t"] as? String == "Image", let content = object["c"] as? [Any], let target = content.last as? [Any],
           let source = target.first as? String {
            return [source]
        }
        return object.values.flatMap(imageSources)
    }

    /// AST 안의 날 HTML 글자들
    private func rawTexts(_ value: Any) -> [String] {
        if let array = value as? [Any] { return array.flatMap(rawTexts) }
        guard let object = value as? [String: Any] else { return [] }
        if ["RawBlock", "RawInline"].contains(object["t"] as? String), let content = object["c"] as? [Any], let text = content.last as? String {
            return [text]
        }
        return object.values.flatMap(rawTexts)
    }

    @Test func pandocFilterEmbedsInsideMediaAndDropsOtherLocalReferences() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let outer = directory.appending(path: "outer", directoryHint: .isDirectory)
        let input = try makeFolder(outer.appending(path: "a/b", directoryHint: .isDirectory))
        let images = try makeFolder(input.appending(path: "img", directoryHint: .isDirectory))
        try write("SAFETY-SECRET-TXT", to: outer.appending(path: "secret.txt"))
        try write("SAFETY-SECRET-PNG", to: outer.appending(path: "secret.png"))
        let ok = try SampleFiles.makePNG(in: images, name: "ok.png")
        try write("SAFETY-INSIDE-MEMO", to: input.appending(path: "memo.txt"))
        let hidden = try makeFolder(input.appending(path: ".hidden", directoryHint: .isDirectory))
        try write("SAFETY-HIDDEN", to: hidden.appending(path: "x.png"))
        try FileManager.default.createSymbolicLink(at: images.appending(path: "link.png"), withDestinationURL: outer.appending(path: "secret.png"))
        let raw = """
        <img src="../../secret.txt"><img alt="1 > 0" src="../../secret.txt"><img src='img/ok.png' width=10><a href="../../secret.txt">밖 링크</a>\
        <link rel="stylesheet" href="/etc/hosts"><video poster="&#46;&#46;/&#46;&#46;/secret.png" src="img/ok.png"></video>
        """
        let document: [String: Any] = [
            "pandoc-api-version": [1, 23, 1],
            "meta": [
                "title": metaInlines("제목"),
                "css": metaInlines("../../secret.txt"),
                "cover-image": ["t": "MetaString", "c": "https://example.com/cover.png"],
                "header-includes": ["t": "MetaBlocks", "c": [["t": "RawBlock", "c": ["html", "<link rel=\"stylesheet\" href=\"../../secret.txt\">"]]]],
            ] as [String: Any],
            "blocks": [
                ["t": "Para", "c": [
                    image("../../secret.txt", alt: "s1"),
                    image(outer.appending(path: "secret.png").path, alt: "s2"),
                    image("img/ok.png", alt: "ok"),
                    image("%2E%2E/%2E%2E/secret.txt", alt: "s3"),
                    image("img/link.png", alt: "s4"),
                    image("memo.txt", alt: "s5"),
                    image(".hidden/x.png", alt: "s6"),
                    image("file://" + outer.appending(path: "secret.txt").path, alt: "s7"),
                    image("https://example.com/a.png", alt: "remote"),
                    image("data:image/png;base64,AAAA", alt: "inline"),
                ] as [Any]],
                ["t": "RawBlock", "c": ["html", raw]],
            ] as [Any],
        ]
        let json = try JSONSerialization.data(withJSONObject: document)
        let output = try PandocResourceFilter.filter(
            json, baseDirectory: input, roots: [PandocResourceFilter.Root(directory: input, mediaOnly: true)]
        )
        let filtered = try JSONSerialization.jsonObject(with: output.json)
        let okURI = "data:image/png;base64," + (try Data(contentsOf: ok)).base64EncodedString()
        #expect(imageSources(filtered) == [okURI, "https://example.com/a.png", "data:image/png;base64,AAAA"])
        let jsonText = String(decoding: output.json, as: UTF8.self)
        for marker in ["SAFETY-SECRET-TXT", "SAFETY-SECRET-PNG", "SAFETY-INSIDE-MEMO", "SAFETY-HIDDEN"] {
            #expect(!jsonText.contains(marker), "\(marker)")
            #expect(!jsonText.contains(Data(marker.utf8).base64EncodedString()), "\(marker) (base64)")
        }
        // 지운 그림은 대체 텍스트만 남는다
        for alt in ["s1", "s2", "s3", "s4", "s5", "s6", "s7"] {
            #expect(jsonText.contains("\"\(alt)\""), "\(alt)")
        }
        // 메타데이터: 로컬 css 는 지우고 URL·제목은 둔다. header-includes 의 밖 링크도 지운다
        let meta = try #require((filtered as? [String: Any])?["meta"] as? [String: Any])
        #expect(meta["css"] == nil)
        #expect(meta["title"] != nil && meta["cover-image"] != nil)
        let raws = rawTexts(filtered)
        #expect(raws.count == 2)
        let header = try #require(raws.first { $0.contains("<link") && !$0.contains("<img") })
        #expect(!header.contains("secret.txt"))
        let body = try #require(raws.first { $0.contains("<img") })
        #expect(!body.contains("src=\"../../secret.txt\""))
        #expect(body.contains("<img src=\"\(okURI)\" width=10>"))
        #expect(body.contains("<a href=\"../../secret.txt\">"), "문서 안 <a> 링크는 그대로")
        #expect(!body.contains("/etc/hosts"))
        #expect(!body.contains("poster="))
        #expect(body.contains("<video  src=\"\(okURI)\">"))
        #expect(output.embedded == 1)
    }

    @Test func pandocFilterLimitsAndRoots() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = try makeFolder(directory.appending(path: "media", directoryHint: .isDirectory))
        try write("EMF", to: media.appending(path: "image1.emf"))
        try write("TXT", to: directory.appending(path: "near.txt"))
        let big = try SampleFiles.makePNG(in: directory, name: "big.png")
        let document: [String: Any] = [
            "pandoc-api-version": [1, 23, 1], "meta": [String: Any](),
            "blocks": [["t": "Plain", "c": [
                image(media.appending(path: "image1.emf").path, alt: "embedded"),
                image("near.txt", alt: "near"),
            ] as [Any]]] as [Any],
        ]
        let json = try JSONSerialization.data(withJSONObject: document)
        // 문서에서 꺼낸 그림 폴더는 형식을 가리지 않고, 그 밖(입력 폴더 포함)은 넣지 않는다
        let fromContainer = try PandocResourceFilter.filter(
            json, baseDirectory: directory, roots: [PandocResourceFilter.Root(directory: media, mediaOnly: false)]
        )
        let sources = imageSources(try JSONSerialization.jsonObject(with: fromContainer.json))
        #expect(sources.count == 1 && sources[0].hasPrefix("data:") && sources[0].hasSuffix(Data("EMF".utf8).base64EncodedString()))
        // 크기 상한을 넘는 그림은 넣지 않는다
        let small = PandocResourceFilter.Limits(perResourceBytes: 16, totalBytes: 16)
        let bigDocument: [String: Any] = [
            "pandoc-api-version": [1, 23, 1], "meta": [String: Any](),
            "blocks": [["t": "Plain", "c": [image(big.lastPathComponent, alt: "big")] as [Any]]] as [Any],
        ]
        let limited = try PandocResourceFilter.filter(
            try JSONSerialization.data(withJSONObject: bigDocument), baseDirectory: directory,
            roots: [PandocResourceFilter.Root(directory: directory, mediaOnly: true)], limits: small
        )
        #expect(imageSources(try JSONSerialization.jsonObject(with: limited.json)).isEmpty)
        // 참조 판정
        #expect(PandocResourceFilter.classify("#section", baseDirectory: directory) == .external)
        #expect(PandocResourceFilter.classify("mailto:a@b.c", baseDirectory: directory) == .external)
        #expect(PandocResourceFilter.classify("HTTPS://x/y.png", baseDirectory: directory) == .external)
        func localPath(_ reference: String) -> String? {
            guard case .local(let url) = PandocResourceFilter.classify(reference, baseDirectory: directory) else { return nil }
            return url.path
        }
        #expect(localPath("a%20b.png") == directory.path + "/a b.png")
        #expect(localPath("x/../../y.png") == directory.deletingLastPathComponent().path + "/y.png")
        #expect(PandocResourceFilter.normalize("/a/./b/../../../c") == "/c")
    }

    /// 결과 바이트 (ZIP 이면 모든 항목을 이어 붙인다)
    private func resultBytes(_ url: URL) throws -> [Data] {
        let data = try Data(contentsOf: url)
        guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else { return [data] }
        let reader = try ZipReader(data: data)
        return try reader.entries.filter { !$0.isDirectory }.map { try reader.data(for: $0.path) }
    }

    /// 비밀 표지가 날 글자, 퍼센트 인코딩, base64(data URI 안 포함)로 들어 있는지
    private func containsSecret(_ chunks: [Data], markers: [String]) -> Bool {
        for chunk in chunks {
            let text = String(decoding: chunk, as: UTF8.self)
            for marker in markers {
                if chunk.range(of: Data(marker.utf8)) != nil { return true }
                if text.contains(Data(marker.utf8).base64EncodedString().prefix(16)) { return true }
            }
            // data URI 의 base64 를 풀어 본다 (표지가 4바이트 경계에 있지 않아도 잡게)
            let pattern = try! NSRegularExpression(pattern: #"base64,([A-Za-z0-9+/=]+)"#)
            let ns = text as NSString
            for match in pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                guard let decoded = Data(base64Encoded: ns.substring(with: match.range(at: 1))) else { continue }
                if markers.contains(where: { decoded.range(of: Data($0.utf8)) != nil }) { return true }
            }
        }
        return false
    }

    @Test(.enabled(if: ConverterSafetyTests.hasPandoc, "pandoc 이 없어 건너뜀 (brew install pandoc)"), .timeLimit(.minutes(5)))
    func pandocDoesNotEmbedFilesOutsideInput() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let outer = directory.appending(path: "outer", directoryHint: .isDirectory)
        let input = try makeFolder(outer.appending(path: "a/b", directoryHint: .isDirectory))
        let images = try makeFolder(input.appending(path: "img", directoryHint: .isDirectory))
        let secretText = outer.appending(path: "secret.txt")
        try write("TOKTOK-SECRET-1\n", to: secretText)
        // 바깥의 진짜 PNG (끝에 표지를 붙인다: PNG 해석에는 영향이 없다)
        let secretPNG = try SampleFiles.makePNG(in: outer, name: "secret.png")
        let handle = try FileHandle(forWritingTo: secretPNG)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("TOKTOK-SECRET-2".utf8))
        try handle.close()
        let ok = try SampleFiles.makePNG(in: images, name: "ok.png")
        let okData = try Data(contentsOf: ok)
        let markdown = input.appending(path: "notes.md")
        try write("""
        ---
        css: ../../secret.txt
        ---
        # 톡톡 메모

        ![s1](../../secret.txt)

        ![s2](\(secretText.path))

        ![s3](../../secret.png)

        <img src="../../secret.txt">

        ![ok](img/ok.png)
        """, to: markdown)
        let page = input.appending(path: "page.html")
        try write("""
        <html><head><title>쪽</title><link rel="stylesheet" href="../../secret.txt"><script src="\(secretText.path)"></script></head>
        <body><p>본문</p><img src="../../secret.txt"><img src="\(secretPNG.path)"><iframe src="../../secret.txt"></iframe>
        <img src="img/ok.png"></body></html>
        """, to: page)
        let pandoc = PandocBackend(settings: settings)
        let out = try makeFolder(directory.appending(path: "out", directoryHint: .isDirectory))
        let markers = ["TOKTOK-SECRET-1", "TOKTOK-SECRET-2"]
        for (source, format) in [(markdown, FileFormat.markdown), (page, .html)] {
            for target in [FileFormat.html, .epub, .docx, .odt, .rtf] {
                let base = source.deletingPathExtension().lastPathComponent
                let output = out.appending(path: "\(base)-\(format.rawValue).\(target.preferredExtension)")
                let request = ConversionRequest(
                    input: source, inputFormat: format, target: target, output: output, multipleOutputDirectory: nil,
                    baseName: base, quality: 0.9, progress: { _ in }
                )
                let produced = try await pandoc.convert(request)
                #expect(produced == [output])
                let chunks = try resultBytes(output)
                #expect(!containsSecret(chunks, markers: markers), "\(source.lastPathComponent) → \(target)")
                // 입력 폴더 안의 그림은 그대로 들어간다
                switch target {
                case .epub, .docx, .odt:
                    #expect(chunks.contains(okData), "\(source.lastPathComponent) → \(target): img/ok.png 가 빠짐")
                case .html:
                    #expect(String(decoding: chunks[0], as: UTF8.self).contains(okData.base64EncodedString()), "\(source.lastPathComponent) → html")
                case .rtf:
                    #expect(String(decoding: chunks[0], as: UTF8.self).contains("pngblip"), "\(source.lastPathComponent) → rtf")
                default:
                    break
                }
            }
        }
        // EPUB 의 그림은 EPUB/media 아래
        let epub = try ZipReader(url: out.appending(path: "notes-markdown.epub"))
        #expect(epub.entries.contains { $0.path.hasPrefix("EPUB/media/") })
        // 글자 대상(Markdown·텍스트)도 샌드박스로 한 번에
        let plain = out.appending(path: "notes.txt")
        let request = ConversionRequest(
            input: markdown, inputFormat: .markdown, target: .txt, output: plain, multipleOutputDirectory: nil,
            baseName: "notes", quality: 0.9, progress: { _ in }
        )
        _ = try await pandoc.convert(request)
        #expect(try text(plain).contains("톡톡 메모"))
    }

    @Test(.enabled(if: ConverterSafetyTests.hasPandoc, "pandoc 이 없어 건너뜀 (brew install pandoc)"), .timeLimit(.minutes(5)))
    func pandocDoesNotFollowLinkedImagesInODT() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let secret = directory.appending(path: "secret.txt")
        try write("TOKTOK-SECRET-ODT\n", to: secret)
        // 그림이 든 ODT 를 pandoc 으로 만든 뒤, 그 그림을 "밖의 파일을 가리키는 연결 그림"으로 바꾼다
        let work = try makeFolder(directory.appending(path: "make", directoryHint: .isDirectory))
        let picture = try SampleFiles.makePNG(in: work, name: "pic.png")
        let markdown = work.appending(path: "m.md")
        try write("본문\n\n![pic](\(picture.path))\n", to: markdown)
        let embedded = work.appending(path: "embedded.odt")
        try SampleFiles.run(Self.pandocPath, ["-o", embedded.path, markdown.path])
        let reader = try ZipReader(url: embedded)
        var writer = ZipWriter()
        for entry in reader.entries where !entry.isDirectory && !entry.path.hasPrefix("Pictures/") {
            var data = try reader.data(for: entry.path)
            if entry.path == "content.xml" {
                let xml = String(decoding: data, as: UTF8.self)
                let linked = xml.replacingOccurrences(of: #"xlink:href="Pictures/[^"]*""#, with: "xlink:href=\"\(secret.path)\"", options: .regularExpression)
                #expect(linked != xml)
                data = Data(linked.utf8)
            }
            if entry.path == "META-INF/manifest.xml" {
                let xml = String(decoding: data, as: UTF8.self)
                data = Data(xml.replacingOccurrences(of: #"<manifest:file-entry[^>]*Pictures/[^>]*/>"#, with: "", options: .regularExpression).utf8)
            }
            writer.addFile(entry.path, data: data, compress: entry.path != "mimetype")
        }
        let odt = directory.appending(path: "linked.odt")
        try writer.write(to: odt)
        let pandoc = PandocBackend(settings: settings)
        for target in [FileFormat.html, .epub, .docx] {
            let output = directory.appending(path: "linked.\(target.preferredExtension)")
            let request = ConversionRequest(
                input: odt, inputFormat: .odt, target: target, output: output, multipleOutputDirectory: nil,
                baseName: "linked", quality: 0.9, progress: { _ in }
            )
            _ = try await pandoc.convert(request)
            let chunks = try resultBytes(output)
            #expect(!containsSecret(chunks, markers: ["TOKTOK-SECRET-ODT"]), "odt → \(target)")
            #expect(chunks.contains { String(decoding: $0, as: UTF8.self).contains("본문") }, "odt → \(target): 본문이 빠짐")
        }
    }

    // MARK: - LibreOffice 결과 고르기 (SEC-A-3)

    @Test func libreOfficePicksOutputByStemAndExtension() {
        #expect(LibreOfficeBackend.exportSpec(for: .html) == "html:HTML (StarWriter):EmbedImages")
        let produced = [URL(fileURLWithPath: "/x/report_html_d333d541.png"), URL(fileURLWithPath: "/x/report.html")]
        #expect(LibreOfficeBackend.pickOutput(produced, inputStem: "report", ext: "html")?.lastPathComponent == "report.html")
        #expect(LibreOfficeBackend.pickOutput(produced.reversed(), inputStem: "report", ext: "HTML")?.lastPathComponent == "report.html")
        #expect(LibreOfficeBackend.pickOutput([produced[0]], inputStem: "report", ext: "html") == nil)
        #expect(LibreOfficeBackend.pickOutput([URL(fileURLWithPath: "/x/other.html")], inputStem: "report", ext: "html") == nil)
    }

    @Test(.enabled(if: ConverterSafetyTests.hasLibreOffice && ConverterSafetyTests.hasPandoc, "LibreOffice·pandoc 이 없어 건너뜀"),
          .timeLimit(.minutes(5)))
    func libreOfficeHTMLKeepsPicturesInOneFile() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        // 그림이 든 report.docx (이 이름에서는 LibreOffice 결과 폴더 목록에 그림 파일이 먼저 나온다)
        let picture = try SampleFiles.makePNG(in: directory, name: "pic.png")
        let markdown = directory.appending(path: "report.md")
        try write("# 보고서\n\n![그림](\(picture.path))\n", to: markdown)
        let docx = directory.appending(path: "report.docx")
        try SampleFiles.run(Self.pandocPath, ["-o", docx.path, markdown.path])
        let output = directory.appending(path: "out.html")
        let request = ConversionRequest(
            input: docx, inputFormat: .docx, target: .html, output: output, multipleOutputDirectory: nil,
            baseName: "report", quality: 0.9, progress: { _ in }
        )
        let produced = try await LibreOfficeBackend(settings: settings).convert(request)
        #expect(produced == [output])
        let data = try Data(contentsOf: output)
        #expect(!data.starts(with: [0x89, 0x50, 0x4E, 0x47]), "PNG 가 HTML 이름으로 저장됨")
        let html = String(decoding: data, as: UTF8.self)
        #expect(html.lowercased().contains("<html"))
        #expect(html.contains("data:image/png;base64,"))
    }

    // MARK: - 도구 경로 (SETTINGS-1, PERF-2)

    @Test func folderPathIsNotAnExecutable() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, converters, cleanup) = makeEnvironment()
        defer { cleanup() }
        settings.setToolPath(directory.path, for: .pandoc)
        settings.ffmpegPath = directory.path
        converters.invalidate()
        #expect(converters.backend(.pandoc)?.status() == .missing("지정한 경로에 실행 파일이 없음"))
        #expect(converters.backend(.ffmpeg)?.status().isAvailable == false)
        #expect(settings.ffmpegURL == nil)
        #expect(settings.toolAvailability == .builtinOnly)
        // LibreOffice.app 을 골랐는데 끝에 공백이나 "/" 가 붙어도 안의 soffice
        let app = directory.appending(path: "LibreOffice.app", directoryHint: .isDirectory)
        let macOS = try makeFolder(app.appending(path: "Contents/MacOS", directoryHint: .isDirectory))
        let soffice = macOS.appending(path: "soffice")
        try write("#!/bin/sh\n", to: soffice)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: soffice.path)
        let libreOffice = try #require(converters.backend(.libreOffice) as? LibreOfficeBackend)
        for typed in [app.path + " ", app.path + "/", " " + app.path] {
            settings.setToolPath(typed, for: .libreOffice)
            #expect(libreOffice.executable?.path == soffice.path, "\(typed)")
        }
        try FileManager.default.removeItem(at: soffice)
        settings.setToolPath(app.path, for: .libreOffice)
        #expect(libreOffice.status().isAvailable == false)
    }

    // MARK: - ImageMagick 의 % 서식 (SEC-A-7)

    @Test(.enabled(if: ConverterSafetyTests.hasMagick, "ImageMagick 이 없어 건너뜀 (brew install imagemagick)"))
    func imageMagickKeepsPercentInNames() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (settings, _, cleanup) = makeEnvironment()
        defer { cleanup() }
        let folder = try makeFolder(directory.appending(path: "Pics%d", directoryHint: .isDirectory))
        let png = try SampleFiles.makePNG(in: folder, name: "a%d 50%off.png")
        // cwebp 를 빼서 ImageMagick 경로를 쓰게 한다
        let converters = ConverterRegistry(settings: settings, backends: [ImageIOBackend(), ImageMagickBackend(settings: settings)])
        let webp = try await convert([png], to: .webp, converters: converters, settings: settings)
        #expect(webp.map(\.lastPathComponent) == ["a%d 50%off.webp"])
        #expect(webp.first?.deletingLastPathComponent().lastPathComponent == "Pics%d")
        #expect(webp.first.flatMap(imageType) == "org.webmproject.webp")
        let onlyMagick = ConverterRegistry(settings: settings, backends: [ImageMagickBackend(settings: settings)])
        let bmp = try await convert([png], to: .bmp, converters: onlyMagick, settings: settings)
        #expect(bmp.map(\.lastPathComponent) == ["a%d 50%off.bmp"])
        #expect(bmp.first.flatMap(imageType) == "com.microsoft.bmp")
        #expect(names(in: folder) == ["a%d 50%off.png", "a%d 50%off.webp", "a%d 50%off.bmp"])
        #expect(ImageMagickBackend.magickFormat(for: .jpeg) == "JPEG" && ImageMagickBackend.magickFormat(for: .webp) == "WEBP")
    }

    // MARK: - ffmpeg 인코더 기억 (SEC-A-11)

    @Test func ffmpegEncoderCacheFollowsBinaryChange() async throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        FFmpegBackend.clearEncoderCache()
        defer { FFmpegBackend.clearEncoderCache() }
        let script = directory.appending(path: "ffmpeg")
        func install(_ body: String, modified: Date) throws {
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755, .modificationDate: modified], ofItemAtPath: script.path)
        }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try install("echo ' A....D libvorbis            Vorbis'", modified: start)
        #expect(await FFmpegBackend.encoders(of: script).contains("libvorbis"))
        // 같은 경로의 ffmpeg 가 바뀌면 (brew upgrade) 다시 읽는다
        try install("echo ' A..X.D vorbis               Vorbis'", modified: start + 10)
        let upgraded = await FFmpegBackend.encoders(of: script)
        #expect(!upgraded.contains("libvorbis") && upgraded.contains("vorbis"))
        // 실패는 기억하지 않는다: 수정 시각이 같아도 다음 번에 다시 묻는다
        try install("exit 1", modified: start + 20)
        #expect(await FFmpegBackend.encoders(of: script).isEmpty)
        try install("echo ' A....D libvorbis            Vorbis'", modified: start + 20)
        #expect(await FFmpegBackend.encoders(of: script).contains("libvorbis"))
        // 모르면 내장 vorbis 로
        #expect(FFmpegBackend.arguments(for: .ogg, encoders: []) == ["-vn", "-sn", "-c:a", "vorbis", "-strict", "-2", "-ac", "2", "-q:a", "5"])
    }
}
