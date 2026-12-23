import AppKit
import CryptoKit
import ImageIO
import ToktokCore
import UniformTypeIdentifiers

/// 클립보드 변경 감시 (F-13). `NSPasteboard.changeCount` 를 0.5초마다 확인해 새 내용을 ClipboardStore 에 기록한다.
///
/// 계약:
/// - 시작 시점의 보드 내용은 기록하지 않는다 (그 뒤의 변경부터).
/// - 기록 여부와 종류는 `ClipboardPolicy.decide` 가 정한다 (민감 표식, 제외 앱, 종류별 켜기/끄기).
/// - 텍스트는 평문과 RTF(있으면)를, 이미지는 PNG 로 바꿔(이미 PNG 면 그대로) 미리보기와 함께, 파일은 경로 목록을 기록한다.
/// - 이미지 변환은 백그라운드에서 하고 저장은 메인 액터에서 한다. 기록 뒤에는 보관 규칙으로 정리한다.
/// - 크기 상한을 넘는 항목은 기록하지 않는다: 텍스트는 평문 UTF-8 `maxTextBytes`, 이미지는 보드 데이터 `maxImageBytes`.
///   RTF 는 평문이 상한 안일 때만 읽고, RTF 자체가 `maxRichTextBytes` 를 넘으면 평문만 기록한다.
/// - 톡톡이 직접 보드에 쓴 직후에는 `skipCurrentContents()` 를 불러 자기 쓰기를 새 복사로 세지 않게 한다.
@MainActor
final class ClipboardMonitor {
    static let pollInterval: TimeInterval = 0.5
    /// 정기 정리 간격 (보관 기간이 지나 만료되는 항목을 복사가 없어도 지운다)
    static let pruneInterval: TimeInterval = 600
    /// 기본 크기 상한. 큰 항목 하나가 기록 DB 와 메모리를 크게 늘리지 않게 한다.
    static let defaultMaxTextBytes = 2 * 1024 * 1024
    static let defaultMaxImageBytes = 32 * 1024 * 1024
    /// RTF 는 같은 글자라도 평문보다 몇 배 크다 (특히 한글은 \uNNNN 표기). 평문 상한의 4배.
    static let defaultMaxRichTextBytes = 4 * defaultMaxTextBytes

    /// 텍스트 상한 (평문 UTF-8 바이트). 넘으면 기록하지 않는다. 기본은 설정 `ClipboardSettings.maxTextBytes`, 테스트는 인스턴스마다 바꿔 쓴다.
    var maxTextBytes: Int {
        get { maxTextBytesOverride ?? settings.maxTextBytes }
        set { maxTextBytesOverride = newValue }
    }
    /// 이미지 상한 (보드에서 읽은 원본 데이터 바이트). 넘으면 기록하지 않는다.
    var maxImageBytes = ClipboardMonitor.defaultMaxImageBytes
    /// RTF 상한 (바이트). 넘으면 서식은 버리고 평문만 기록한다 (평문이 없으면 기록하지 않는다). 기본은 텍스트 상한의 4배.
    var maxRichTextBytes: Int {
        get { maxRichTextBytesOverride ?? 4 * maxTextBytes }
        set { maxRichTextBytesOverride = newValue }
    }
    private var maxTextBytesOverride: Int?
    private var maxRichTextBytesOverride: Int?

    private let pasteboard: NSPasteboard
    private let store: ClipboardStore
    private let settings: ClipboardSettings
    private let currentSource: @MainActor () -> ClipboardSource?
    private var timer: Timer?
    private var lastChangeCount: Int
    private var lastPrune = Date.distantPast
    /// 진행 중인 이미지 처리 (테스트가 기다릴 수 있게 둔다)
    private(set) var pendingImageWork: Task<Void, Never>?

    init(
        pasteboard: NSPasteboard = .general,
        store: ClipboardStore,
        settings: ClipboardSettings,
        currentSource: @escaping @MainActor () -> ClipboardSource?
    ) {
        self.pasteboard = pasteboard
        self.store = store
        self.settings = settings
        self.currentSource = currentSource
        lastChangeCount = pasteboard.changeCount
    }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        lastChangeCount = pasteboard.changeCount
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 지금 보드에 있는 내용은 기록하지 않는다 (톡톡이 방금 쓴 내용)
    func skipCurrentContents() {
        lastChangeCount = pasteboard.changeCount
    }

    /// 보드가 바뀌었으면 기록한다. 타이머가 부르고, 테스트가 직접 부른다.
    func poll(now: Date = Date()) {
        pruneIfDue(now: now)
        let count = pasteboard.changeCount
        guard count != lastChangeCount else { return }
        lastChangeCount = count
        guard settings.isEnabled else { return }
        capture(at: now)
    }

    func prune(now: Date = Date()) {
        lastPrune = now
        store.prune(maxCount: settings.maxEntries, maxAge: settings.maxAge(for:), now: now)
    }

    /// 마지막 정리 뒤 `pruneInterval` 이 지났으면 정리한다. 타이머가 멈춘 동안(기록 꺼짐)에는 검색이 대신 부른다.
    func pruneIfDue(now: Date = Date()) {
        if now.timeIntervalSince(lastPrune) >= Self.pruneInterval {
            prune(now: now)
        }
    }

    // MARK: - 읽기

