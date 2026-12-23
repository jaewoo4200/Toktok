import AppKit
import SwiftUI
import Foundation
import Testing
import ToktokCore
@testable import Toktok

/// 클립보드 기록(F-13) 테스트 공용 도우미. 임시 폴더, 별도 UserDefaults 도메인, 이름 붙은 보드만 쓴다 (실제 클립보드·기록은 건드리지 않는다).
@MainActor
enum ClipboardFixture {
    static func makeSettings() -> ClipboardSettings {
        ClipboardSettings(defaults: TestSupport.makeDefaults("clipboard").defaults)
    }

    static func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.jaewoolee.toktok.tests.\(UUID().uuidString)"))
    }

    /// 단색 PNG
    static func pngData(width: Int, height: Int, color: NSColor = .systemTeal) -> Data {
        bitmap(width: width, height: height, color: color).representation(using: .png, properties: [:])!
    }

    /// 단색 TIFF
    static func tiffData(width: Int, height: Int, color: NSColor = .systemOrange) -> Data {
        bitmap(width: width, height: height, color: color).tiffRepresentation!
    }

    private static func bitmap(width: Int, height: Int, color: NSColor) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    static func isPNG(_ data: Data) -> Bool {
        data.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47])
    }

    static func textEntry(_ text: String, source: ClipboardSource? = nil, rtf: Data? = nil) -> ClipboardStore.NewEntry {
        ClipboardStore.NewEntry(kind: .text, fingerprint: ClipboardFingerprint.text(text), source: source, text: text, rtf: rtf)
    }

    static func rtf(_ text: String) -> Data {
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
        return try! attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    static let safari = ClipboardSource(bundleID: "com.apple.Safari", name: "Safari", path: "/Applications/Safari.app")
}

// MARK: - 저장소

