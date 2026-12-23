import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// iWork(Pages·Numbers·Keynote) 백엔드의 안전 (SEC-A-5): 원본 대신 작업 폴더의 사본을 열고, 사용자가 열어 둔 문서는 닫지 않고,
/// 톡톡이 띄운 앱만 그 앱을 쓰는 마지막 변환이 끝나고 잠시 뒤(새 변환이 없으면) 남은 문서가 없을 때 종료한다.
/// osascript·iWork 앱은 띄우지 않는다 (가짜 실행기 `FakeOsascript`, 가짜 시계 `FakeSleeper`). 파일은 테스트마다 새 임시 폴더 안에서만 만들고 지운다.
@Suite("iWork 백엔드", .serialized)
@MainActor
struct IWorkBackendTests {
    private static let pages = "com.apple.iWork.Pages"
    private static let numbers = "com.apple.iWork.Numbers"

    // MARK: - 도우미

    private struct Environment {
        let directory: URL
        let output: URL
        let settings: DragWheelSettings
        let sleeper: FakeSleeper
        let cleanup: () -> Void
    }

    /// 테스트 전용 설정(앱 위치는 임시 폴더 안의 빈 "Fake.app" 폴더: 있으면 설치된 것으로 본다), 비운 세션 장부, 가짜 시계.
    /// 정리할 때 장부를 먼저 비우고 멈춰 둔 기다림을 푼다: 깨어난 미룬 종료는 장부에 맞는 예약이 없어 아무것도 하지 않는다.
    private func makeEnvironment() throws -> Environment {
        let directory = try TestSupport.makeTemporaryDirectory()
        let output = directory.appending(path: "out", directoryHint: .isDirectory)
        let fakeApp = directory.appending(path: "Fake.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
        let defaults = TestSupport.makeDefaults("iwork")
        let settings = DragWheelSettings(defaults: defaults.defaults)
        for kind in [ConverterKind.pages, .numbers, .keynote] {
            settings.setToolPath(fakeApp.path, for: kind)
        }
        let sleeper = FakeSleeper()
        IWorkBackend.sessionLedger = IWorkSessionLedger()
        return Environment(directory: directory, output: output, settings: settings, sleeper: sleeper) {
            IWorkBackend.sessionLedger = IWorkSessionLedger()
            sleeper.releaseAll()
            defaults.cleanup()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func makeBackend(_ app: IWorkBackend.App, _ environment: Environment, _ fake: FakeOsascript) -> IWorkBackend {
        IWorkBackend(
            app: app, settings: environment.settings, runScript: fake.runner,
            isAppRunning: { _ in fake.isRunning() }, sleep: environment.sleeper.sleeper
        )
    }

    private func request(_ input: URL, format: FileFormat, to target: FileFormat, output: URL) -> ConversionRequest {
        ConversionRequest(
            input: input, inputFormat: format, target: target, output: output, multipleOutputDirectory: nil,
            baseName: input.deletingPathExtension().lastPathComponent, quality: 0.9, progress: { _ in }
        )
    }

    /// 한 파일 문서 흉내 (내용은 상관없다: 앱을 띄우지 않는다)
    private func makeDocument(in directory: URL, name: String) throws -> URL {
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        try Data("fake iWork document \(UUID().uuidString)".utf8).write(to: url)
        return url
    }

    /// 패키지 폴더 문서 흉내 (옛 iWork 형식: Index.zip, Data/…)
    private func makePackage(in directory: URL, name: String) throws -> URL {
        let url = directory.appending(path: name, directoryHint: .isDirectory)
        let data = url.appending(path: "Data", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try Data("index \(UUID().uuidString)".utf8).write(to: url.appending(path: "Index.zip", directoryHint: .notDirectory))
        try Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]).write(to: data.appending(path: "image.png", directoryHint: .notDirectory))
        return url
    }

    /// 파일이면 ["": 내용], 패키지 폴더면 [상대 경로: 내용] (폴더 항목은 빼고 파일만). 없으면 빈 사전.
    nonisolated static func snapshot(_ url: URL) -> [String: Data] {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return [:] }
        guard isDirectory.boolValue else { return ["": (try? Data(contentsOf: url)) ?? Data()] }
        var contents: [String: Data] = [:]
        for subpath in (try? fm.subpathsOfDirectory(atPath: url.path)) ?? [] {
            let item = url.appending(path: subpath, directoryHint: .notDirectory)
            var itemIsDirectory: ObjCBool = false
            if fm.fileExists(atPath: item.path, isDirectory: &itemIsDirectory), !itemIsDirectory.boolValue {
                contents[subpath] = (try? Data(contentsOf: item)) ?? Data()
            }
        }
        return contents
    }

    /// Finder 의 '잠금'(uchg)이 켜져 있는지 (링크는 따라가지 않는다)
    nonisolated static func isLocked(_ url: URL) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.immutable] as? Bool) ?? false
    }

    /// 그 항목이나, 폴더면 안의 어느 항목이라도 잠겨 있는지
    nonisolated static func hasLockedItem(_ url: URL) -> Bool {
        if isLocked(url) { return true }
        let subpaths = (try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []
        return subpaths.contains { isLocked(url.appending(path: $0)) }
    }

    private func setLocked(_ locked: Bool, _ urls: [URL]) throws {
        for url in urls {
            try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: url.path)
        }
    }

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    /// 스크립트에서 `on 이름(` 부터 `end 이름` 까지 (처리기 하나의 전문). "run" 은 `on run argv` 부터 `end run` 까지.
    private func handler(_ name: String, in script: String) -> String? {
        let opening = name == "run" ? "on run argv" : "on \(name)("
        guard let start = script.range(of: opening),
              let end = script.range(of: "end \(name)", range: start.upperBound..<script.endIndex) else { return nil }
        return String(script[start.lowerBound..<end.upperBound])
    }

    private func quitRequest(_ bundleIdentifier: String) -> [String] {
        ["-e", IWorkBackend.quitScript(bundleIdentifier: bundleIdentifier), IWorkBackend.copiesPrefix]
    }

    private func waitForQuitRequests(_ fake: FakeOsascript, _ count: Int) async {
        await TestSupport.waitUntil("종료 요청 \(count)번") { fake.quitRequests.count == count }
    }

    /// 미룬 종료 작업이 기다림에 들어설 때까지 (세션을 끝낸 뒤 새 작업으로 시작하므로 변환이 돌아온 직후에는 아직 없을 수 있다)
    private func waitForHeldDelays(_ sleeper: FakeSleeper, _ count: Int) async {
        await TestSupport.waitUntil("미룬 종료 \(count)개가 기다림") { sleeper.heldDelayCount == count }
    }

    /// 앱이 끝나 장부가 처음 상태로 돌아올 때까지
    private func waitForIdleLedger() async {
        await TestSupport.waitUntil("장부가 처음 상태로") { IWorkBackend.sessionLedger == IWorkSessionLedger() }
    }

    /// 깨운 미룬 종료 `count` 개가 기다림에서 돌아온 뒤, 장부를 확인할 틈을 준다 (확인하고 아무것도 하지 않는 경우를 보려고)
    private func settle(_ sleeper: FakeSleeper, delays count: Int) async {
        await TestSupport.waitUntil("미룬 종료 \(count)개가 깨어남") { sleeper.finishedDelays >= count }
        for _ in 0..<20 { await Task.yield() }
    }

    // MARK: - 스크립트 글

    @Test func conversionScriptClosesOnlyItsOwnDocumentAndNeverQuits() {
        let apps: [IWorkBackend.App] = [.pages, .numbers, .keynote]
        let targets: [FileFormat] = [.pdf, .pages, .numbers, .keynote, .docx, .rtf, .txt, .epub, .xlsx, .csv, .pptx]
        var checked = 0
        for app in apps {
            for target in targets {
                guard let action = IWorkBackend.scriptAction(app: app, target: target) else { continue }
                checked += 1
                let script = IWorkBackend.conversionScript(bundleIdentifier: app.bundleIdentifier, action: action)
                let label = "\(app) → \(target)"
                #expect(script.contains("tell application id \"\(app.bundleIdentifier)\""), "\(label)")
                #expect(occurrences(of: action, in: script) == 1, "\(label)")
                // 종료는 스크립트가 하지 않는다 (Swift 의 세션 장부가 정한다)
                #expect(!script.lowercased().contains("quit"), "\(label)")
                // 경로는 모두 argv 로 받는다
                #expect(script.contains("set inFile to POSIX file (item 1 of argv)"), "\(label)")
                #expect(script.contains("set outFile to POSIX file (item 2 of argv)"), "\(label)")
                #expect(script.contains("set ownedFolder to my normalizedPath(item 3 of argv)"), "\(label)")
                // 열기 전에 같은 파일의 문서가 이미 열려 있었는지 적어 둔다
                if let guardStart = script.range(of: "set wasOpen to false")?.lowerBound,
                   let openCall = script.range(of: "set theDoc to open inFile")?.lowerBound {
                    #expect(guardStart < openCall, "\(label): 열기 전에 확인해야 한다")
                } else {
                    Issue.record("\(label): 열기 전 확인 또는 열기가 없다")
                }
                #expect(script.contains("is inPath then set wasOpen to true"), "\(label)")
                // 닫기는 한 곳(closeOwnDocument, 전문은 아래 테스트가 고정한다)뿐이고, 성공·실패 두 길에서 부른다
                #expect(occurrences(of: "close theDoc saving no", in: script) == 1, "\(label)")
                #expect(occurrences(of: "my closeOwnDocument(theDoc, wasOpen, ownedFolder, outPath)", in: script) == 2, "\(label)")
                // 실패해도 원래 오류를 다시 던진다
                #expect(script.contains("error errMsg number errNum"), "\(label)")
            }
        }
        // Pages 6 (PDF·Pages·DOCX·RTF·TXT·EPUB), Numbers 4 (PDF·Numbers·XLSX·CSV), Keynote 3 (PDF·Keynote·PPTX)
        #expect(checked == 13)
    }

    /// 스크립트의 닫기 판단은 처리기 전문을 그대로 비교한다 (조각 포함 여부로는 `true or` 같은 변경을 놓친다).
    /// 규칙 자체는 `IWorkBackend.shouldClose` 의 표 테스트가 지킨다. 대응: `wasOpen` → `if wasOpen then return`,
    /// 빈 경로 → `docPath is ""`, 결과 경로 → `docPath is outPath`, 작업 폴더 안 → `docPath starts with ownedFolder` (ownedFolder 는 끝에 "/"),
    /// `normalizedPath` → 같은 이름의 처리기. 한쪽을 바꾸면 다른 쪽도 함께 바꾼다.
    @Test func closeDecisionInTheScriptIsPinnedHandlerByHandler() {
        for app in [IWorkBackend.App.pages, .numbers, .keynote] {
            let id = app.bundleIdentifier
            let script = IWorkBackend.conversionScript(bundleIdentifier: id, action: "export theDoc to outFile as PDF")
            #expect(handler("closeOwnDocument", in: script) == """
            on closeOwnDocument(theDoc, wasOpen, ownedFolder, outPath)
                if wasOpen then return
                try
                    set docPath to my documentPath(theDoc)
                    if docPath is "" or docPath is outPath or docPath starts with ownedFolder then
                        tell application id "\(id)" to close theDoc saving no
                    end if
                on error errMsg
                    log "close skipped: " & errMsg
                end try
            end closeOwnDocument
            """, "\(app)")
            #expect(handler("documentPath", in: script) == """
            on documentPath(theDoc)
                tell application id "\(id)" to set docFile to file of theDoc
                if docFile is missing value then return ""
                return my normalizedPath(POSIX path of docFile)
            end documentPath
            """, "\(app)")
            #expect(handler("normalizedPath", in: script) == """
            on normalizedPath(thePath)
                set thePath to thePath as text
                if thePath starts with "/private/" then set thePath to text 9 thru -1 of thePath
                if (length of thePath) > 1 and thePath ends with "/" then set thePath to text 1 thru -2 of thePath
                return thePath
            end normalizedPath
            """, "\(app)")
            // 닫기 판단에 넘기는 값도 같은 규칙으로 맞춘 것이다
            let lines = script.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            #expect(lines.contains("set outPath to my normalizedPath(item 2 of argv)"), "\(app)")
            #expect(lines.contains("set ownedFolder to my normalizedPath(item 3 of argv) & \"/\""), "\(app)")
            // 닫기 조건 줄은 하나뿐이다
            #expect(lines.filter { $0.hasPrefix("if docPath is") }.count == 1, "\(app)")
        }
    }

    /// `shouldClose` 표의 한 줄 (작업 폴더·결과 경로는 따로 주지 않으면 아래 기본값)
    struct CloseCase: Sendable, CustomTestStringConvertible {
        static let workFolder = "/var/folders/ab/cdef/T/toktok-iwork-1a2b3c4d"
        static let outputPath = "/Users/someone/Documents/보고서.pdf"

        let label: String
        let documentPath: String
        var wasOpen = false
        var workFolder = CloseCase.workFolder
        var outputPath = CloseCase.outputPath
        let expected: Bool

        var testDescription: String { label }
    }

    nonisolated static let closeCases: [CloseCase] = [
        CloseCase(label: "원본 (작업 폴더 밖)", documentPath: "/Users/someone/Documents/보고서.pages", expected: false),
        CloseCase(label: "이름만 같은 다른 문서", documentPath: "/Users/someone/Desktop/보고서.pages", expected: false),
        CloseCase(label: "파일 없는 문서 (가져온 새 문서)", documentPath: "", expected: true),
        CloseCase(label: "결과 경로 (save … in 뒤의 문서)", documentPath: CloseCase.outputPath, expected: true),
        CloseCase(label: "대소문자만 다른 결과 경로 (AppleScript 비교처럼)", documentPath: "/users/someone/documents/보고서.PDF", expected: true),
        CloseCase(label: "작업 폴더 안의 사본", documentPath: CloseCase.workFolder + "/보고서.pages", expected: true),
        CloseCase(label: "/private 가 붙은 사본 경로", documentPath: "/private" + CloseCase.workFolder + "/보고서.pages", expected: true),
        CloseCase(
            label: "/private 가 붙은 작업 폴더", documentPath: CloseCase.workFolder + "/보고서.pages",
            workFolder: "/private" + CloseCase.workFolder, expected: true
        ),
        CloseCase(
            label: "/private 가 붙은 결과 경로", documentPath: "/private/var/folders/ab/cdef/T/out/보고서.pdf",
            outputPath: "/var/folders/ab/cdef/T/out/보고서.pdf", expected: true
        ),
        CloseCase(label: "끝에 / 가 붙은 패키지 사본", documentPath: CloseCase.workFolder + "/발표.key/", expected: true),
        CloseCase(label: "작업 폴더 이름으로 시작하는 옆 폴더", documentPath: CloseCase.workFolder + "-other/보고서.pages", expected: false),
        CloseCase(label: "작업 폴더 자체", documentPath: CloseCase.workFolder, expected: false),
        CloseCase(label: "열기 전에 열려 있던 사본", documentPath: CloseCase.workFolder + "/보고서.pages", wasOpen: true, expected: false),
        CloseCase(label: "열기 전에 열려 있던 파일 없는 문서", documentPath: "", wasOpen: true, expected: false),
        CloseCase(label: "열기 전에 열려 있던 결과 경로", documentPath: CloseCase.outputPath, wasOpen: true, expected: false),
    ]

    @Test(arguments: IWorkBackendTests.closeCases)
    func closeDecision(_ row: CloseCase) {
        let decision = IWorkBackend.shouldClose(
            documentPath: row.documentPath, wasOpen: row.wasOpen, workFolder: row.workFolder, outputPath: row.outputPath
        )
        #expect(decision == row.expected, "\(row.label)")
    }

    @Test(arguments: [
        ("/private/var/folders/x", "/var/folders/x"),
        ("/private/var/folders/x/", "/var/folders/x"),
        ("/var/folders/x/", "/var/folders/x"),
        ("/private/", "/"),
        ("/private", "/private"),
        ("/privateer/x", "/privateer/x"),
        ("/", "/"),
        ("", ""),
    ])
    func normalizedPathMatchesTheScriptHandler(_ path: String, _ expected: String) {
        #expect(IWorkBackend.normalizedPath(path) == expected)
    }

    @Test func scriptActionsComeOnlyFromTheFormatTable() {
        #expect(IWorkBackend.scriptAction(app: .pages, target: .pdf) == "export theDoc to outFile as PDF")
        #expect(IWorkBackend.scriptAction(app: .pages, target: .pages) == "save theDoc in outFile")
        #expect(IWorkBackend.scriptAction(app: .numbers, target: .csv) == "export theDoc to outFile as CSV")
        #expect(IWorkBackend.scriptAction(app: .keynote, target: .pptx) == "export theDoc to outFile as Microsoft PowerPoint")
        #expect(IWorkBackend.scriptAction(app: .keynote, target: .docx) == nil)
        #expect(IWorkBackend.scriptAction(app: .numbers, target: .epub) == nil)
    }

    @Test func quitScriptClosesToktokCopiesThenQuitsOnlyWhenNoDocumentRemains() {
        let script = IWorkBackend.quitScript(bundleIdentifier: Self.numbers)
        let run = handler("run", in: script)
        #expect(run == """
        on run argv
            if application id "\(Self.numbers)" is running then
                my closeToktokCopies(item 1 of argv)
                with timeout of \(IWorkBackend.documentCountTimeoutSeconds) seconds
                    tell application id "\(Self.numbers)" to set remainingDocuments to (count of documents)
                end timeout
                if remainingDocuments is 0 then
                    ignoring application responses
                        tell application id "\(Self.numbers)" to quit
                    end ignoring
                else
                    error "documents remain: " & remainingDocuments
                end if
            end if
        end run
        """)
        // 처리기는 변환 스크립트·사본 닫기 스크립트와 같은 글이다
        #expect(handler("closeToktokCopies", in: script) == IWorkBackend.closeCopiesHandler(bundleIdentifier: Self.numbers))
        #expect(handler("documentPath", in: script) == IWorkBackend.documentPathHandler(bundleIdentifier: Self.numbers))
        #expect(handler("normalizedPath", in: script) == IWorkBackend.normalizedPathHandler)
        #expect(handler("documentPath", in: IWorkBackend.conversionScript(bundleIdentifier: Self.numbers, action: "x"))
            == IWorkBackend.documentPathHandler(bundleIdentifier: Self.numbers))
        // 뜻: 사본 닫기가 문서 수보다 먼저, quit 은 한 곳뿐이고 "남은 문서 0" 갈래 안, 답을 기다리지 않는 블록 안에 있다.
        let lines = (run ?? "").components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let quitLines = lines.indices.filter { lines[$0].hasSuffix(" to quit") }
        #expect(quitLines.count == 1)
        if let closeCopies = lines.firstIndex(of: "my closeToktokCopies(item 1 of argv)"),
           let count = lines.firstIndex(where: { $0.hasSuffix("(count of documents)") }),
           let countGuard = lines.firstIndex(of: "if remainingDocuments is 0 then"),
           let ignoring = lines.firstIndex(of: "ignoring application responses"),
           let otherwise = lines.firstIndex(of: "else"),
           let quit = quitLines.first {
            #expect(closeCopies < count && count < countGuard && countGuard < ignoring && ignoring < quit && quit < otherwise)
        } else {
            Issue.record("사본 닫기·남은 문서 확인·답 기다리지 않기·else 갈래 가운데 빠진 것이 있다")
        }
        // 종료 갈래 자체는 문서를 닫거나 버리지 않는다 (닫기는 사본 닫기 처리기만)
        #expect(!(run ?? "").contains("saving"))
    }

    /// 사본 닫기 처리기: 경로가 톡톡 사본 앞부분으로 시작하는 문서만, 파일 없는 문서(사용자의 새 문서일 수 있다)는 닫지 않는다
    @Test func closeCopiesHandlerClosesOnlyToktokCopies() {
        let handlerText = IWorkBackend.closeCopiesHandler(bundleIdentifier: Self.pages)
        let lines = handlerText.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        #expect(lines.contains("if docPath is not \"\" and docPath starts with copiesPrefix then"))
        #expect(lines.filter { $0.contains("saving no") }.count == 1)
        let script = IWorkBackend.closeCopiesScript(bundleIdentifier: Self.pages)
        #expect(handler("run", in: script) == """
        on run argv
            if application id "\(Self.pages)" is running then my closeToktokCopies(item 1 of argv)
        end run
        """)
        #expect(handler("closeToktokCopies", in: script) == handlerText)
        #expect(!script.contains(" to quit"))
        // 종료 스크립트의 앞부분은 작업 폴더 이름과 맞다
        #expect(IWorkBackend.copiesPrefix.hasSuffix("/toktok-\(IWorkBackend.workFolderLabel)-"))
        #expect(IWorkBackend.copiesPrefix == IWorkBackend.normalizedPath(FileManager.default.temporaryDirectory.path) + "/toktok-iwork-")
    }

    // MARK: - 세션 장부 (#expect 안에서는 mutating 메서드를 부를 수 없어 결과를 먼저 받는다)

    /// 앱이 끝날 때: 미뤄 둔 종료만 지금 보낸 것으로 바꾸고 그 앱들을 돌려준다 (진행 중·처음 상태는 그대로)
    @Test func ledgerHandsOverPendingQuitsAtTermination() throws {
        var ledger = IWorkSessionLedger()
        ledger.begin(app: Self.pages, isRunning: false)
        _ = ledger.end(app: Self.pages)
        ledger.begin(app: Self.numbers, isRunning: false)
        let pending = ledger.takePendingQuits()
        #expect(pending == [Self.pages])
        #expect(ledger.phase(app: Self.pages) == .quitSent)
        #expect(ledger.phase(app: Self.numbers) == .active(sessions: 1, launchedByToktok: true))
        let again = ledger.takePendingQuits()
        #expect(again.isEmpty)
    }

    @Test func ledgerDefersTheQuitOfAnAppToktokLaunched() throws {
        var ledger = IWorkSessionLedger()
        ledger.begin(app: Self.pages, isRunning: false)
        #expect(ledger.activeSessions(app: Self.pages) == 1)
        let ticketEnd = ledger.end(app: Self.pages)
        let ticket = try #require(ticketEnd)
        #expect(ledger.phase(app: Self.pages) == .quitPending(ticket: ticket))
        let quitNow = ledger.quitDelayElapsed(app: Self.pages, ticket: ticket)
        #expect(quitNow)
        #expect(ledger.phase(app: Self.pages) == .quitSent)
        // 같은 예약으로 다시 종료하지 않는다
        let again = ledger.quitDelayElapsed(app: Self.pages, ticket: ticket)
        #expect(!again)
        ledger.quitFinished(app: Self.pages)
        #expect(ledger == IWorkSessionLedger())
    }

    @Test func ledgerSchedulesTheQuitOnlyWhenTheLastOverlappingSessionEnds() {
        var ledger = IWorkSessionLedger()
        ledger.begin(app: Self.pages, isRunning: false)
        // 두 번째 세션이 시작할 때는 첫 세션이 띄운 앱이 떠 있다: 그래도 "톡톡이 띄움" 은 그대로
        ledger.begin(app: Self.pages, isRunning: true)
        #expect(ledger.activeSessions(app: Self.pages) == 2)
        let firstEnd = ledger.end(app: Self.pages)
        #expect(firstEnd == nil)
        #expect(ledger.phase(app: Self.pages) == .active(sessions: 1, launchedByToktok: true))
        let lastEnd = ledger.end(app: Self.pages)
        #expect(lastEnd != nil)
        #expect(ledger.activeSessions(app: Self.pages) == 0)
    }

    @Test func ledgerNeverQuitsAppThatWasAlreadyRunning() {
        var ledger = IWorkSessionLedger()
        ledger.begin(app: Self.pages, isRunning: true)
        // 사이에 앱이 꺼졌다 다시 떠도 첫 판정이 남는다
        ledger.begin(app: Self.pages, isRunning: false)
        let ends = [ledger.end(app: Self.pages), ledger.end(app: Self.pages)]
        #expect(ends == [nil, nil])
        #expect(ledger == IWorkSessionLedger())
    }

    @Test func ledgerNewSessionDuringTheDelayCancelsTheQuitAndKeepsTheLaunchRecord() throws {
        var ledger = IWorkSessionLedger()
        ledger.begin(app: Self.pages, isRunning: false)
        let firstEnd = ledger.end(app: Self.pages)
        let first = try #require(firstEnd)
        // 같은 묶음의 다음 파일: 앱은 톡톡이 띄운 채로 떠 있다
        ledger.begin(app: Self.pages, isRunning: true)
        #expect(ledger.phase(app: Self.pages) == .active(sessions: 1, launchedByToktok: true))
        // 취소된 예약의 시간이 지나도 종료하지 않는다
        let staleDuringSession = ledger.quitDelayElapsed(app: Self.pages, ticket: first)
        #expect(!staleDuringSession)
        #expect(ledger.activeSessions(app: Self.pages) == 1)
        let secondEnd = ledger.end(app: Self.pages)
        let second = try #require(secondEnd)
        #expect(second != first)
        // 늦게 깬 앞 예약은 뒤 예약을 앞당기지 않는다
        let staleAfterwards = ledger.quitDelayElapsed(app: Self.pages, ticket: first)
        #expect(!staleAfterwards)
        #expect(ledger.phase(app: Self.pages) == .quitPending(ticket: second))
        let quitNow = ledger.quitDelayElapsed(app: Self.pages, ticket: second)
        #expect(quitNow)
    }

    @Test func ledgerJudgesAfreshOnlyAfterTheQuitFinished() throws {
        var ledger = IWorkSessionLedger()
        ledger.begin(app: Self.pages, isRunning: false)
        let ticketEnd = ledger.end(app: Self.pages)
        let ticket = try #require(ticketEnd)
        let quitNow = ledger.quitDelayElapsed(app: Self.pages, ticket: ticket)
        #expect(quitNow)
        ledger.quitFinished(app: Self.pages)
        #expect(ledger == IWorkSessionLedger())
        // 다음 세션: 이번에는 사용자가 띄워 둔 앱
        ledger.begin(app: Self.pages, isRunning: true)
        let userAppEnd = ledger.end(app: Self.pages)
        #expect(userAppEnd == nil)
        // 그다음: 다시 꺼져 있었다
        ledger.begin(app: Self.pages, isRunning: false)
        let launchedAgainEnd = ledger.end(app: Self.pages)
        #expect(launchedAgainEnd != nil)
    }

    @Test func ledgerKeepsAppsApartAndIgnoresUnmatchedEvents() throws {
        var ledger = IWorkSessionLedger()
        let unmatchedEnd = ledger.end(app: Self.pages)
        let unmatchedElapsed = ledger.quitDelayElapsed(app: Self.pages, ticket: IWorkSessionLedger.Ticket())
        ledger.quitFinished(app: Self.pages)
        #expect(unmatchedEnd == nil)
        #expect(!unmatchedElapsed)
        #expect(ledger == IWorkSessionLedger())

        ledger.begin(app: Self.pages, isRunning: false)
        ledger.begin(app: Self.numbers, isRunning: true)
        let numbersEnd = ledger.end(app: Self.numbers)
        #expect(numbersEnd == nil)
        // 진행 중인 세션에는 종료 끝남이 오지 않는다 (와도 바꾸지 않는다)
        ledger.quitFinished(app: Self.pages)
        #expect(ledger.activeSessions(app: Self.pages) == 1)
        let ticketEnd = ledger.end(app: Self.pages)
        let ticket = try #require(ticketEnd)
        let extraEnd = ledger.end(app: Self.pages)
        #expect(extraEnd == nil)
        // 다른 앱의 예약표로는 종료하지 않는다
        let otherApp = ledger.quitDelayElapsed(app: Self.numbers, ticket: ticket)
        #expect(!otherApp)
        #expect(ledger.phase(app: Self.pages) == .quitPending(ticket: ticket))
        #expect(ledger.phase(app: Self.numbers) == .idle)
    }

    // MARK: - 백엔드 (가짜 실행기·가짜 시계)

    @Test func convertOpensACopyInAPrivateWorkFolderAndLeavesTheOriginalUntouched() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "분기 보고서 (최종).pages")
        let originalContents = Self.snapshot(original)
        let output = environment.output.appending(path: "분기 보고서 (최종).pdf", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        let backend = makeBackend(.pages, environment, fake)

        let produced = try await backend.convert(request(original, format: .pages, to: .pdf, output: output))

        #expect(produced == [output])
        #expect(fake.conversions.count == 1)
        let call = try #require(fake.conversions.first)
        // 앱에는 원본이 아니라 임시 작업 폴더 안의 같은 이름 사본을 넘긴다
        #expect(call.arguments.first == "-e")
        #expect(call.openedPath != original.path)
        #expect(URL(fileURLWithPath: call.openedPath).lastPathComponent == original.lastPathComponent)
        #expect(URL(fileURLWithPath: call.openedPath).deletingLastPathComponent().path == call.workFolder)
        #expect(URL(fileURLWithPath: call.workFolder).lastPathComponent.hasPrefix("toktok-iwork-"))
        #expect(call.workFolder.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(call.openedContents == originalContents)
        #expect(!call.openedIsSymbolicLink)
        #expect(call.outputPath == output.path)
        // 스크립트 글은 고정이고 경로를 담지 않는다 (argv 로만)
        #expect(call.script == IWorkBackend.conversionScript(bundleIdentifier: Self.pages, action: "export theDoc to outFile as PDF"))
        #expect(!call.script.contains(original.lastPathComponent))
        #expect(!call.script.contains(environment.directory.path))
        // 원본은 그대로, 작업 폴더는 사라진다
        #expect(Self.snapshot(original) == originalContents)
        #expect(!FileManager.default.fileExists(atPath: call.workFolder))
        // 처음에 떠 있지 않던(톡톡이 띄운) 앱은 바로 끄지 않고 미뤄 둔 뒤 한 번 종료한다
        #expect(fake.quitRequests.isEmpty)
        #expect(IWorkBackend.sessionLedger.phase(app: Self.pages) != .idle)
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        await waitForIdleLedger()
    }

    @Test func convertCopiesPackageDocumentsWhole() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makePackage(in: environment.directory, name: "발표.key")
        let originalContents = Self.snapshot(original)
        #expect(originalContents.count == 2)
        let output = environment.output.appending(path: "발표.pptx", directoryHint: .notDirectory)
        let fake = FakeOsascript(appIsRunning: true)
        let backend = makeBackend(.keynote, environment, fake)

        let produced = try await backend.convert(request(original, format: .keynote, to: .pptx, output: output))

        #expect(produced == [output])
        let call = try #require(fake.conversions.first)
        #expect(call.openedPath != original.path)
        #expect(call.openedContents == originalContents)
        #expect(call.script.contains("export theDoc to outFile as Microsoft PowerPoint"))
        #expect(Self.snapshot(original) == originalContents)
        #expect(!FileManager.default.fileExists(atPath: call.workFolder))
        // 이미 떠 있던 앱은 종료하지 않는다 (미뤄 둔 종료도 없다)
        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(fake.quitRequests.isEmpty)
        #expect(IWorkBackend.sessionLedger == IWorkSessionLedger())
    }

    @Test func convertOpensTheLinkedDocumentNotTheLink() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let target = try makeDocument(in: environment.directory, name: "원본.numbers")
        let link = environment.directory.appending(path: "바로가기.numbers", directoryHint: .notDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let fake = FakeOsascript(appIsRunning: true)
        let backend = makeBackend(.numbers, environment, fake)

        _ = try await backend.convert(request(link, format: .numbers, to: .pdf, output: environment.output.appending(path: "표.pdf")))

        let call = try #require(fake.conversions.first)
        // 링크를 복사하면 앱이 결국 원본을 연다: 가리키는 문서의 사본을 연다
        #expect(!call.openedIsSymbolicLink)
        #expect(call.openedContents == Self.snapshot(target))
        #expect(URL(fileURLWithPath: call.openedPath).lastPathComponent == "바로가기.numbers")
    }

    /// Finder 에서 '잠금' 을 켠 문서: copyItem 이 잠금까지 복사하므로, 사본의 잠금을 풀지 않으면 작업 폴더(문서 전체 사본)가 남는다
    @Test func lockedOriginalsLeaveNoWorkingCopyBehind() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let file = try makeDocument(in: environment.directory, name: "잠긴 보고서.pages")
        let package = try makePackage(in: environment.directory, name: "잠긴 발표.key")
        let lockedItems = [file, package, package.appending(path: "Data/image.png", directoryHint: .notDirectory)]
        try setLocked(true, lockedItems)
        // 정리(임시 폴더 지우기)보다 먼저 돈다
        defer { try? setLocked(false, lockedItems) }
        #expect(lockedItems.allSatisfy(Self.isLocked))
        let fake = FakeOsascript(appIsRunning: true)

        let pagesOutput = environment.output.appending(path: "잠긴 보고서.pdf", directoryHint: .notDirectory)
        let keynoteOutput = environment.output.appending(path: "잠긴 발표.pdf", directoryHint: .notDirectory)
        #expect(try await makeBackend(.pages, environment, fake).convert(request(file, format: .pages, to: .pdf, output: pagesOutput)) == [pagesOutput])
        #expect(try await makeBackend(.keynote, environment, fake).convert(request(package, format: .keynote, to: .pdf, output: keynoteOutput)) == [keynoteOutput])

        #expect(fake.conversions.count == 2)
        for call in fake.conversions {
            // 앱이 연 사본(패키지 안의 항목까지)은 잠겨 있지 않았고, 작업 폴더는 사라졌다
            #expect(!call.openedHasLockedItem, "\(call.openedPath)")
            #expect(!FileManager.default.fileExists(atPath: call.workFolder), "\(call.workFolder)")
        }
        // 원본의 잠금은 그대로다
        #expect(lockedItems.allSatisfy(Self.isLocked))
    }

    @Test func failingScriptStillRemovesTheWorkFolderAndQuitsTheLaunchedApp() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let originalContents = Self.snapshot(original)
        let fake = FakeOsascript()
        fake.failure = (1, "execution error: Not authorized to send Apple events to Pages. (-1743)")
        let backend = makeBackend(.pages, environment, fake)

        do {
            _ = try await backend.convert(request(original, format: .pages, to: .docx, output: environment.output.appending(path: "보고서.docx")))
            Issue.record("스크립트가 실패했는데 변환이 성공했다")
        } catch {
            #expect(error.localizedDescription.contains("자동화"), "\(error.localizedDescription)")
        }

        let call = try #require(fake.conversions.first)
        #expect(!FileManager.default.fileExists(atPath: call.workFolder))
        #expect(Self.snapshot(original) == originalContents)
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        await waitForIdleLedger()
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledConversionRemovesTheWorkFolderAndStillQuitsTheLaunchedApp() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let output = environment.output.appending(path: "보고서.pdf", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        fake.holdsConversions = true
        let backend = makeBackend(.pages, environment, fake)

        let conversion = request(original, format: .pages, to: .pdf, output: output)
        let task = Task { try await backend.convert(conversion) }
        await TestSupport.waitUntil("변환 스크립트가 기다림") { fake.heldCount == 1 }
        let call = try #require(fake.conversions.first)
        #expect(FileManager.default.fileExists(atPath: call.openedPath))
        task.cancel()
        fake.release(output: output)

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: call.workFolder))
        // 취소된 작업 안에서도 종료는 미뤄 두었다가 끝까지 보낸다 (미룬 종료는 취소를 물려받지 않는다)
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        await waitForIdleLedger()
    }

    /// 변환이 취소되면 스크립트 안의 사본 닫기가 돌지 못한다: 백엔드가 그 변환의 작업 폴더 안 문서만 닫고, 톡톡이 띄운 앱은 그대로 종료된다 (리뷰 H V1)
    @Test(.timeLimit(.minutes(1)))
    func cancelledConversionClosesItsLeftoverCopyAndTheAppStillQuits() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let output = environment.output.appending(path: "보고서.pdf", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        fake.holdsConversions = true
        let backend = makeBackend(.pages, environment, fake)

        let conversion = request(original, format: .pages, to: .pdf, output: output)
        let task = Task { try await backend.convert(conversion) }
        await TestSupport.waitUntil("변환 스크립트가 기다림") { fake.heldCount == 1 }
        let call = try #require(fake.conversions.first)
        task.cancel()
        fake.release(output: output)
        await #expect(throws: CancellationError.self) { try await task.value }

        #expect(fake.closeRequests == [IWorkBackend.normalizedPath(call.workFolder) + "/"], "그 변환의 작업 폴더만")
        #expect(fake.leftoverCopies.isEmpty, "사본 문서가 닫혔다")
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        await waitForIdleLedger()
        #expect(!fake.appIsRunning, "톡톡이 띄운 앱은 종료됐다")
    }

    /// 시간 초과로 osascript 가 끝났고 사본 닫기도 못 했어도: 종료 스크립트가 남은 사본을 먼저 닫고 앱을 끈다.
    /// 사용자가 그 사이 연 문서가 있으면 사본만 닫고 앱은 남는다 (리뷰 H V1)
    @Test(.timeLimit(.minutes(1)))
    func timedOutConversionLeavesNoCopyBehindAndKeepsUserDocuments() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let fake = FakeOsascript()
        fake.dies = ShellTimeoutStandIn()
        fake.closeCopiesFails = true
        let backend = makeBackend(.pages, environment, fake)

        let first = request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "1.pdf"))
        await #expect(throws: ShellTimeoutStandIn.self) { try await backend.convert(first) }
        #expect(fake.closeRequests.count == 1)
        #expect(fake.leftoverCopies.count == 1, "사본 닫기가 실패해 사본이 남았다")
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.leftoverCopies.isEmpty, "종료 스크립트가 남은 사본을 먼저 닫았다")
        await waitForIdleLedger()
        #expect(!fake.appIsRunning)

        // 다시: 이번에는 사용자가 그 사이 자기 문서를 열어 두었다
        fake.userDocuments = 1
        let second = request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "2.pdf"))
        await #expect(throws: ShellTimeoutStandIn.self) { try await backend.convert(second) }
        #expect(fake.leftoverCopies.count == 1)
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 2)
        #expect(fake.leftoverCopies.isEmpty, "사본은 닫는다")
        await waitForIdleLedger()
        #expect(fake.appIsRunning, "사용자 문서가 있으면 앱은 남는다")
        #expect(fake.userDocuments == 1)
    }

    /// 톡톡이 미룬 종료를 기다리는 중에 끝나면: 그 종료를 바로 따로 띄운 osascript 로 보낸다 (리뷰 H V4)
    @Test(.timeLimit(.minutes(1)))
    func pendingQuitIsSentRightAwayWhenToktokTerminates() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let fake = FakeOsascript()
        let backend = makeBackend(.pages, environment, fake)
        _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "a.pdf")))
        await waitForHeldDelays(environment.sleeper, 1)

        var launched: [[String]] = []
        IWorkBackend.sendPendingQuitsNow { launched.append($0) }
        #expect(launched == [quitRequest(Self.pages)])
        #expect(IWorkBackend.sessionLedger.phase(app: Self.pages) == .quitSent)
        // 깨어난 미룬 종료는 이미 보낸 종료를 다시 보내지 않는다
        environment.sleeper.elapseQuitDelays()
        await settle(environment.sleeper, delays: 1)
        #expect(fake.quitRequests.isEmpty)
        IWorkBackend.sendPendingQuitsNow { launched.append($0) }
        #expect(launched.count == 1, "미룬 종료가 없으면 아무것도 띄우지 않는다")
    }

    @Test(.timeLimit(.minutes(1)))
    func overlappingConversionsQuitOnlyAfterTheLastOneFinishes() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let first = environment.output.appending(path: "보고서.pdf", directoryHint: .notDirectory)
        let second = environment.output.appending(path: "보고서.docx", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        fake.holdsConversions = true
        let backend = makeBackend(.pages, environment, fake)

        let firstRequest = request(original, format: .pages, to: .pdf, output: first)
        let secondRequest = request(original, format: .pages, to: .docx, output: second)
        let firstTask = Task { try await backend.convert(firstRequest) }
        let secondTask = Task { try await backend.convert(secondRequest) }
        await TestSupport.waitUntil("두 변환 스크립트가 기다림") { fake.heldCount == 2 }
        #expect(IWorkBackend.sessionLedger.activeSessions(app: Self.pages) == 2)
        // 변환마다 따로 작업 폴더
        #expect(Set(fake.conversions.map(\.workFolder)).count == 2)

        fake.release(output: first)
        #expect(try await firstTask.value == [first])
        // 다른 변환이 아직 앱을 쓰고 있다: 종료를 미뤄 두지도 않는다
        #expect(IWorkBackend.sessionLedger.phase(app: Self.pages) == .active(sessions: 1, launchedByToktok: true))
        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(fake.quitRequests.isEmpty)

        fake.release(output: second)
        #expect(try await secondTask.value == [second])
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        for call in fake.conversions {
            #expect(!FileManager.default.fileExists(atPath: call.workFolder))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func overlappingConversionsNeverQuitAnAppThatWasAlreadyRunning() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let first = environment.output.appending(path: "보고서.pdf", directoryHint: .notDirectory)
        let second = environment.output.appending(path: "보고서.txt", directoryHint: .notDirectory)
        let fake = FakeOsascript(appIsRunning: true)
        fake.holdsConversions = true
        let backend = makeBackend(.pages, environment, fake)

        let firstRequest = request(original, format: .pages, to: .pdf, output: first)
        let secondRequest = request(original, format: .pages, to: .txt, output: second)
        let firstTask = Task { try await backend.convert(firstRequest) }
        let secondTask = Task { try await backend.convert(secondRequest) }
        await TestSupport.waitUntil("두 변환 스크립트가 기다림") { fake.heldCount == 2 }
        fake.release(output: second)
        #expect(try await secondTask.value == [second])
        fake.release(output: first)
        #expect(try await firstTask.value == [first])

        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(fake.quitRequests.isEmpty)
        #expect(IWorkBackend.sessionLedger == IWorkSessionLedger())
    }

    /// 여러 파일을 한 번에 변환하면 (ConversionAction 처럼 파일을 차례로) 앱은 한 번 뜨고, 마지막 파일 뒤에 한 번만 종료한다
    @Test(.timeLimit(.minutes(1)))
    func batchOfFilesQuitsTheLaunchedAppOnceAfterTheLastFile() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let fake = FakeOsascript()
        let backend = makeBackend(.pages, environment, fake)
        let names = ["1월", "2월", "3월"]

        for name in names {
            let original = try makeDocument(in: environment.directory, name: "\(name).pages")
            _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "\(name).pdf")))
        }

        #expect(fake.conversions.count == names.count)
        #expect(fake.launchCount == 1)
        // 파일 사이에 종료하지 않았다: 앞 파일들의 미룬 종료는 다음 파일이 취소했다
        #expect(fake.quitRequests.isEmpty)
        await waitForHeldDelays(environment.sleeper, names.count)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        await settle(environment.sleeper, delays: names.count)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        #expect(fake.conversionsWhileQuitting == 0)
        await waitForIdleLedger()
    }

    @Test(.timeLimit(.minutes(1)))
    func newSessionDuringTheQuitDelayCancelsThatQuit() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let first = environment.output.appending(path: "보고서.pdf", directoryHint: .notDirectory)
        let second = environment.output.appending(path: "보고서.docx", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        let backend = makeBackend(.pages, environment, fake)

        _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: first))
        await waitForHeldDelays(environment.sleeper, 1)
        fake.holdsConversions = true
        let secondRequest = request(original, format: .pages, to: .docx, output: second)
        let secondTask = Task { try await backend.convert(secondRequest) }
        await TestSupport.waitUntil("두 번째 변환 스크립트가 기다림") { fake.heldCount == 1 }
        // 첫 변환의 미룬 시간이 두 번째 변환 도중에 지난다: 취소된 예약이라 종료하지 않는다
        environment.sleeper.elapseQuitDelays()
        await settle(environment.sleeper, delays: 1)
        #expect(fake.quitRequests.isEmpty)
        #expect(IWorkBackend.sessionLedger.phase(app: Self.pages) == .active(sessions: 1, launchedByToktok: true))

        fake.release(output: second)
        #expect(try await secondTask.value == [second])
        // "톡톡이 띄움" 은 이어졌다: 두 번째 변환 뒤에 미뤄 두었다가 한 번 종료한다
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        #expect(fake.launchCount == 1)
    }

    /// 종료를 보낸 뒤 앱이 끝나기 전(종료 중)에 시작한 변환은 스크립트를 보내지 않고 기다렸다가, 앱이 끝난 뒤 처음처럼 판정한다
    @Test(.timeLimit(.minutes(1)))
    func newSessionAfterTheQuitWasSentWaitsUntilTheAppHasTerminated() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let second = environment.output.appending(path: "보고서.docx", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        fake.quitFinishesAfterChecks = nil
        let sleeper = environment.sleeper
        sleeper.holdsPolls = true
        let backend = makeBackend(.pages, environment, fake)

        _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "보고서.pdf")))
        await waitForHeldDelays(sleeper, 1)
        sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        // 종료를 보낸 작업이 앱이 끝나기를 지켜본다 (앱은 아직 종료 중)
        await TestSupport.waitUntil("종료를 지켜보는 확인") { sleeper.heldPollCount == 1 }
        #expect(fake.isQuitting)
        #expect(IWorkBackend.sessionLedger.phase(app: Self.pages) == .quitSent)

        let secondRequest = request(original, format: .pages, to: .docx, output: second)
        let secondTask = Task { try await backend.convert(secondRequest) }
        await TestSupport.waitUntil("두 번째 변환도 앱이 끝나기를 기다림") { sleeper.heldPollCount == 2 }
        // 종료 중인 앱에는 스크립트를 보내지 않았다
        #expect(fake.conversions.count == 1)

        // 앱이 실제로 끝난다
        fake.finishQuitting()
        sleeper.holdsPolls = false
        sleeper.tick()
        #expect(try await secondTask.value == [second])
        #expect(fake.conversions.count == 2)
        #expect(fake.conversionsWhileQuitting == 0)
        // 끝난 뒤 처음처럼 판정했다: 꺼져 있던 앱을 다시 띄웠으니 톡톡이 띄운 것 → 또 미뤄 두었다가 종료한다
        #expect(fake.launchCount == 2)
        fake.quitFinishesAfterChecks = 0
        await waitForHeldDelays(sleeper, 1)
        sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 2)
        await waitForIdleLedger()
    }

    /// 보낸 종료가 끝나지 않으면 (사용자가 종료를 취소하는 등) 제한 시간까지만 기다리고, 그 뒤에는 떠 있는 앱으로 다시 판정해 끄지 않는다
    @Test(.timeLimit(.minutes(1)))
    func quitThatNeverFinishesIsWaitedForOnlyUpToTheLimit() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let fake = FakeOsascript()
        fake.quitFinishesAfterChecks = nil
        let backend = makeBackend(.pages, environment, fake)

        _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "1.pdf")))
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        await waitForIdleLedger()
        // 확인 간격으로 제한 시간만큼 (가짜 시계라 실제로는 기다리지 않는다)
        let limitPolls = Int(IWorkBackend.terminationWaitLimit / IWorkBackend.terminationPollInterval)
        #expect(limitPolls > 1)
        #expect(environment.sleeper.pollCount == limitPolls)

        // 앱은 계속 떠 있다 (종료가 취소됐다): 다음 변환은 사용자의 앱으로 보고 끄지 않는다
        fake.abandonQuit()
        _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: environment.output.appending(path: "2.pdf")))
        #expect(environment.sleeper.pollCount == limitPolls)
        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(fake.quitRequests.count == 1)
        #expect(IWorkBackend.sessionLedger == IWorkSessionLedger())
    }

    /// 변환 도중 사용자가 톡톡이 띄운 앱에서 자기 문서를 열면, 종료 스크립트가 남은 문서를 보고 끄지 않는다
    @Test(.timeLimit(.minutes(1)))
    func userDocumentOpenedDuringTheConversionKeepsTheLaunchedAppRunning() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let output = environment.output.appending(path: "보고서.pdf", directoryHint: .notDirectory)
        let fake = FakeOsascript()
        fake.holdsConversions = true
        let backend = makeBackend(.pages, environment, fake)

        let conversion = request(original, format: .pages, to: .pdf, output: output)
        let task = Task { try await backend.convert(conversion) }
        await TestSupport.waitUntil("변환 스크립트가 기다림") { fake.heldCount == 1 }
        fake.userDocuments = 1
        fake.release(output: output)
        #expect(try await task.value == [output])

        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        #expect(fake.quitRequests == [quitRequest(Self.pages)])
        // 종료하지 않았다고 알렸으니 앱이 끝나기를 기다리지 않고 바로 처음 상태로
        await waitForIdleLedger()
        #expect(!fake.isQuitting)
        #expect(fake.appIsRunning)
        #expect(environment.sleeper.pollCount == 0)

        // 다음 변환: 사용자가 쓰고 있는 앱이므로 끄지 않는다
        fake.holdsConversions = false
        _ = try await backend.convert(request(original, format: .pages, to: .docx, output: environment.output.appending(path: "보고서.docx")))
        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(fake.quitRequests.count == 1)
        #expect(fake.appIsRunning)
    }

    @Test(.timeLimit(.minutes(1)))
    func sequentialConversionsAreJudgedAfresh() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "보고서.pages")
        let fake = FakeOsascript()
        let backend = makeBackend(.pages, environment, fake)
        func convert(_ name: String) async throws {
            _ = try await backend.convert(request(original, format: .pages, to: .pdf, output: environment.output.appending(path: name)))
        }

        try await convert("1.pdf")
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 1)
        await waitForIdleLedger()
        // 종료가 끝난 뒤 다시 꺼진 앱으로 시작: 또 톡톡이 띄운 것
        try await convert("2.pdf")
        #expect(fake.launchCount == 2)
        await waitForHeldDelays(environment.sleeper, 1)
        environment.sleeper.elapseQuitDelays()
        await waitForQuitRequests(fake, 2)
        await waitForIdleLedger()
        // 사용자가 앱을 띄워 두었다: 종료하지 않는다
        fake.appIsRunning = true
        try await convert("3.pdf")
        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(fake.quitRequests.count == 2)
        #expect(IWorkBackend.sessionLedger == IWorkSessionLedger())
    }

    @Test func missingAppOrUnsupportedTargetRunsNothing() async throws {
        let environment = try makeEnvironment()
        defer { environment.cleanup() }
        let original = try makeDocument(in: environment.directory, name: "발표.key")
        let fake = FakeOsascript()
        let backend = makeBackend(.keynote, environment, fake)

        // Keynote 로는 DOCX 를 만들 수 없다
        await #expect(throws: ActionError.self) {
            try await backend.convert(request(original, format: .keynote, to: .docx, output: environment.output.appending(path: "발표.docx")))
        }
        // 지정한 앱 위치가 없다
        environment.settings.setToolPath(environment.directory.appending(path: "없음.app").path, for: .keynote)
        await #expect(throws: ActionError.self) {
            try await backend.convert(request(original, format: .keynote, to: .pdf, output: environment.output.appending(path: "발표.pdf")))
        }

        #expect(fake.conversions.isEmpty)
        #expect(fake.quitRequests.isEmpty)
        #expect(environment.sleeper.heldDelayCount == 0)
        #expect(IWorkBackend.sessionLedger == IWorkSessionLedger())
    }
}

/// osascript 와 iWork 앱 대신 쓰는 가짜. 변환 스크립트(인자 5개)는 결과 파일을 써서 앱을 흉내 내고, 그 밖(종료 스크립트)은
/// `IWorkBackend.quitScript` 의 뜻대로 흉내 낸다: 앱이 떠 있고 사용자 문서(`userDocuments`)가 없을 때만 종료를 받아 "종료 중" 이 되고,
/// 문서가 있으면 끄지 않고 0 이 아닌 상태로 끝난다. 종료 중인 앱은 `quitFinishesAfterChecks` 번의 실행 확인 동안 아직 떠 있다
/// (nil 이면 `finishQuitting()`·`abandonQuit()` 까지). 종료 중인 앱에 온 변환 스크립트는 실제처럼 실패하고 `conversionsWhileQuitting` 에 센다.
@MainActor
private final class FakeOsascript {
    /// 변환 스크립트 호출 한 번: 받은 인자(["-e", 스크립트, 열 문서, 결과, 작업 폴더])와, 그때 열 문서의 상태
    struct Conversion {
        let arguments: [String]
        let openedContents: [String: Data]
        let openedIsSymbolicLink: Bool
        let openedHasLockedItem: Bool

        var script: String { arguments[1] }
        var openedPath: String { arguments[2] }
        var outputPath: String { arguments[3] }
        var workFolder: String { arguments[4] }
    }

    /// 앱이 떠 있는지 (종료 중이 아닐 때 `isRunning()` 이 돌려줄 값. 테스트가 "사용자가 띄웠다" 를 흉내 낼 때 바꾼다)
    var appIsRunning: Bool
    /// 사용자가 그 앱에서 연 문서 수 (톡톡의 사본은 변환 스크립트가 닫으므로 세지 않는다)
    var userDocuments = 0
    /// 종료를 받은 앱이 끝나기 전까지 "아직 떠 있음" 으로 답할 실행 확인 횟수 (nil 이면 테스트가 끝낼 때까지)
    var quitFinishesAfterChecks: Int? = 0
    /// 참이면 변환 스크립트가 `release(output:)` 까지 기다린다
    var holdsConversions = false
    /// 변환 스크립트의 실패 결과 (nil 이면 결과 파일을 쓰고 성공)
    var failure: IWorkBackend.ScriptResult?
    /// 있으면 변환 스크립트가 끝까지 돌지 못하고 이 오류로 죽는다 (시간 초과 흉내): 스크립트 안의 사본 닫기가 돌지 않는다
    var dies: Error?
    /// 참이면 사본 닫기 스크립트가 아무것도 닫지 못하고 실패한다
    var closeCopiesFails = false
    /// 열린 채 남은 톡톡 사본 문서의 경로 (변환이 죽거나 취소되면 남는다. 정상으로 끝나면 스크립트가 닫는다)
    private(set) var leftoverCopies: [String] = []
    /// 사본 닫기 스크립트가 받은 폴더 앞부분 (argv 1)
    private(set) var closeRequests: [String] = []
    private(set) var conversions: [Conversion] = []
    private(set) var quitRequests: [[String]] = []
    /// 꺼져 있던 앱이 변환 스크립트로 뜬 횟수
    private(set) var launchCount = 0
    /// 종료 중인 앱에 온 변환 스크립트 수 (백엔드가 기다렸으면 0)
    private(set) var conversionsWhileQuitting = 0
    private(set) var isQuitting = false
    private var quittingChecksLeft: Int?
    private var held: [(output: String, continuation: CheckedContinuation<Void, Never>)] = []

    init(appIsRunning: Bool = false) {
        self.appIsRunning = appIsRunning
    }

    var heldCount: Int { held.count }

    nonisolated var runner: IWorkBackend.ScriptRunner {
        { arguments in try await self.run(arguments) }
    }

    /// 백엔드의 실행 확인 (`isAppRunning`)
    func isRunning() -> Bool {
        guard isQuitting else { return appIsRunning }
        guard let left = quittingChecksLeft else { return true }
        guard left > 0 else {
            finishQuitting()
            return false
        }
        quittingChecksLeft = left - 1
        return true
    }

    /// 종료 중인 앱이 실제로 끝난다
    func finishQuitting() {
        isQuitting = false
        quittingChecksLeft = nil
        appIsRunning = false
        userDocuments = 0
        leftoverCopies = []
    }

    /// 종료 중이던 앱이 끝나지 않고 계속 떠 있다 (사용자가 종료를 취소하는 등)
    func abandonQuit() {
        isQuitting = false
        quittingChecksLeft = nil
        appIsRunning = true
    }

    func run(_ arguments: [String]) async throws -> IWorkBackend.ScriptResult {
        // 실제 실행기(Shell.run)처럼 이미 취소된 작업에서는 아무것도 하지 않고 CancellationError
        try Task.checkCancellation()
        guard arguments.count == 5 else {
            if arguments.count == 3, arguments[1].contains("if remainingDocuments is 0 then") { return quit(arguments) }
            if arguments.count == 3, arguments[1].contains("on closeToktokCopies") { return closeCopies(arguments) }
            Issue.record("알 수 없는 스크립트 인자: \(arguments.count)개")
            return (1, "unexpected script")
        }
        guard !isQuitting else {
            conversionsWhileQuitting += 1
            return (1, "execution error: Connection is invalid. (-609)")
        }
        let opened = URL(fileURLWithPath: arguments[2])
        // attributesOfItem 은 마지막 링크를 따라가지 않는다
        let fileType = (try? FileManager.default.attributesOfItem(atPath: opened.path))?[.type] as? FileAttributeType
        conversions.append(Conversion(
            arguments: arguments,
            openedContents: IWorkBackendTests.snapshot(opened),
            openedIsSymbolicLink: fileType == .typeSymbolicLink,
            openedHasLockedItem: IWorkBackendTests.hasLockedItem(opened)
        ))
        if !appIsRunning { launchCount += 1 }
        appIsRunning = true
        if holdsConversions {
            await withCheckedContinuation { continuation in
                held.append((arguments[3], continuation))
            }
            // 기다리는 동안 작업이 취소됐으면 CancellationError (Shell.run 은 osascript 를 끝내고 던진다): 스크립트 안의 닫기가 돌지 않아 사본이 남는다
            if Task.isCancelled {
                leftoverCopies.append(arguments[2])
                throw CancellationError()
            }
        }
        if let dies {
            leftoverCopies.append(arguments[2])
            throw dies
        }
        if let failure { return failure }
        try Data("%PDF-1.4 fake".utf8).write(to: URL(fileURLWithPath: arguments[3]))
        return (0, "")
    }

    /// 사본 닫기 스크립트의 뜻: 떠 있으면 경로가 argv 1 로 시작하는 사본 문서만 닫는다
    private func closeCopies(_ arguments: [String]) -> IWorkBackend.ScriptResult {
        closeRequests.append(arguments[2])
        guard appIsRunning else { return (0, "") }
        guard !closeCopiesFails else { return (1, "execution error: AppleEvent timed out. (-1712)") }
        leftoverCopies.removeAll { IWorkBackend.normalizedPath($0).hasPrefix(arguments[2]) }
        return (0, "")
    }

    /// 종료 스크립트의 뜻: 떠 있지 않으면 아무것도 하지 않고, 먼저 톡톡 사본(argv 1 로 시작)을 닫은 뒤
    /// 남은 문서가 있으면 끄지 않고 오류, 없으면 종료를 받는다 (답은 기다리지 않는다)
    private func quit(_ arguments: [String]) -> IWorkBackend.ScriptResult {
        quitRequests.append(arguments)
        guard arguments[0] == "-e", arguments[2] == IWorkBackend.copiesPrefix else {
            Issue.record("종료 스크립트의 사본 앞부분이 다르다: \(arguments[2])")
            return (1, "unexpected script")
        }
        guard appIsRunning || isQuitting else { return (0, "") }
        leftoverCopies.removeAll { IWorkBackend.normalizedPath($0).hasPrefix(arguments[2]) }
        guard userDocuments == 0, leftoverCopies.isEmpty else {
            return (1, "execution error: documents remain: \(userDocuments + leftoverCopies.count) (-2700)")
        }
        if !isQuitting {
            isQuitting = true
            quittingChecksLeft = quitFinishesAfterChecks
        }
        return (0, "")
    }

    /// 그 결과 경로로 기다리는 변환 스크립트를 풀어 준다
    func release(output: URL) {
        guard let index = held.firstIndex(where: { $0.output == output.path }) else {
            Issue.record("\(output.lastPathComponent) 로 기다리는 변환이 없다")
            return
        }
        held.remove(at: index).continuation.resume()
    }
}

/// 백엔드의 기다림(`IWorkBackend.Sleeper`) 대신 쓰는 가짜 시계: 실제 시간을 기다리지 않는다.
/// 미룬 종료(`IWorkBackend.quitDelay`)는 `elapseQuitDelays()` 까지 멈춰 두고, 종료 확인 간격은 바로 넘긴다 (`holdsPolls` 면 `tick()` 까지 멈춘다).
@MainActor
private final class FakeSleeper {
    var holdsPolls = false
    private var heldDelays: [CheckedContinuation<Void, Never>] = []
    private var heldPolls: [CheckedContinuation<Void, Never>] = []
    /// 종료 확인 간격으로 기다린 횟수
    private(set) var pollCount = 0
    /// 미룬 종료의 기다림에서 돌아온 수
    private(set) var finishedDelays = 0

    var heldDelayCount: Int { heldDelays.count }
    var heldPollCount: Int { heldPolls.count }

    nonisolated var sleeper: IWorkBackend.Sleeper {
        { duration in try await self.sleep(duration) }
    }

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        if duration == IWorkBackend.quitDelay {
            await withCheckedContinuation { heldDelays.append($0) }
            finishedDelays += 1
            return
        }
        #expect(duration == IWorkBackend.terminationPollInterval)
        pollCount += 1
        if holdsPolls {
            await withCheckedContinuation { heldPolls.append($0) }
        } else {
            await Task.yield()
        }
    }

    /// 지금 멈춰 있는 미룬 종료를 모두 지나가게 한다
    func elapseQuitDelays() {
        let delays = heldDelays
        heldDelays = []
        delays.forEach { $0.resume() }
    }

    /// 지금 멈춰 있는 종료 확인을 모두 다음 확인으로 넘긴다
    func tick() {
        let polls = heldPolls
        heldPolls = []
        polls.forEach { $0.resume() }
    }

    func releaseAll() {
        holdsPolls = false
        elapseQuitDelays()
        tick()
    }
}

/// Shell 의 시간 초과 오류 대신 쓰는 오류 (변환 스크립트가 끝까지 돌지 못하고 죽었다)
private struct ShellTimeoutStandIn: Error, Equatable {}
