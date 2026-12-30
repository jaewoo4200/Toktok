import CoreText
import CryptoKit
import Foundation

/// LibreOffice 에 이 Mac 의 글꼴을 알려 주는 fontconfig 설정.
///
/// `--headless` 로 뜬 LibreOffice 는 fontconfig 로 글꼴을 찾는데, macOS 판에는 설정이 없어 자기 묶음의 글꼴만 안다. 거기에는 한글이 없어
/// 한글이 모두 빈칸으로 그려진다. 화면 플러그인(`SAL_USE_VCLPLUGIN=osx`)으로도 고쳐지지만 바꾸는 동안 Dock 에 아이콘이 뜬다.
enum LibreOfficeFonts {
    static var folder: URL { AppDataLocation.caches.appending(path: "LibreOfficeFonts", directoryHint: .isDirectory) }

    /// 설정 파일. 글꼴이 그대로면 전에 만든 것을 다시 쓴다: 옆에 둔 fontconfig 의 캐시가 없으면 한 번에 2초쯤 더 걸린다.
    static func configuration(in folder: URL = folder, fonts: [URL] = installedFonts()) throws -> URL {
        let paths = Set(fonts.map(\.path)).sorted()
        let key = SHA256.hash(data: Data((rules + paths.joined(separator: "\n")).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let ready = folder.appending(path: key, directoryHint: .isDirectory)
        let configuration = ready.appending(path: "fonts.conf")
        let fm = FileManager.default
        if fm.fileExists(atPath: configuration.path) {
            // 지금 쓴다는 표시
            try? fm.setAttributes([.modificationDate: Date.now], ofItemAtPath: ready.path)
            return configuration
        }

        // 다른 변환이 반쯤 만든 것을 보지 않게 따로 만들어 옮긴다
        let work = try BackendSupport.makeWorkDirectory("fonts")
        defer { try? fm.removeItem(at: work) }
        let files = work.appending(path: "files", directoryHint: .isDirectory)
        try fm.createDirectory(at: files, withIntermediateDirectories: true)
        for (index, path) in paths.enumerated() {
            try fm.createSymbolicLink(atPath: files.appending(path: "\(index)-\((path as NSString).lastPathComponent)").path, withDestinationPath: path)
        }
        let text = """
        <?xml version="1.0"?>
        <!DOCTYPE fontconfig SYSTEM "fonts.dtd">
        <fontconfig>
        <dir>\(BuiltinTextBackend.escapeHTML(ready.appending(path: "files").path))</dir>
        <cachedir>\(BuiltinTextBackend.escapeHTML(ready.appending(path: "cache").path))</cachedir>
        \(rules)
        </fontconfig>

        """
        try Data(text.utf8).write(to: work.appending(path: "fonts.conf"))
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for old in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) {
            // 다른 글꼴 목록으로 뜬 LibreOffice 가 아직 읽고 있을 수 있다: 지우면 그 PDF 의 글자가 사라진다
            let used = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if old.lastPathComponent != key, (used ?? .distantPast).timeIntervalSinceNow < -unusedAge { try? fm.removeItem(at: old) }
        }
        // 설정 없이 캐시만 남은 폴더
        if !fm.fileExists(atPath: configuration.path) { try? fm.removeItem(at: ready) }
        do {
            try fm.moveItem(at: work, to: ready)
        } catch where fm.fileExists(atPath: configuration.path) {
            // 함께 시작한 다른 변환이 먼저 만들었다
        }
        return configuration
    }

    /// 이만큼 쓰지 않은 설정은 지운다 (LibreOffice 변환의 제한 시간보다 길게)
    private static let unusedAge: TimeInterval = 60 * 60

    /// 쓸 수 있는 글꼴 파일. Arial Unicode 는 없는 글꼴 대신 뽑히면 줄 간격을 크게 벌려 놓아 뺀다.
    static func installedFonts() -> [URL] {
        (CTFontManagerCopyAvailableFontURLs() as? [URL] ?? []).filter { $0.lastPathComponent != "Arial Unicode.ttf" }
    }

    /// 문서에 흔하지만 macOS 에 없는 글꼴과 대신 쓸 글꼴
    private static let substitutes: [(names: [String], replacements: [String])] = [
        (["맑은 고딕", "Malgun Gothic", "돋움", "Dotum", "돋움체", "DotumChe", "굴림", "Gulim", "굴림체", "GulimChe", "함초롬돋움", "HCR Dotum",
          "HY헤드라인M", "HY견고딕", "HY중고딕", "HY그래픽M", "나눔고딕", "NanumGothic", "나눔바른고딕", "NanumBarunGothic"], ["Apple SD Gothic Neo"]),
        (["바탕", "Batang", "바탕체", "BatangChe", "궁서", "Gungsuh", "궁서체", "GungsuhChe", "함초롬바탕", "HCR Batang", "휴먼명조", "HY신명조", "HY견명조",
          "나눔명조", "NanumMyeongjo", "Noto Serif KR", "Noto Serif CJK KR"], ["Nanum Myeongjo", "AppleMyungjo"]),
        (["Garamond", "Book Antiqua", "Palatino Linotype", "Century"], ["Times New Roman"]),
        (["Consolas"], ["Menlo"]),
    ]

    /// 표에 없는 글꼴은 마지막 규칙이 Helvetica 와 산돌고딕으로 보낸다
    private static let rules: String = substitutes.flatMap { entry in
        entry.names.map { name in
            "<alias binding=\"same\"><family>\(name)</family><accept>\(entry.replacements.map { "<family>\($0)</family>" }.joined())</accept></alias>"
        }
    }.joined(separator: "\n") + """

    <match target="pattern"><edit name="family" mode="append_last" binding="strong"><string>Helvetica</string><string>Apple SD Gothic Neo</string></edit></match>
    """
}