@Suite("ClipboardStore")
@MainActor
struct ClipboardStoreTests {
    let directory: URL
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
    }

    /// 다른 톡톡 인스턴스(다른 DB 연결)가 기록을 맡고 있을 때, 이쪽의 `clip` 검색도 그쪽이 새로 쓴 행을 본다 (PRAGMA data_version)
    @Test func anotherConnectionSeesEntriesWrittenElsewhere() throws {
        let owner = try ClipboardStore(directory: directory)
        let reader = try ClipboardStore(directory: directory)
        #expect(reader.entries.isEmpty)
        #expect(!reader.reloadIfChangedElsewhere(), "바뀐 것이 없으면 다시 읽지 않는다")

        owner.add(ClipboardFixture.textEntry("소유 인스턴스가 쓴 것"), at: t0)
        #expect(reader.entries.isEmpty, "다시 읽기 전에는 옛 목록")
        #expect(reader.reloadIfChangedElsewhere())
        #expect(reader.entries.map(\.textPreview) == ["소유 인스턴스가 쓴 것"])
        #expect(!reader.reloadIfChangedElsewhere(), "한 번 읽은 뒤에는 변경 없음")

        // 자기 쓰기는 다시 읽기를 일으키지 않는다 (메모리 목록이 이미 맞다)
        reader.add(ClipboardFixture.textEntry("읽는 쪽이 쓴 것"), at: t0.addingTimeInterval(1))
        #expect(!reader.reloadIfChangedElsewhere())
        #expect(reader.entries.count == 2)
        // 소유 쪽은 읽는 쪽의 쓰기를 다시 읽는다
        #expect(owner.reloadIfChangedElsewhere())
        #expect(owner.entries.count == 2)
    }

    @Test func persistsAllKindsAcrossReopen() throws {
        let png = ClipboardFixture.pngData(width: 40, height: 20)
        do {
            let store = try ClipboardStore(directory: directory)
            store.add(ClipboardFixture.textEntry("첫 줄\n둘째 줄", source: ClipboardFixture.safari, rtf: ClipboardFixture.rtf("첫 줄")), at: t0)
            store.add(ClipboardStore.NewEntry(kind: .files, fingerprint: ClipboardFingerprint.files(["/tmp/a.txt", "/tmp/b.txt"]),
                                              filePaths: ["/tmp/a.txt", "/tmp/b.txt"]), at: t0.addingTimeInterval(1))
            store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:40x20:x", imagePNG: png, imageWidth: 40, imageHeight: 20,
                                              thumbnail: Data([1, 2, 3])), at: t0.addingTimeInterval(2))
            #expect(store.entries.map(\.kind) == [.image, .files, .text])
        }

        let reopened = try ClipboardStore(directory: directory)
        let entries = reopened.entries
        #expect(entries.map(\.kind) == [.image, .files, .text])

        let image = entries[0]
        #expect(image.imageWidth == 40 && image.imageHeight == 20)
        #expect(image.imageByteCount == png.count)
        #expect(image.thumbnail == Data([1, 2, 3]))
        #expect(try Data(contentsOf: reopened.imageURL(id: image.id)) == png)

        #expect(entries[1].filePaths == ["/tmp/a.txt", "/tmp/b.txt"])

        let text = entries[2]
        #expect(text.textPreview == "첫 줄\n둘째 줄")
        #expect(text.characterCount == 8)
        #expect(text.sourceName == "Safari")
        #expect(text.sourcePath == "/Applications/Safari.app")
        #expect(text.hasRichText)
        #expect(text.copiedAt == t0)
        #expect(reopened.text(for: text.id) == "첫 줄\n둘째 줄")
        #expect(reopened.richText(for: text.id) != nil)
        #expect(reopened.richText(for: entries[1].id) == nil)
    }

    @Test func duplicateContentTouchesExistingEntry() throws {
        let store = try ClipboardStore(directory: directory)
        let first = try #require(store.add(ClipboardFixture.textEntry("A"), at: t0))
        store.add(ClipboardFixture.textEntry("B"), at: t0.addingTimeInterval(10))
        let again = try #require(store.add(ClipboardFixture.textEntry("A", source: ClipboardFixture.safari), at: t0.addingTimeInterval(20)))

        #expect(again.id == first.id)
        #expect(store.entries.map(\.textPreview) == ["A", "B"])
        #expect(store.entries[0].copiedAt == t0.addingTimeInterval(20))
        #expect(store.entries[0].sourceName == "Safari")

        let reopened = try ClipboardStore(directory: directory)
        #expect(reopened.entries.map(\.textPreview) == ["A", "B"])
        #expect(reopened.entries[0].copiedAt == t0.addingTimeInterval(20))
    }

    @Test func longTextKeepsFullContentOnDisk() throws {
        let store = try ClipboardStore(directory: directory)
        let long = String(repeating: "가", count: ClipboardSearch.textLimit + 5000)
        let entry = try #require(store.add(ClipboardFixture.textEntry(long), at: t0))
        #expect(entry.textPreview.count == ClipboardSearch.textLimit)
        #expect(entry.characterCount == long.count)
        #expect(store.text(for: entry.id) == long)
        let reopened = try ClipboardStore(directory: directory)
        #expect(reopened.entries[0].textPreview.count == ClipboardSearch.textLimit)
        #expect(reopened.entries[0].characterCount == long.count)
    }

    @Test func deleteRemovesRowAndImageFile() throws {
        let store = try ClipboardStore(directory: directory)
        let image = try #require(store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:1", imagePNG: ClipboardFixture.pngData(width: 4, height: 4),
                                                                   imageWidth: 4, imageHeight: 4), at: t0))
        let text = try #require(store.add(ClipboardFixture.textEntry("keep"), at: t0))
        #expect(FileManager.default.fileExists(atPath: store.imageURL(id: image.id).path))

        store.delete(ids: [image.id])
        #expect(store.entries.map(\.id) == [text.id])
        #expect(!FileManager.default.fileExists(atPath: store.imageURL(id: image.id).path))
        #expect(try ClipboardStore(directory: directory).entries.map(\.id) == [text.id])
    }

    @Test func deleteAllEmptiesStoreAndImages() throws {
        let store = try ClipboardStore(directory: directory)
        store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:1", imagePNG: ClipboardFixture.pngData(width: 4, height: 4)), at: t0)
        store.add(ClipboardFixture.textEntry("x"), at: t0)
        store.deleteAll()
        #expect(store.entries.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.imagesDirectory.path).isEmpty)
        #expect(try ClipboardStore(directory: directory).entries.isEmpty)
    }

    @Test func pruneAppliesCountAndAge() throws {
        let store = try ClipboardStore(directory: directory)
        for index in 0..<5 {
            store.add(ClipboardFixture.textEntry("e\(index)"), at: t0.addingTimeInterval(Double(index) * 100))
        }
        // 기간: now - 450 초 이전(e0) 만료, 개수: 최신 3개만
        let removed = store.prune(maxCount: 3, maxAge: 450, now: t0.addingTimeInterval(500))
        #expect(removed == 2)
        #expect(store.entries.map(\.textPreview) == ["e4", "e3", "e2"])
        #expect(try ClipboardStore(directory: directory).entries.count == 3)
    }

    @Test func entriesStayNewestFirstWhenTimestampsArriveOutOfOrder() throws {
        let store = try ClipboardStore(directory: directory)
        store.add(ClipboardFixture.textEntry("late"), at: t0.addingTimeInterval(50))
        store.add(ClipboardFixture.textEntry("early"), at: t0)
        store.add(ClipboardFixture.textEntry("middle"), at: t0.addingTimeInterval(20))
        #expect(store.entries.map(\.textPreview) == ["late", "middle", "early"])
    }

    /// 두 톡톡 인스턴스가 같은 DB 를 쓸 때: 상대가 넣은 같은 내용은 새 행으로 넣지 않고 그 행을 갱신한다
    @Test func secondStoreOnSameDatabaseReusesExistingRow() throws {
        let first = try ClipboardStore(directory: directory)
        let second = try ClipboardStore(directory: directory)
        let original = try #require(first.add(ClipboardFixture.textEntry("같은 내용"), at: t0))
        let png = ClipboardFixture.pngData(width: 6, height: 6)
        let image = try #require(first.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:6x6:same", imagePNG: png,
                                                                   imageWidth: 6, imageHeight: 6), at: t0.addingTimeInterval(1)))
        #expect(second.entries.isEmpty, "두 번째 저장소는 첫 저장소가 넣기 전에 열었다")

        let again = try #require(second.add(ClipboardFixture.textEntry("같은 내용", source: ClipboardFixture.safari), at: t0.addingTimeInterval(10)))
        #expect(again.id == original.id)
        #expect(again.copiedAt == t0.addingTimeInterval(10))
        #expect(again.sourceName == "Safari")
        let imageAgain = try #require(second.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:6x6:same", imagePNG: png,
                                                                        imageWidth: 6, imageHeight: 6), at: t0.addingTimeInterval(11)))
        #expect(imageAgain.id == image.id)
        #expect(second.entries.map(\.id) == [image.id, original.id])
        // 메모리에 들어온 뒤로는 평소처럼 메모리에서 찾는다
        #expect(second.add(ClipboardFixture.textEntry("같은 내용"), at: t0.addingTimeInterval(12))?.id == original.id)

        let third = try ClipboardStore(directory: directory)
        #expect(third.entries.count == 2)
        #expect(third.entries.map(\.id) == [original.id, image.id])
        #expect(third.entries[0].copiedAt == t0.addingTimeInterval(12))
        #expect(third.entries[0].sourceName == "Safari", "source 없는 갱신은 복사한 앱을 지우지 않는다")
        #expect(third.text(for: original.id) == "같은 내용")
        #expect(try Data(contentsOf: third.imageURL(id: image.id)) == png)
        #expect(try FileManager.default.contentsOfDirectory(atPath: third.imagesDirectory.path).count == 1)
    }

    @Test func directoryIsPrivate() throws {
        _ = try ClipboardStore(directory: directory)
        let permissions = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int
        #expect(permissions == 0o700)
    }
}

