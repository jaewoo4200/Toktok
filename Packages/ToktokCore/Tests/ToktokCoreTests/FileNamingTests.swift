import Foundation
import Testing
@testable import ToktokCore

@Suite("FileNaming")
struct FileNamingTests {
    @Test(arguments: [
        ("photo.jpg", "photo", "jpg"),
        ("a.b.c.txt", "a.b.c", "txt"),
        ("noext", "noext", ""),
        (".zshrc", ".zshrc", ""),
        ("weird.", "weird.", ""),
        ("name. with space", "name. with space", ""),
        ("보고서 최종.PDF", "보고서 최종", "PDF"),
        ("backup.tar.gz", "backup", "tar.gz"),
        ("Backup.TAR.GZ", "Backup", "TAR.GZ"),
        (".tar.gz", ".tar", "gz"),
        ("notes.gz", "notes", "gz"),
    ])
    func splitsNameAndExtension(name: String, base: String, ext: String) {
        let split = FileNaming.split(name)
        #expect(split.base == base)
        #expect(split.extension == ext)
    }

    @Test func outputNameReplacesExtensionAndAddsSuffix() {
        #expect(FileNaming.outputName(from: "photo.heic", extension: "jpg") == "photo.jpg")
        #expect(FileNaming.outputName(from: "photo.jpg", suffix: " 1920", extension: "jpg") == "photo 1920.jpg")
        #expect(FileNaming.outputName(from: "notes", extension: "txt") == "notes.txt")
        #expect(FileNaming.outputName(from: "Photos", extension: "zip") == "Photos.zip")
        #expect(FileNaming.outputName(from: "archive.tar.gz", extension: "zip") == "archive.zip")
        #expect(FileNaming.outputName(from: "사진", extension: "tar.gz") == "사진.tar.gz")
        #expect(FileNaming.outputName(from: "folder", suffix: " 풀림", extension: "") == "folder 풀림")
    }

    @Test func uniqueNameNumbersFromTwo() {
        var taken: Set<String> = ["photo.jpg"]
        #expect(FileNaming.uniqueName(preferred: "photo.jpg", existing: taken) == "photo 2.jpg")
        taken.insert("photo 2.jpg")
        #expect(FileNaming.uniqueName(preferred: "photo.jpg", existing: taken) == "photo 3.jpg")
        #expect(FileNaming.uniqueName(preferred: "other.jpg", existing: taken) == "other.jpg")
    }

    @Test func uniqueNameKeepsCompoundExtensionTogether() {
        #expect(FileNaming.uniqueName(preferred: "사진.tar.gz", existing: ["사진.tar.gz"]) == "사진 2.tar.gz")
    }

    @Test func uniqueNameIsCaseInsensitive() {
        // APFS 기본 볼륨은 대소문자를 구분하지 않으므로 "Photo.JPG" 가 있으면 "photo.jpg" 도 겹친다
        #expect(FileNaming.uniqueName(preferred: "photo.jpg", existing: ["Photo.JPG"]) == "photo 2.jpg")
    }

    @Test func uniqueNameWithoutExtension() {
        #expect(FileNaming.uniqueName(preferred: "folder", existing: ["folder", "folder 2"]) == "folder 3")
    }

    @Test func uniqueNameUsesPredicate() {
        var calls: [String] = []
        let name = FileNaming.uniqueName(preferred: "a.txt") { candidate in
            calls.append(candidate)
            return candidate != "a 4.txt"
        }
        #expect(name == "a 4.txt")
        #expect(calls == ["a.txt", "a 2.txt", "a 3.txt", "a 4.txt"])
    }
}
