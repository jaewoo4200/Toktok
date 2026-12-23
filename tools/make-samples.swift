// 변환 엔진 수동 테스트용 표본 파일 만들기. 사용: swift tools/make-samples.swift <폴더>
// ToktokTests/SampleFiles.swift 와 같은 내용이다 (그쪽을 고치면 여기도 맞춘다). ffmpeg 가 있으면 clip.mkv 도 만든다.
import AppKit
import AVFoundation
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 변환 테스트용 표본 파일을 만든다 (tools/make-samples.swift 와 같은 내용). 모두 주어진 폴더 안에만 쓴다.
/// 앱 모듈에 기대지 않는다 (스크립트와 코드를 맞춰 두기 쉽게).
enum SampleFiles {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: - 이미지

    /// 가로 그라데이션 + 대각선 띠가 있는 RGBA 비트맵 (alpha 가 1 보다 작으면 오른쪽 절반이 투명)
    static func gradientImage(width: Int, height: Int, transparentRightHalf: Bool = false) throws -> CGImage {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw Failure(description: "비트맵 컨텍스트를 만들 수 없다") }
        let colors = [CGColor(red: 0.95, green: 0.4, blue: 0.1, alpha: 1), CGColor(red: 0.1, green: 0.4, blue: 0.95, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: 0), options: [])
        // 방향을 알아볼 수 있게 왼쪽 아래에 흰 사각형
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 4, height: height / 4))
        if transparentRightHalf {
            context.clear(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        }
        guard let image = context.makeImage() else { throw Failure(description: "이미지를 만들 수 없다") }
        return image
    }

    static func writeImage(_ image: CGImage, to url: URL, type: UTType, properties: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure(description: "\(type.identifier) 로 쓸 수 없다")
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure(description: "\(url.lastPathComponent) 저장 실패") }
    }

    /// photo.png (640×480)
    @discardableResult
    static func makePNG(in directory: URL, name: String = "photo.png") throws -> URL {
        let url = directory.appending(path: name)
        try writeImage(try gradientImage(width: 640, height: 480), to: url, type: .png)
        return url
    }

    /// photo.jpg (640×480)
    @discardableResult
    static func makeJPEG(in directory: URL, name: String = "photo.jpg") throws -> URL {
        let url = directory.appending(path: name)
        try writeImage(try gradientImage(width: 640, height: 480), to: url, type: .jpeg, properties: [kCGImageDestinationLossyCompressionQuality: 0.9])
        return url
    }

    /// photo.heic (640×480). 이 환경에서 HEIC 를 쓸 수 없으면 nil.
    static func makeHEIC(in directory: URL, name: String = "photo.heic") -> URL? {
        let url = directory.appending(path: name)
        guard let image = try? gradientImage(width: 640, height: 480),
              (try? writeImage(image, to: url, type: .heic)) != nil else { return nil }
        return url
    }

    /// photo-tall.jpg: 640×480 픽셀을 EXIF 방향 6(시계 방향 90° 돌려 보기)으로 저장 → 화면에는 480×640 세로 사진
    @discardableResult
    static func makeTallJPEG(in directory: URL, name: String = "photo-tall.jpg") throws -> URL {
        let url = directory.appending(path: name)
        try writeImage(
            try gradientImage(width: 640, height: 480), to: url, type: .jpeg,
            properties: [kCGImagePropertyOrientation: 6, kCGImageDestinationLossyCompressionQuality: 0.9]
        )
        return url
    }

    /// alpha.png: 오른쪽 절반이 투명한 320×240
    @discardableResult
    static func makeAlphaPNG(in directory: URL, name: String = "alpha.png") throws -> URL {
        let url = directory.appending(path: name)
        try writeImage(try gradientImage(width: 320, height: 240, transparentRightHalf: true), to: url, type: .png)
        return url
    }

    // MARK: - PDF

    /// 쪽마다 "쪽 N" 글자를 그린 US Letter PDF. 첫 쪽에는 사진도 한 장 넣는다 (압축 대상).
    @discardableResult
    static func makePDF(in directory: URL, name: String, pages: Int) throws -> URL {
        let url = directory.appending(path: name)
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw Failure(description: "PDF 컨텍스트 실패") }
        let font = CTFontCreateWithName("Helvetica" as CFString, 36, nil)
        for page in 1...pages {
            context.beginPDFPage(nil)
            let text = NSAttributedString(string: "Page \(page) 쪽 \(page)", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
            ])
            context.textPosition = CGPoint(x: 72, y: 700)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            if page == 1 {
                context.draw(try gradientImage(width: 1200, height: 900), in: CGRect(x: 72, y: 200, width: 468, height: 351))
            }
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    // MARK: - 영상

    /// clip.mov: 320×240 H.264 10프레임(1초) + 1초 440Hz AAC 소리
    @discardableResult
    static func makeMOV(in directory: URL, name: String = "clip.mov") async throws -> URL {
        let url = directory.appending(path: name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240,
        ])
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320,
            kCVPixelBufferHeightKey as String: 240,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ])
        audio.expectsMediaDataInRealTime = false
        writer.add(video)
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? Failure(description: "영상 쓰기 시작 실패") }
        writer.startSession(atSourceTime: .zero)

        let sampleRate = 44_100
        let audioFormat = try pcmFormat(sampleRate: sampleRate)
        let frames = 10
        let samplesPerFrame = sampleRate / frames
        for frame in 0..<frames {
            try await waitUntilReady(video)
            guard let buffer = try pixelBuffer(width: 320, height: 240, shade: UInt8(40 + frame * 20)),
                  adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(frames))) else {
                throw writer.error ?? Failure(description: "프레임 추가 실패")
            }
            try await waitUntilReady(audio)
            let sample = try sineSample(format: audioFormat, start: frame * samplesPerFrame, count: samplesPerFrame, sampleRate: sampleRate)
            guard audio.append(sample) else { throw writer.error ?? Failure(description: "소리 추가 실패") }
        }
        video.markAsFinished()
        audio.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? Failure(description: "영상 쓰기 실패") }
        return url
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !input.isReadyForMoreMediaData {
            guard Date() < deadline else { throw Failure(description: "AVAssetWriterInput 이 준비되지 않는다") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func pixelBuffer(width: Int, height: Int, shade: UInt8) throws -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]] as CFDictionary
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                pixels[offset] = shade                       // B
                pixels[offset + 1] = UInt8(x * 255 / width)  // G
                pixels[offset + 2] = UInt8(y * 255 / height) // R
                pixels[offset + 3] = 255
            }
        }
        return buffer
    }

    private static func pcmFormat(sampleRate: Int) throws -> CMAudioFormatDescription {
        var description = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
            mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        let status = CMAudioFormatDescriptionCreate(
            allocator: nil, asbd: &description, layoutSize: 0, layout: nil,
            magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format
        )
        guard status == noErr, let format else { throw Failure(description: "오디오 형식 실패 \(status)") }
        return format
    }

    private static func sineSample(format: CMAudioFormatDescription, start: Int, count: Int, sampleRate: Int) throws -> CMSampleBuffer {
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(start + i) / Double(sampleRate)
            samples[i] = Int16(sin(2 * .pi * 440 * t) * 8_000)
        }
        let length = count * 2
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: length, flags: 0, blockBufferOut: &block
        ) == noErr, let block else { throw Failure(description: "블록 버퍼 실패") }
        let copied = samples.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == noErr else { throw Failure(description: "소리 복사 실패") }
        var sample: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: count,
            presentationTimeStamp: CMTime(value: CMTimeValue(start), timescale: CMTimeScale(sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample
        )
        guard status == noErr, let sample else { throw Failure(description: "소리 표본 실패 \(status)") }
        return sample
    }

    // MARK: - 문서

    @discardableResult
    static func makeText(in directory: URL, name: String = "notes.txt") throws -> URL {
        let url = directory.appending(path: name)
        try "톡톡 메모\n두 번째 줄입니다.\nPlain text line.\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let markdown = """
    # 톡톡 메모

    **굵게**와 *기울임*, `코드`, [링크](https://example.com).

    - 하나
    - 둘

    1. 첫째
    2. 둘째

    > 인용

    ```
    let x = 1 < 2
    ```
    """

    @discardableResult
    static func makeMarkdown(in directory: URL, name: String = "notes.md") throws -> URL {
        let url = directory.appending(path: name)
        try markdown.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @discardableResult
    static func makeRTF(in directory: URL, name: String = "letter.rtf") throws -> URL {
        let url = directory.appending(path: name)
        let text = NSMutableAttributedString(string: "편지 제목\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 18)])
        text.append(NSAttributedString(string: "안녕하세요. Rich text letter body.\n", attributes: [.font: NSFont.systemFont(ofSize: 13)]))
        let data = try text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        try data.write(to: url)
        return url
    }

    /// letter.docx: RTF 를 textutil 로 바꿔 만든다
    @discardableResult
    static func makeDOCX(in directory: URL, name: String = "letter.docx") throws -> URL {
        let rtf = try makeRTF(in: directory, name: ".docx-source.rtf")
        defer { try? FileManager.default.removeItem(at: rtf) }
        let url = directory.appending(path: name)
        try run("/usr/bin/textutil", ["-convert", "docx", "-output", url.path, rtf.path])
        return url
    }

    // MARK: - 폴더·압축

    /// folder/ 안에 a.txt, b.txt
    @discardableResult
    static func makeFolder(in directory: URL, name: String = "folder") throws -> URL {
        let url = directory.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try "에이\n".write(to: url.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try "비\n".write(to: url.appending(path: "b.txt"), atomically: true, encoding: .utf8)
        return url
    }

    /// bundle.zip: folder/ 를 ditto 로 압축 (ZIP 안에 "folder/a.txt", "folder/b.txt")
    @discardableResult
    static func makeZip(in directory: URL, name: String = "bundle.zip") throws -> URL {
        let folder = try makeFolder(in: directory, name: ".zip-source")
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = directory.appending(path: ".zip-stage", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staged) }
        let inner = staged.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: folder, to: inner)
        let url = directory.appending(path: name)
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", inner.path, url.path])
        return url
    }

    // MARK: - 표·자막·웹·벡터 (변환 백엔드 통합 테스트용)

    static let csv = "이름,수량,메모\r\n사과,3,\"빨강, 큼\"\r\n배,10,\"따옴표 \"\"안\"\"\"\r\n"

    /// table.csv (쉼표, 따옴표 안의 쉼표·따옴표 포함)
    @discardableResult
    static func makeCSV(in directory: URL, name: String = "table.csv") throws -> URL {
        let url = directory.appending(path: name)
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// table.tsv
    @discardableResult
    static func makeTSV(in directory: URL, name: String = "table.tsv") throws -> URL {
        let url = directory.appending(path: name)
        try "이름\t수량\n사과\t3\n배\t10\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static let srt = "1\r\n00:00:01,000 --> 00:00:02,500\r\n<i>안녕하세요</i>\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000\r\nSecond line\r\ncontinued\r\n"

    /// movie.srt (CRLF, 태그 포함)
    @discardableResult
    static func makeSRT(in directory: URL, name: String = "movie.srt") throws -> URL {
        let url = directory.appending(path: name)
        try srt.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// movie.vtt (NOTE 블록, 큐 설정 포함)
    @discardableResult
    static func makeVTT(in directory: URL, name: String = "movie.vtt") throws -> URL {
        let url = directory.appending(path: name)
        try "WEBVTT\n\nNOTE 메모\n\nintro\n00:01.000 --> 00:02.500 align:start\n안녕하세요\n\n00:03.000 --> 00:04.000\nSecond\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// page.html (제목·문단·목록·표)
    @discardableResult
    static func makeHTML(in directory: URL, name: String = "page.html") throws -> URL {
        let url = directory.appending(path: name)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>톡톡 페이지</title></head><body>
        <h1>첫 장</h1><p>안녕하세요. <b>굵게</b> 그리고 <a href="https://example.com">링크</a>.</p>
        <ul><li>하나</li><li>둘</li></ul>
        <h1>둘째 장</h1><table><tr><th>이름</th><th>수량</th></tr><tr><td>사과</td><td>3</td></tr></table>
        </body></html>
        """
        try html.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// logo.svg (64×48, 투명 배경에 원과 사각형)
    @discardableResult
    static func makeSVG(in directory: URL, name: String = "logo.svg") throws -> URL {
        let url = directory.appending(path: name)
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="64" height="48" viewBox="0 0 64 48">
        <rect x="4" y="4" width="24" height="24" fill="#f25c19"/><circle cx="44" cy="28" r="16" fill="#1966f2"/>
        </svg>
        """
        try svg.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// tone.wav (1초, 440Hz 사인파, 44.1kHz 16비트 모노)
    @discardableResult
    static func makeWAV(in directory: URL, name: String = "tone.wav", seconds: Double = 1) throws -> URL {
        let url = directory.appending(path: name)
        let sampleRate = 44_100
        let count = Int(Double(sampleRate) * seconds)
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + count * 2))
        data.append(contentsOf: Array("WAVE".utf8)); data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16)); append(UInt16(1)); append(UInt16(1)); append(UInt32(sampleRate)); append(UInt32(sampleRate * 2))
        append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(count * 2))
        for i in 0..<count {
            append(Int16(sin(Double(i) * 2 * .pi * 440 / Double(sampleRate)) * 12_000))
        }
        try data.write(to: url)
        return url
    }

    /// bundle.tar.gz: folder/ 를 tar 로 (안에 "folder/a.txt", "folder/b.txt")
    @discardableResult
    static func makeTarGz(in directory: URL, name: String = "bundle.tar.gz") throws -> URL {
        let staged = directory.appending(path: ".tgz-stage", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staged) }
        try makeFolder(in: staged, name: "folder")
        let url = directory.appending(path: name)
        try run("/usr/bin/tar", ["--no-mac-metadata", "-czf", url.path, "-C", staged.path, "folder"])
        return url
    }

    /// note.textClipping: Finder 텍스트 클리핑과 같은 속성 목록 (UTI-Data 의 UTF-8 텍스트)
    @discardableResult
    static func makeTextClipping(in directory: URL, name: String = "note.textClipping") throws -> URL {
        let url = directory.appending(path: name)
        let plist: [String: Any] = ["UTI-Data": ["public.utf8-plain-text": Data("클리핑 텍스트\nsecond".utf8)]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        try data.write(to: url)
        return url
    }

    /// 모든 표본 (HEIC 는 쓸 수 없으면 빠진다)
    static func makeAll(in directory: URL) async throws {
        try makePNG(in: directory)
        try makeJPEG(in: directory)
        _ = makeHEIC(in: directory)
        try makeTallJPEG(in: directory)
        try makeAlphaPNG(in: directory)
        try makePDF(in: directory, name: "doc.pdf", pages: 3)
        try makePDF(in: directory, name: "doc2.pdf", pages: 1)
        try await makeMOV(in: directory)
        try makeText(in: directory)
        try makeMarkdown(in: directory)
        try makeRTF(in: directory)
        try makeDOCX(in: directory)
        try makeFolder(in: directory)
        try makeZip(in: directory)
        try makeCSV(in: directory)
        try makeTSV(in: directory)
        try makeSRT(in: directory)
        try makeVTT(in: directory)
        try makeHTML(in: directory)
        try makeSVG(in: directory)
        try makeWAV(in: directory)
        try makeTarGz(in: directory)
        try makeTextClipping(in: directory)
    }

    /// 짧은 명령 실행 (표본 만들기용, 동기)
    static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "\(path) \(arguments.joined(separator: " ")) 실패 (\(process.terminationStatus))")
        }
    }
}


// MARK: - 실행

let arguments = Array(CommandLine.arguments.dropFirst())
guard let target = arguments.first else {
    print("사용: swift tools/make-samples.swift <폴더>")
    exit(2)
}
let directory = URL(fileURLWithPath: (target as NSString).expandingTildeInPath, isDirectory: true)
do {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try await SampleFiles.makeAll(in: directory)
    let ffmpeg = "/opt/homebrew/bin/ffmpeg"
    if FileManager.default.isExecutableFile(atPath: ffmpeg) {
        let mov = directory.appending(path: "clip.mov").path
        let mkv = directory.appending(path: "clip.mkv").path
        try SampleFiles.run(ffmpeg, ["-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-i", mov, "-c", "copy", mkv])
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }.sorted()
    print("만든 파일 (\(directory.path)):")
    for name in names { print("  \(name)") }
} catch {
    print("실패: \(error)")
    exit(1)
}