// MARK: - 감시

@Suite("ClipboardMonitor")
@MainActor
struct ClipboardMonitorTests {
    let directory: URL
    let pasteboard = ClipboardFixture.makePasteboard()
    let settings = ClipboardFixture.makeSettings()
    let store: ClipboardStore
    let source = SourceBox()
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// 테스트가 바꿀 수 있는 "맨 앞 앱"
    @MainActor
    final class SourceBox {
        var value: ClipboardSource? = ClipboardFixture.safari
    }

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        store = try ClipboardStore(directory: directory)
    }

    func makeMonitor() -> ClipboardMonitor {
        let source = self.source
        return ClipboardMonitor(pasteboard: pasteboard, store: store, settings: settings, currentSource: { source.value })
    }

    func copy(_ text: String, extraTypes: [String] = []) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        for type in extraTypes {
            pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType(type))
        }
    }

    @Test func contentsPresentAtStartAreNotRecorded() {
        copy("before")
        let monitor = makeMonitor()
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)
    }

    @Test func recordsPlainAndRichText() {
        let monitor = makeMonitor()
        pasteboard.clearContents()
        pasteboard.setData(ClipboardFixture.rtf("굵은 글씨"), forType: .rtf)
        pasteboard.setString("굵은 글씨", forType: .string)
        monitor.poll(now: t0)
        monitor.poll(now: t0.addingTimeInterval(0.5))

        #expect(store.entries.count == 1)
        let entry = store.entries[0]
        #expect(entry.kind == .text)
        #expect(entry.textPreview == "굵은 글씨")
        #expect(entry.hasRichText)
        #expect(entry.sourceBundleID == "com.apple.Safari")
        #expect(entry.copiedAt == t0)
    }

    @Test(arguments: ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "com.agilebits.onepassword"])
    func skipsConcealedContent(marker: String) {
        let monitor = makeMonitor()
        copy("secret-password", extraTypes: [marker])
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)
    }

    @Test func recordsConcealedContentWhenOptionIsOff() {
        settings.skipsConcealed = false
        let monitor = makeMonitor()
        copy("not so secret", extraTypes: ["org.nspasteboard.ConcealedType"])
        monitor.poll(now: t0)
        #expect(store.entries.count == 1)
    }

    @Test func skipsExcludedApps() {
        let monitor = makeMonitor()
        source.value = ClipboardSource(bundleID: "com.apple.Passwords", name: "암호", path: nil)
        copy("from passwords")
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)

        settings.excludedBundleIDs = []
        copy("from passwords again")
        monitor.poll(now: t0)
        #expect(store.entries.count == 1)
    }

    @Test func respectsKindTogglesAndMasterSwitch() {
        let monitor = makeMonitor()
        settings.recordsText = false
        copy("text off")
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)

        settings.recordsText = true
        settings.isEnabled = false
        copy("all off")
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)

        // 다시 켜도 꺼져 있던 동안 복사한 내용은 기록하지 않는다 (다음 변경부터)
        settings.isEnabled = true
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)
        copy("on again")
        monitor.poll(now: t0)
        #expect(store.entries.map(\.textPreview) == ["on again"])
    }

    @Test func repeatedCopyOfSameContentOnlyUpdatesTime() {
        let monitor = makeMonitor()
        copy("same")
        monitor.poll(now: t0)
        copy("other")
        monitor.poll(now: t0.addingTimeInterval(1))
        copy("same")
        monitor.poll(now: t0.addingTimeInterval(2))
        copy("same")
        monitor.poll(now: t0.addingTimeInterval(3))

        #expect(store.entries.map(\.textPreview) == ["same", "other"])
        #expect(store.entries[0].copiedAt == t0.addingTimeInterval(3))
    }

    @Test func recordsFileURLs() throws {
        let fileURL = directory.appending(path: "보고서.txt")
        try Data("x".utf8).write(to: fileURL)
        let monitor = makeMonitor()
        pasteboard.clearContents()
        pasteboard.writeObjects([fileURL as NSURL])
        monitor.poll(now: t0)

        #expect(store.entries.count == 1)
        #expect(store.entries[0].kind == .files)
        #expect(store.entries[0].filePaths == [fileURL.path])
    }

    @Test func recordsPNGAsIs() async throws {
        let png = ClipboardFixture.pngData(width: 300, height: 200)
        let monitor = makeMonitor()
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        monitor.poll(now: t0)
        await monitor.pendingImageWork?.value

        let entry = try #require(store.entries.first)
        #expect(entry.kind == .image)
        #expect(entry.imageWidth == 300 && entry.imageHeight == 200)
        #expect(try Data(contentsOf: store.imageURL(id: entry.id)) == png)
        let thumbnail = try #require(entry.thumbnail)
        #expect(ClipboardFixture.isPNG(thumbnail))
        let thumbnailImage = try #require(NSBitmapImageRep(data: thumbnail))
        #expect(max(thumbnailImage.pixelsWide, thumbnailImage.pixelsHigh) <= ClipboardImage.thumbnailPixelSize)
    }

    @Test func convertsTIFFToPNG() async throws {
        let monitor = makeMonitor()
        pasteboard.clearContents()
        pasteboard.setData(ClipboardFixture.tiffData(width: 64, height: 48), forType: .tiff)
        monitor.poll(now: t0)
        await monitor.pendingImageWork?.value

        let entry = try #require(store.entries.first)
        #expect(entry.imageWidth == 64 && entry.imageHeight == 48)
        let stored = try Data(contentsOf: store.imageURL(id: entry.id))
        #expect(ClipboardFixture.isPNG(stored))
        #expect(entry.imageByteCount == stored.count)
    }

    @Test func sameImageCopiedTwiceIsOneEntry() async throws {
        let png = ClipboardFixture.pngData(width: 10, height: 10, color: .systemPink)
        let monitor = makeMonitor()
        for second in 0..<2 {
            pasteboard.clearContents()
            pasteboard.setData(png, forType: .png)
            monitor.poll(now: t0.addingTimeInterval(Double(second)))
            await monitor.pendingImageWork?.value
        }
        #expect(store.entries.count == 1)
        #expect(store.entries[0].copiedAt == t0.addingTimeInterval(1))
    }

    @Test func skipCurrentContentsIgnoresOwnWrite() {
        let monitor = makeMonitor()
        copy("written by toktok")
        monitor.skipCurrentContents()
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)
    }

    @Test func skipsTextOverSizeLimit() {
        let monitor = makeMonitor()
        monitor.maxTextBytes = 16
        copy(String(repeating: "가", count: 6))  // UTF-8 18바이트
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)

        copy("small")
        monitor.poll(now: t0.addingTimeInterval(1))
        let exact = String(repeating: "a", count: 16)  // 상한과 같으면 기록한다
        copy(exact)
        monitor.poll(now: t0.addingTimeInterval(2))
        #expect(store.entries.map(\.textPreview) == [exact, "small"])
    }

    /// RTF 만 올린 보드. NSPasteboard 가 RTF 를 평문으로 바꿔 주기도 하므로 어느 경로든 지켜야 할 것만 본다.
    @Test func richTextOnlyContentRespectsSizeLimits() {
        let monitor = makeMonitor()
        let rtf = ClipboardFixture.rtf("서식만 있는 글")
        monitor.maxTextBytes = 4  // RTF 에서 나온 평문도 상한을 지킨다
        pasteboard.clearContents()
        pasteboard.setData(rtf, forType: .rtf)
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty)

        monitor.maxTextBytes = ClipboardMonitor.defaultMaxTextBytes
        monitor.maxRichTextBytes = rtf.count - 1  // 상한을 넘는 RTF 는 저장하지 않는다
        pasteboard.clearContents()
        pasteboard.setData(rtf, forType: .rtf)
        monitor.poll(now: t0.addingTimeInterval(1))
        #expect(store.entries.allSatisfy { !$0.hasRichText })
        #expect(store.entries.allSatisfy { store.richText(for: $0.id) == nil })
    }

    @Test func dropsOversizedRichTextButKeepsPlainText() {
        let monitor = makeMonitor()
        let rtf = ClipboardFixture.rtf("굵은 글씨")
        monitor.maxRichTextBytes = rtf.count - 1
        pasteboard.clearContents()
        pasteboard.setData(rtf, forType: .rtf)
        pasteboard.setString("굵은 글씨", forType: .string)
        monitor.poll(now: t0)

        #expect(store.entries.map(\.textPreview) == ["굵은 글씨"])
        #expect(store.entries.first?.hasRichText == false)
    }

    @Test func skipsImageOverSizeLimit() async throws {
        let png = ClipboardFixture.pngData(width: 20, height: 20)
        let monitor = makeMonitor()
        monitor.maxImageBytes = png.count - 1
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        monitor.poll(now: t0)
        await monitor.pendingImageWork?.value
        #expect(store.entries.isEmpty)
        #expect(monitor.pendingImageWork == nil, "상한을 넘으면 변환도 시작하지 않는다")

        monitor.maxImageBytes = png.count
        pasteboard.clearContents()
        pasteboard.setData(png, forType: .png)
        monitor.poll(now: t0.addingTimeInterval(1))
        await monitor.pendingImageWork?.value
        let entry = try #require(store.entries.first)
        #expect(entry.kind == .image)
        #expect(try Data(contentsOf: store.imageURL(id: entry.id)) == png)
    }

    @Test func recordingPrunesToMaxEntries() {
        settings.maxEntries = 2
        let monitor = makeMonitor()
        for index in 0..<4 {
            copy("item \(index)")
            monitor.poll(now: t0.addingTimeInterval(Double(index)))
        }
        #expect(store.entries.map(\.textPreview) == ["item 3", "item 2"])
    }

    // MARK: - 스니펫 붙여넣기의 임시 쓰기·복원 (SNIP-1, SNIP-8)

    /// 이 suite 의 보드·출처로 기록을 돌리는 ClipboardHistory. 스니펫 경로가 실제로 부르는 `noteSelfWrite` 를 시험한다.
    /// 저장소는 suite 의 `store` 와 같은 폴더지만 따로 연 것이므로 단언은 `history.entries` 로 한다.
    private func makeHistory() throws -> (ClipboardHistory, ClipboardMonitor) {
        let source = self.source
        let history = ClipboardHistory(settings: settings, directory: directory, pasteboard: pasteboard, currentSource: { source.value })
        let monitor = try #require(history.startMonitoring(timer: false))
        return (history, monitor)
    }

    /// 실제 키 이벤트는 만들지 않는 자동 확장 (이 suite 의 보드에 쓰고 짧게 기다렸다 되돌린다)
    private func makeExpander(history: ClipboardHistory) -> KeystrokeSnippetExpander {
        KeystrokeSnippetExpander(
            restoreScheduler: ClipboardRestoreScheduler(pasteboard: pasteboard, delay: .milliseconds(50)),
            isTrusted: { true },
            post: { _, _ in },
            onSelfWrite: { history.noteSelfWrite() }
        )
    }

    @Test func snippetClipboardRestoreIsNotRecordedAsNewCopy() async throws {
        defer { pasteboard.releaseGlobally() }
        let (history, monitor) = try makeHistory()
        source.value = ClipboardSource(bundleID: "com.bitwarden.desktop", name: "Bitwarden", path: nil)
        copy("secret")
        monitor.poll(now: t0)
        #expect(history.entries.isEmpty, "제외 앱에서 복사한 것은 기록하지 않는다")

        // 일반 앱에서 스니펫 자동 확장: 스냅샷 → 임시 쓰기 → (폴링) → 복원 → 폴링
        source.value = ClipboardFixture.safari
        #expect(await makeExpander(history: history).expand(text: "-- 톡톡", deleting: 4, restoresClipboard: true))
        monitor.poll(now: t0.addingTimeInterval(1))
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "secret" }
        monitor.poll(now: t0.addingTimeInterval(2))
        #expect(!history.entries.contains { $0.textPreview == "secret" }, "되돌린 비밀값이 지금 앞 앱 출처의 새 복사로 기록되지 않는다")
        #expect(history.entries.isEmpty, "임시 스니펫도 기록하지 않는다")
    }

    /// D-snippets-2: 같은 보드를 따로 감시하는 다른 톡톡 인스턴스(저장소도 따로)도 복원된 원래 내용을 새 복사로 기록하지 않는다.
    /// 자기 쓰기 알림(`noteSelfWrite`)은 그 프로세스의 감시만 건너뛰므로 보드에 함께 쓴 자기 쓰기 표식으로 거른다.
    @Test func snippetClipboardRestoreIsNotRecordedByAnotherInstance() async throws {
        defer { pasteboard.releaseGlobally() }
        let (history, monitor) = try makeHistory()
        let otherDirectory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: otherDirectory) }
        let otherStore = try ClipboardStore(directory: otherDirectory)
        let source = self.source
        let other = ClipboardMonitor(pasteboard: pasteboard, store: otherStore, settings: ClipboardFixture.makeSettings(), currentSource: { source.value })

        source.value = ClipboardSource(bundleID: "com.bitwarden.desktop", name: "Bitwarden", path: nil)
        copy("secret")
        monitor.poll(now: t0)
        other.poll(now: t0)
        #expect(otherStore.entries.isEmpty, "제외 앱에서 복사한 것은 어느 인스턴스도 기록하지 않는다")

        source.value = ClipboardFixture.safari
        #expect(await makeExpander(history: history).expand(text: "-- 톡톡", deleting: 4, restoresClipboard: true))
        other.poll(now: t0.addingTimeInterval(1))
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "secret" }
        #expect(SnippetClipboardFixture.types(of: pasteboard).contains(ToktokSelfWrite.type), "복원한 보드에 자기 쓰기 표식이 있다")
        other.poll(now: t0.addingTimeInterval(2))
        monitor.poll(now: t0.addingTimeInterval(2))
        #expect(otherStore.entries.isEmpty, "다른 인스턴스도 되돌린 비밀값을 지금 앞 앱 출처의 새 복사로 기록하지 않는다")
        #expect(history.entries.isEmpty)
    }

    @Test func snippetClipboardRestoreKeepsExistingEntrySourceAndTime() async throws {
        defer { pasteboard.releaseGlobally() }
        let (history, monitor) = try makeHistory()
        source.value = ClipboardSource(bundleID: "com.apple.TextEdit", name: "TextEdit", path: nil)
        copy("hello")
        monitor.poll(now: t0)
        #expect(history.entries.map(\.textPreview) == ["hello"])

        source.value = ClipboardFixture.safari
        #expect(await makeExpander(history: history).expand(text: "-- 톡톡", deleting: 4, restoresClipboard: true))
        monitor.poll(now: t0.addingTimeInterval(1))
        await TestSupport.waitUntil("복원") { self.pasteboard.string(forType: .string) == "hello" }
        monitor.poll(now: t0.addingTimeInterval(2))
        let entries = history.entries
        #expect(entries.count == 1)
        #expect(entries.first?.sourceBundleID == "com.apple.TextEdit", "출처를 스니펫을 친 앱으로 덮어쓰지 않는다")
        #expect(entries.first?.copiedAt == t0, "복사 시각을 바꾸지 않는다")
    }

    @Test func ownTransientWriteIsNotRecordedWhenConcealedOptionIsOff() {
        defer { pasteboard.releaseGlobally() }
        settings.skipsConcealed = false
        let monitor = makeMonitor()
        copy("snippet", extraTypes: ["org.nspasteboard.TransientType"])
        monitor.poll(now: t0)
        #expect(store.entries.isEmpty, "임시 표식은 '숨김 항목 제외' 설정과 상관없이 기록하지 않는다")
        copy("not so secret", extraTypes: ["org.nspasteboard.ConcealedType"])
        monitor.poll(now: t0.addingTimeInterval(1))
        #expect(store.entries.map(\.textPreview) == ["not so secret"], "숨김 표식은 설정을 따른다")
    }
}