    private func capture(at date: Date) {
        let types = pasteboard.types?.map(\.rawValue) ?? []
        let source = currentSource()
        let decision = ClipboardPolicy.decide(types: types, sourceBundleID: source?.bundleID, options: settings.recordingOptions)
        guard case .record(let kind) = decision else {
            if case .skip(let reason) = decision, reason != .unsupported {
                DebugLog.log("clipboard skip \(reason.rawValue) from \(source?.bundleID ?? "?")")
            }
            return
        }
        switch kind {
        case .text:
            guard let read = readText(source: source) else { return }
            record(ClipboardStore.NewEntry(
                kind: .text,
                fingerprint: ClipboardFingerprint.text(read.text),
                source: source,
                text: read.text,
                rtf: read.rtf
            ), at: date)

        case .files:
            let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            let paths = urls.map(\.path)
            guard !paths.isEmpty else { return }
            record(ClipboardStore.NewEntry(
                kind: .files,
                fingerprint: ClipboardFingerprint.files(paths),
                source: source,
                filePaths: paths
            ), at: date)

        case .image:
            guard let data = Self.imageTypes.lazy.compactMap({ self.pasteboard.data(forType: $0) }).first else { return }
            guard data.count <= maxImageBytes else {
                logTooLarge("image", bytes: data.count, source: source)
                return
            }
            let previous = pendingImageWork
            pendingImageWork = Task { [weak self] in
                await previous?.value
                let processed = await Task.detached(priority: .utility) { ClipboardImage.process(data) }.value
                guard let self, let processed else { return }
                self.record(ClipboardStore.NewEntry(
                    kind: .image,
                    fingerprint: processed.fingerprint,
                    source: source,
                    imagePNG: processed.png,
                    imageWidth: processed.width,
                    imageHeight: processed.height,
                    thumbnail: processed.thumbnail
                ), at: date)
            }
        }
    }

    /// 보드의 텍스트와 (있으면) RTF. 비었거나 상한을 넘으면 nil.
    /// 평문을 먼저 읽어 크기를 보고, 상한 안일 때만 RTF 를 읽는다. 평문이 없으면 RTF 에서 뽑는다.
    private func readText(source: ClipboardSource?) -> (text: String, rtf: Data?)? {
        if let plain = pasteboard.string(forType: .string) {
            guard !plain.isEmpty else { return nil }
            let bytes = plain.utf8.count
            guard bytes <= maxTextBytes else {
                logTooLarge("text", bytes: bytes, source: source)
                return nil
            }
            var rtf = pasteboard.data(forType: .rtf)
            if let data = rtf, data.count > maxRichTextBytes {
                DebugLog.log("clipboard drop rtf tooLarge \(data.count)B from \(source?.bundleID ?? "?") (평문만 기록)")
                rtf = nil
            }
            return (plain, rtf)
        }
        // 평문 없이 RTF 만 있는 경우: 너무 큰 RTF 는 해석하지 않는다.
        guard let rtf = pasteboard.data(forType: .rtf) else { return nil }
        guard rtf.count <= maxRichTextBytes else {
            logTooLarge("rtf", bytes: rtf.count, source: source)
            return nil
        }
        guard let text = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string, !text.isEmpty else { return nil }
        let bytes = text.utf8.count
        guard bytes <= maxTextBytes else {
            logTooLarge("text", bytes: bytes, source: source)
            return nil
        }
        return (text, rtf)
    }

    private func logTooLarge(_ kind: String, bytes: Int, source: ClipboardSource?) {
        DebugLog.log("clipboard skip tooLarge \(kind) \(bytes)B from \(source?.bundleID ?? "?")")
    }

    private func record(_ new: ClipboardStore.NewEntry, at date: Date) {
        guard store.add(new, at: date) != nil else { return }
        prune(now: date)
    }

    /// 이미지 데이터를 찾는 순서. PNG 를 먼저 보는 이유: 변환 없이 그대로 저장할 수 있다.
    private static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), NSPasteboard.PasteboardType(UTType.heic.identifier),
    ]

    /// 지금 맨 앞 앱 (복사한 앱으로 기록)
    static func frontmostSource() -> ClipboardSource? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return ClipboardSource(bundleID: app.bundleIdentifier, name: app.localizedName, path: app.bundleURL?.path)
    }
}

/// 보드의 이미지 데이터를 저장용 PNG + 미리보기 + 지문으로 바꾼다. 어느 스레드에서나 부를 수 있다 (ImageIO 만 쓴다).
enum ClipboardImage {
    struct Processed: Sendable {
        var png: Data
        var width: Int
        var height: Int
        var thumbnail: Data?
        var fingerprint: String
    }

    /// 미리보기 최대 픽셀 (결과 줄 아이콘 32pt 의 Retina 2배 + 여유)
    static let thumbnailPixelSize = 96

    static func process(_ data: Data) -> Processed? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        // 여러 해상도가 든 TIFF(1x/2x)는 가장 큰 것을 쓴다.
        var bestIndex = 0
        var width = 0
        var height = 0
        for index in 0..<count {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let w = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
            let h = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
            if w * h > width * height {
                bestIndex = index
                width = w
                height = h
            }
        }
        guard width > 0, height > 0 else { return nil }

        let png: Data
        if count == 1, (CGImageSourceGetType(source) as String?) == UTType.png.identifier {
            png = data
        } else {
            guard let image = CGImageSourceCreateImageAtIndex(source, bestIndex, nil),
                  let encoded = encodePNG(image) else { return nil }
            png = encoded
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixelSize,
        ]
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, bestIndex, options as CFDictionary).flatMap(encodePNG)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Processed(
            png: png,
            width: width,
            height: height,
            thumbnail: thumbnail,
            fingerprint: ClipboardFingerprint.image(width: width, height: height, digest: digest)
        )
    }

    static func encodePNG(_ image: CGImage) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
