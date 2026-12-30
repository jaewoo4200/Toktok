import Foundation

/// 문서를 읽는 외부 도구(LibreOffice, rhwp)가 입력 문서와 작업 폴더 말고는 사용자의 파일을 읽지 못하고, 인터넷에도 나가지 못하게 띄운다.
///
/// 받은 문서는 이 Mac 의 다른 파일이나 서버의 그림을 가리킬 수 있고, LibreOffice 는 그것을 결과에 넣는다 (DOCX 의 그림 링크, DOC·RTF 의
/// `INCLUDEPICTURE`, DOCX 에 끼운 HTML·RTF …). LibreOffice 의 링크 차단 설정은 이 가운데 일부에만 들어서 macOS 가 막게 한다.
/// `sandbox-exec` 가 없으면 변환은 실패한다: 막지 못한 채로 바꾸지 않는다.
enum DocumentSandbox {
    static let launcher = URL(fileURLWithPath: "/usr/bin/sandbox-exec")

    /// 뒤에 적은 규칙이 앞의 것을 이긴다. 경로는 링크를 푼 실제 위치로 견준다.
    private static let rules = """
    (version 1)
    (allow default)
    (deny network-outbound (remote ip))
    (deny network-outbound (literal "/private/var/run/mDNSResponder"))
    (deny file-read-data
        (subpath "/Users") (subpath "/Volumes") (subpath "/private/tmp") (subpath "/private/var/tmp") (subpath "/private/var/folders")
        (subpath (param "HOME")))
    (allow file-read-data
        (subpath (param "INPUT")) (subpath (param "WORK")) (subpath (param "PROGRAM")) (subpath (param "FONTS"))
        (subpath (param "RESOURCES")))
    """
    private static let writeRules = """
    (deny file-write*)
    (allow file-write* (subpath (param "WORK")) (literal "/dev/null"))
    """

    /// `launcher` 에 넘길 인자. 이 뒤에 `executable` 의 인자를 붙인다.
    /// `resources` 는 더 읽게 할 폴더 하나 (LibreOffice 의 글꼴 설정). `writesOnlyWork` 면 작업 폴더 밖에는 쓰지도 못한다.
    static func arguments(
        running executable: URL, input: URL, workDirectory: URL, resources: URL? = nil, writesOnlyWork: Bool = false
    ) throws -> [String] {
        let home = try realPath(FileManager.default.homeDirectoryForCurrentUser)
        let inputPath = try realPath(input), workPath = try realPath(workDirectory)
        // 도구는 문서를 열 때 상위 폴더들의 목록을 읽는다 (그 안의 파일은 읽지 못한다)
        let parents = Set(ancestors(of: inputPath) + ancestors(of: workPath)).sorted()
        let parameters = [
            ("HOME", home), ("INPUT", inputPath), ("WORK", workPath), ("PROGRAM", try program(of: executable)),
            ("FONTS", (try? realPath(URL(fileURLWithPath: home + "/Library/Fonts"))) ?? home + "/Library/Fonts"),
            ("RESOURCES", try resources.map(realPath) ?? workPath),
        ] + parents.enumerated().map { ("PARENT\($0.offset)", $0.element) }
        let listing = parents.indices.map { "(literal (param \"PARENT\($0)\"))" }.joined(separator: " ")
        return parameters.flatMap { ["-D", "\($0.0)=\($0.1)"] } + ["-p", "\(rules)\n\(writesOnlyWork ? writeRules : "")\n(allow file-read-data \(listing))", executable.path]
    }

    /// 앱 묶음이면 그 묶음, 아니면 실행 파일 하나. 폴더째 열면 홈 폴더에 둔 스크립트가 홈 전체를 읽게 한다.
    private static func program(of executable: URL) throws -> String {
        let path = try realPath(executable)
        return ancestors(of: path).last { $0.hasSuffix(".app") } ?? path
    }

    /// 가까운 폴더부터 뿌리까지
    private static func ancestors(of path: String) -> [String] {
        Array(sequence(first: (path as NSString).deletingLastPathComponent) { $0 == "/" ? nil : ($0 as NSString).deletingLastPathComponent })
    }

    /// 링크를 모두 푼 경로. `URL.resolvingSymlinksInPath` 는 "/private" 를 떼므로 쓰지 않는다.
    private static func realPath(_ url: URL) throws -> String {
        guard let resolved = realpath(url.path, nil) else {
            throw ActionError.failed("\(url.lastPathComponent) 파일을 찾을 수 없습니다")
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