// MARK: - 기록 (보드에 다시 쓰기, 검색)

@Suite("ClipboardHistory")
@MainActor
struct ClipboardHistoryTests {
    let directory: URL
    let pasteboard = ClipboardFixture.makePasteboard()
    let history: ClipboardHistory

    init() throws {
        directory = try TestSupport.makeTemporaryDirectory()
        history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: directory,
            pasteboard: pasteboard,
            currentSource: { ClipboardFixture.safari }
        )
        history.startMonitoring(timer: false)
    }

    var store: ClipboardStore { history.store! }

    @Test func writeRestoresRichTextAndPlainText() throws {
        let entry = try #require(store.add(ClipboardFixture.textEntry("서식", rtf: ClipboardFixture.rtf("서식")), at: Date(timeIntervalSince1970: 0)))
        store.add(ClipboardFixture.textEntry("newer"), at: Date(timeIntervalSince1970: 10))

        try history.write(entryID: entry.id)
        #expect(pasteboard.string(forType: .string) == "서식")
        #expect(pasteboard.data(forType: .rtf) != nil)
        // 다시 쓴 항목은 맨 앞으로
        #expect(history.entries.first?.id == entry.id)

        try history.write(entryID: entry.id, plainText: true)
        #expect(pasteboard.string(forType: .string) == "서식")
        #expect(pasteboard.data(forType: .rtf) == nil)

        // 톡톡이 쓴 내용은 새 복사로 기록하지 않는다
        history.monitor?.poll()
        #expect(history.entries.count == 2)
    }

    /// D-snippets-2: 기록 항목을 다시 쓴 보드에는 자기 쓰기 표식이 있어, 같은 보드를 따로 감시하는 다른 톡톡 인스턴스도 새 복사로 세지 않는다
    @Test func writtenEntryIsNotRecordedByAnotherInstance() throws {
        defer { pasteboard.releaseGlobally() }
        let otherDirectory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: otherDirectory) }
        let otherStore = try ClipboardStore(directory: otherDirectory)
        let other = ClipboardMonitor(pasteboard: pasteboard, store: otherStore, settings: ClipboardFixture.makeSettings(), currentSource: { ClipboardFixture.safari })
        let text = try #require(store.add(ClipboardFixture.textEntry("서식", rtf: ClipboardFixture.rtf("서식")), at: Date(timeIntervalSince1970: 0)))
        let png = ClipboardFixture.pngData(width: 8, height: 8)
        let image = try #require(store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:8x8:b", imagePNG: png, imageWidth: 8, imageHeight: 8), at: Date()))
        for (id, plainText) in [(text.id, false), (text.id, true), (image.id, false)] {
            try history.write(entryID: id, plainText: plainText)
            #expect(pasteboard.types?.contains(ToktokSelfWrite.type) == true)
            other.poll()
            #expect(otherStore.entries.isEmpty, "다른 인스턴스도 기록 다시 쓰기를 새 복사로 세지 않는다")
        }
        #expect(pasteboard.data(forType: .png) == png, "표식을 더해도 내용은 그대로다")
    }

    @Test func writeRestoresImageAsPNGAndTIFF() throws {
        let png = ClipboardFixture.pngData(width: 8, height: 8)
        let entry = try #require(store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:8x8:a", imagePNG: png, imageWidth: 8, imageHeight: 8), at: Date()))
        try history.write(entryID: entry.id)
        #expect(pasteboard.data(forType: .png) == png)
        #expect(pasteboard.data(forType: .tiff) != nil)
    }

    @Test func writeRestoresFilesOrTheirPaths() throws {
        let existing = directory.appending(path: "a.txt")
        try Data().write(to: existing)
        let paths = [existing.path, "/nonexistent/toktok/b.txt"]
        let entry = try #require(store.add(ClipboardStore.NewEntry(kind: .files, fingerprint: ClipboardFingerprint.files(paths), filePaths: paths), at: Date()))

        try history.write(entryID: entry.id)
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.path) == [existing.path])

        try history.write(entryID: entry.id, plainText: true)
        #expect(pasteboard.string(forType: .string) == paths.joined(separator: "\n"))

        let gone = try #require(store.add(ClipboardStore.NewEntry(kind: .files, fingerprint: "f:gone", filePaths: ["/nonexistent/toktok/c.txt"]), at: Date()))
        #expect(throws: ClipboardHistory.WriteError.self) { try history.write(entryID: gone.id) }
        #expect(throws: ClipboardHistory.WriteError.self) { try history.write(entryID: "missing") }
    }

    @Test func searchFiltersNewestFirstWithLimit() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        for index in 0..<5 {
            store.add(ClipboardFixture.textEntry("apple \(index)"), at: t0.addingTimeInterval(Double(index)))
        }
        store.add(ClipboardFixture.textEntry("banana"), at: t0.addingTimeInterval(10))

        #expect(history.search("", limit: 3).map(\.textPreview) == ["banana", "apple 4", "apple 3"])
        #expect(history.search("APPLE", limit: 2).map(\.textPreview) == ["apple 4", "apple 3"])
        #expect(history.search("apple 1", limit: 10).map(\.textPreview) == ["apple 1"])
        #expect(history.search("safari", limit: 10).isEmpty)

        history.delete(entryID: history.entries[0].id)
        #expect(history.search("banana", limit: 10).isEmpty)
    }

    @Test func deleteAllEmptiesHistory() {
        store.add(ClipboardFixture.textEntry("x"), at: Date())
        history.deleteAll()
        #expect(history.entries.isEmpty)
    }

    /// 기록을 끄면 0.5초 폴링 타이머도 멈춘다 (감시 객체는 그대로)
    @Test func pollingTimerFollowsEnabledSetting() async throws {
        let settings = ClipboardFixture.makeSettings()
        let history = ClipboardHistory(settings: settings, directory: try TestSupport.makeTemporaryDirectory(),
                                       pasteboard: ClipboardFixture.makePasteboard(), currentSource: { nil })
        let monitor = try #require(history.startMonitoring(timer: true))
        defer { monitor.stop() }
        #expect(monitor.isRunning)

        settings.isEnabled = false
        await TestSupport.waitUntil("끄면 타이머 멈춤") { history.monitor?.isRunning == false }
        #expect(history.monitor === monitor)

        settings.isEnabled = true
        await TestSupport.waitUntil("다시 켜면 타이머 재개") { history.monitor?.isRunning == true }

        // 관찰은 한 번 바뀐 뒤에도 다시 등록된다
        settings.isEnabled = false
        await TestSupport.waitUntil("다시 끄면 또 멈춤") { history.monitor?.isRunning == false }
        #expect(history.monitor === monitor)
    }

    @Test func pollingTimerDoesNotStartWhileDisabled() async throws {
        let settings = ClipboardFixture.makeSettings()
        settings.isEnabled = false
        let history = ClipboardHistory(settings: settings, directory: try TestSupport.makeTemporaryDirectory(),
                                       pasteboard: ClipboardFixture.makePasteboard(), currentSource: { nil })
        let monitor = try #require(history.startMonitoring(timer: true))
        defer { monitor.stop() }
        #expect(!monitor.isRunning)

        settings.isEnabled = true
        await TestSupport.waitUntil("켜면 타이머 시작") { monitor.isRunning }
    }

    /// 감시의 정리(prune)로 지워진 항목의 검색 키는 캐시에 남지 않는다
    @Test func searchKeyCacheDoesNotGrowPastEntries() throws {
        let settings = ClipboardFixture.makeSettings()
        settings.maxEntries = 3
        let board = ClipboardFixture.makePasteboard()
        let history = ClipboardHistory(settings: settings, directory: try TestSupport.makeTemporaryDirectory(),
                                       pasteboard: board, currentSource: { ClipboardFixture.safari })
        let monitor = try #require(history.startMonitoring(timer: false))
        let t0 = Date()
        for index in 0..<12 {
            board.clearContents()
            board.setString("item \(index)", forType: .string)
            monitor.poll(now: t0.addingTimeInterval(Double(index)))
            #expect(history.search("nomatch", limit: 10).isEmpty)
            #expect(history.searchKeyCountForTesting <= history.entries.count)
        }
        #expect(history.entries.map(\.textPreview) == ["item 11", "item 10", "item 9"])
        #expect(history.searchKeyCountForTesting <= history.entries.count)
        #expect(history.search("item 10", limit: 10).map(\.textPreview) == ["item 10"])
    }
}

