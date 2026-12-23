import Foundation
import Testing
@testable import ToktokCore

@Suite("FileFormat")
struct FileFormatTests {
    @Test(arguments: [
        ("jpg", FileFormat.jpeg), ("JPEG", .jpeg), (".jpe", .jpeg),
        ("heic", .heic), ("HEIF", .heic),
        ("tif", .tiff), ("tiff", .tiff),
        ("md", .markdown), ("markdown", .markdown),
        ("htm", .html), ("html", .html),
        ("aif", .aiff), ("png", .png), ("webp", .webp), ("gif", .gif),
        ("pdf", .pdf), ("docx", .docx), ("rtf", .rtf), ("rtfd", .rtfd), ("txt", .txt),
        ("mov", .mov), ("mp4", .mp4), ("m4v", .m4v), ("mkv", .mkv), ("webm", .webm), ("avi", .avi),
        ("mp3", .mp3), ("m4a", .m4a), ("wav", .wav), ("flac", .flac), ("zip", .zip),
    ] as [(String, FileFormat)])
    func recognizesExtensions(ext: String, expected: FileFormat) {
        #expect(FileFormat(fileExtension: ext) == expected)
    }

    @Test func unknownExtensionIsNil() {
        #expect(FileFormat(fileExtension: "xyz") == nil)
        #expect(FileFormat(fileExtension: "") == nil)
        #expect(FileFormat(fileExtension: "swift") == nil)
    }

    @Test(arguments: [
        ("public.jpeg", FileFormat.jpeg), ("public.png", .png), ("public.heic", .heic),
        ("org.webmproject.webp", .webp), ("com.adobe.pdf", .pdf),
        ("org.openxmlformats.wordprocessingml.document", .docx), ("public.plain-text", .txt),
        ("net.daringfireball.markdown", .markdown), ("com.apple.quicktime-movie", .mov),
        ("public.mpeg-4", .mp4), ("org.matroska.mkv", .mkv), ("public.mp3", .mp3),
        ("com.apple.m4a-audio", .m4a), ("public.zip-archive", .zip),
    ] as [(String, FileFormat)])
    func recognizesTypeIdentifiers(identifier: String, expected: FileFormat) {
        #expect(FileFormat(typeIdentifier: identifier) == expected)
    }

    @Test func identifierWinsOverExtensionAndFallsBack() {
        // 식별자를 알면 식별자 (확장자가 엉뚱해도)
        #expect(FileFormat(typeIdentifier: "public.png", fileExtension: "jpg") == .png)
        // 동적 식별자는 모르므로 확장자로
        #expect(FileFormat(typeIdentifier: "dyn.age80c6durvy0g", fileExtension: "mkv") == .mkv)
        #expect(FileFormat(typeIdentifier: nil, fileExtension: "heic") == .heic)
        #expect(FileFormat(typeIdentifier: "dyn.xxx", fileExtension: "xyz") == nil)
    }

    @Test func familiesAndPreferredExtensions() {
        #expect(FileFormat.jpeg.family == .image)
        #expect(FileFormat.pdf.family == .pdf)
        #expect(FileFormat.docx.family == .document)
        #expect(FileFormat.markdown.family == .document)
        #expect(FileFormat.mov.family == .video)
        #expect(FileFormat.mp3.family == .audio)
        #expect(FileFormat.zip.family == .archive)
        #expect(FileFormat.jpeg.preferredExtension == "jpg")
        #expect(FileFormat.markdown.preferredExtension == "md")
        #expect(FileFormat.tiff.preferredExtension == "tiff")
        for format in FileFormat.allCases {
            #expect(format.fileExtensions.first == format.preferredExtension, "\(format)")
            #expect(FileFormat(fileExtension: format.preferredExtension) == format, "\(format)")
        }
    }

    @Test(arguments: [
        ("a.avif", FileFormat.avif), ("logo.svg", .svg), ("IMG_1.CR2", .cameraRaw), ("book.epub", .epub),
        ("memo.pages", .pages), ("Clip.textClipping", .textClipping), ("deck.key", .keynote), ("deck.pptx", .pptx),
        ("sheet.xlsx", .xlsx), ("data.csv", .csv), ("data.tsv", .tsv), ("movie.srt", .srt), ("movie.vtt", .vtt),
        ("song.ogg", .ogg), ("song.opus", .opus), ("song.wma", .wma), ("clip.wmv", .wmv),
        ("backup.tar.gz", .tarGzip), ("backup.tgz", .tarGzip), ("notes.gz", .gzip), ("a.tar", .tar), ("a.rar", .rar), ("a.7z", .sevenZip),
    ] as [(String, FileFormat)])
    func recognizesNewFormatsByFileName(name: String, expected: FileFormat) {
        #expect(FileFormat(typeIdentifier: nil, fileName: name) == expected)
    }

    @Test func compoundAndAmbiguousIdentifiersPreferFileName() {
        // .tar.gz 의 UTType 은 gzip 이지만 이름이 더 구체적이다
        #expect(FileFormat(typeIdentifier: "org.gnu.gnu-zip-archive", fileName: "backup.tar.gz") == .tarGzip)
        #expect(FileFormat(typeIdentifier: "org.gnu.gnu-zip-archive", fileName: "notes.gz") == .gzip)
        // .opus 는 시스템이 ogg 식별자를 준다
        #expect(FileFormat(typeIdentifier: "org.xiph.ogg-audio", fileName: "voice.opus") == .opus)
        #expect(FileFormat(typeIdentifier: "public.plain-text", fileName: "movie.srt") == .srt)
        #expect(FileFormat(typeIdentifier: "public.plain-text", fileName: "readme") == .txt)
        #expect(FileFormat.tarGzip.preferredExtension == "tar.gz")
        #expect(FileFormat.keynote.family == .presentation)
        #expect(FileFormat.csv.family == .spreadsheet)
        #expect(FileFormat.vtt.family == .subtitle)
    }

    @Test func descriptorDerivesFamily() {
        let photo = FileDescriptor(name: "IMG_0001.HEIC", format: .heic)
        #expect(photo.family == .image)
        #expect(photo.baseName == "IMG_0001")
        #expect(photo.fileExtension == "HEIC")

        let folder = FileDescriptor(name: "Photos", isDirectory: true, format: .zip, family: .image)
        #expect(folder.family == .folder)
        #expect(folder.format == nil)

        let raw = FileDescriptor(name: "shot.cr2", family: .image)
        #expect(raw.family == .image)
        #expect(raw.format == nil)

        let unknown = FileDescriptor(name: "data.bin")
        #expect(unknown.family == .other)
    }
}