// MARK: - 프로바이더와 액션 연결

@Suite("ClipboardProvider")
@MainActor
struct ClipboardProviderTests {
    let history: ClipboardHistory
    let provider: ClipboardProvider
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(),
            currentSource: { nil }
        )
        provider = ClipboardProvider(history: history)
    }

    func query(_ raw: String) -> ParsedQuery {
        QueryParser.parse(raw, keywords: provider.keywords)
    }

    @Test func emptyHistoryShowsGuideItem() async {
        let items = await provider.search(query("clip"), limit: 40)
        #expect(items.map(\.id) == ["clip:empty"])
        #expect(items[0].payload[ClipboardPayload.info] != nil)
    }

    @Test func listsNewestFirstAndFilters() async throws {
        let store = try #require(history.store)
        store.add(ClipboardFixture.textEntry("회의록 초안", source: ClipboardFixture.safari), at: t0)
        store.add(ClipboardStore.NewEntry(kind: .files, fingerprint: "f:1", filePaths: ["/tmp/보고서.pdf"]), at: t0.addingTimeInterval(1))
        store.add(ClipboardStore.NewEntry(kind: .image, fingerprint: "i:1", imageWidth: 1280, imageHeight: 720, thumbnail: ClipboardFixture.pngData(width: 4, height: 4)),
                  at: t0.addingTimeInterval(2))

        let all = await provider.search(query("clip"), limit: 40)
        #expect(all.map(\.title) == ["이미지 1280×720", "보고서.pdf", "회의록 초안"])
        #expect(all.allSatisfy { $0.kind == .clipboard && $0.id.hasPrefix("clip:") })
        #expect(all[0].payload[ActionRegistry.defaultActionPayloadKey] == ClipboardPasteAction.actionID)
        if case .imageData = all[0].icon {} else { Issue.record("이미지 항목 아이콘은 미리보기여야 한다") }
        #expect(all[2].subtitle?.hasPrefix("Safari · ") == true)
        #expect(all[2].subtitle?.hasSuffix(" · 6자") == true)

        #expect(await provider.search(query("cb 초안"), limit: 40).map(\.title) == ["회의록 초안"])
        #expect(await provider.search(query("clip 보고서"), limit: 40).map(\.title) == ["보고서.pdf"])
        #expect(await provider.search(query("clip safari"), limit: 40).map(\.title) == ["회의록 초안"])
        #expect(await provider.search(query("clip 없는말"), limit: 40).isEmpty)
        #expect(await provider.search(query("clip"), limit: 2).count == 2)
    }

    @Test func ignoresOtherModes() async throws {
        try #require(history.store).add(ClipboardFixture.textEntry("x"), at: t0)
        #expect(await provider.search(QueryParser.parse("clip"), limit: 40).isEmpty)
        #expect(await provider.search(QueryParser.parse("caf 1h", keywords: ["caf"]), limit: 40).isEmpty)
    }

    @Test func coordinatorRoutesKeywordToProvider() async throws {
        try #require(history.store).add(ClipboardFixture.textEntry("hello clipboard"), at: t0)
        let settings = TestSupport.makeSettings()
        let usage = TestSupport.makeUsageStore(in: try TestSupport.makeTemporaryDirectory())
        let coordinator = SearchCoordinator(providers: [provider], usageStore: usage, settings: settings)
        #expect(coordinator.allKeywords.isSuperset(of: ["clip", "cb"]))

        coordinator.search("cb hello")
        await TestSupport.waitUntil("클립보드 결과") { coordinator.pendingProviders == 0 && !coordinator.results.isEmpty }
        #expect(coordinator.query.mode == .keyword("cb"))
        #expect(coordinator.results.map(\.item.title) == ["hello clipboard"])
    }

    @Test func registryRoutesClipboardTriggers() throws {
        let registry = ActionRegistry.makeDefault()
        let text = ClipboardProvider.item(for: ClipboardEntry(id: "t", kind: .text, copiedAt: t0, fingerprint: "t"), now: t0, homeDirectory: nil)
        let image = ClipboardProvider.item(for: ClipboardEntry(id: "i", kind: .image, copiedAt: t0, fingerprint: "i"), now: t0, homeDirectory: nil)

        #expect(registry.defaultAction(for: text)?.id == "clipboardPaste")
        #expect(registry.action(for: text, trigger: .command_)?.id == "clipboardCopy")
        #expect(registry.action(for: text, trigger: .option_)?.id == "clipboardPastePlain")
        // 다른 기능의 범용 액션이 섞일 수 있으므로 클립보드 액션만 골라 순서를 본다
        #expect(registry.actions(for: text).map(\.id).filter { $0.hasPrefix("clipboard") } == [
            "clipboardPaste", "clipboardCopy", "clipboardPastePlain", "clipboardSaveAsSnippet", "clipboardDelete", "clipboardClearAll",
        ])
        // 이미지는 서식 없이 붙여넣기가 없다
        #expect(registry.triggeredAction(for: image, trigger: .option_) == nil)
        #expect(registry.defaultAction(for: image)?.id == "clipboardPaste")

        let guide = SearchItem(id: "clip:empty", title: "", kind: .clipboard, payload: [ClipboardPayload.info: "empty"])
        #expect(registry.defaultAction(for: guide)?.id == "clipboardSettings")
        #expect(registry.actions(for: guide).map(\.id).filter { $0.hasPrefix("clipboard") } == ["clipboardSettings"])
    }
}

// MARK: - 설정 섹션

@Suite("ClipboardSettingsSection")
@MainActor
struct ClipboardSettingsSectionTests {
    @Test func rendersWithoutWindow() throws {
        let history = ClipboardHistory(
            settings: ClipboardFixture.makeSettings(),
            directory: try TestSupport.makeTemporaryDirectory(),
            pasteboard: ClipboardFixture.makePasteboard(),
            currentSource: { nil }
        )
        try #require(history.store).add(ClipboardFixture.textEntry("x"), at: Date())
        let view = NSHostingView(rootView: Form { ClipboardSettingsSection(history: history) }.formStyle(.grouped))
        view.frame = NSRect(x: 0, y: 0, width: 620, height: 720)
        view.layoutSubtreeIfNeeded()
        #expect(view.fittingSize.height > 0)
    }

    @Test func settingsPersistInTheirOwnDomain() {
        let suite = TestSupport.makeDefaults("clipboard")
        let first = ClipboardSettings(defaults: suite.defaults)
        #expect(first.maxEntries == 500 && first.retentionDays == 30)
        #expect(first.excludedBundleIDs == ClipboardPolicy.defaultExcludedBundleIDs)
        first.maxEntries = 1000
        first.recordsImages = false
        first.excludedBundleIDs = ["com.example.a"]

        let second = ClipboardSettings(defaults: suite.defaults)
        #expect(second.maxEntries == 1000)
        #expect(second.recordingOptions.enabledKinds == [.text, .files])
        #expect(second.recordingOptions.excludedBundleIDs == ["com.example.a"])
        second.restoreDefaultExcludedApps()
        #expect(second.excludedBundleIDs == ClipboardPolicy.defaultExcludedBundleIDs)
        suite.cleanup()
    }
}
