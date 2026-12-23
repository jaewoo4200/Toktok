import Foundation
import ToktokCore

/// 변환 결과를 둘 곳과 이름 (SPEC F-31: 원본 옆에 새 파일, 덮어쓰지 않음).
enum OutputLocation {
    /// 결과를 둘 폴더: 원본의 상위 폴더에 쓸 수 있으면 그 폴더, 아니면 ~/Downloads
    static func directory(for source: URL) -> URL {
        let parent = source.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: parent.path) { return parent }
        return downloadsDirectory
    }

    static var downloadsDirectory: URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Downloads", directoryHint: .isDirectory)
    }

    /// 폴더 안에 그 이름의 항목이 있는지. 심볼릭 링크는 따라가지 않는다 (깨진 링크도 "있음").
    /// APFS 기본 볼륨은 대소문자를 구분하지 않으므로 "Photo.PNG" 가 있으면 "photo.png" 도 있음으로 나온다.
    static func exists(_ name: String, in directory: URL) -> Bool {
        var info = stat()
        return lstat(directory.appending(path: name).path, &info) == 0
    }

    /// 겹치지 않는 경로: "이름.ext" 가 있으면 "이름 2.ext", "이름 3.ext" …
    static func uniqueURL(in directory: URL, preferred name: String) -> URL {
        let unique = FileNaming.uniqueName(preferred: name) { exists($0, in: directory) }
        return directory.appending(path: unique)
    }

    /// 대상이 이미 있으면 실패하는 이름 바꾸기 (원본 경로, 대상 경로) → 0 또는 errno
    typealias ExclusiveRename = (String, String) -> Int32

    /// renamex_np(RENAME_EXCL)
    static let systemExclusiveRename: ExclusiveRename = { source, target in
        renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    /// 같은 볼륨 안의 항목을 `directory` 의 겹치지 않는 이름으로 옮긴다.
    /// RENAME_EXCL 로 옮기므로 그 사이 같은 이름이 생겨도 덮어쓰지 않고 다음 번호를 쓴다.
    /// RENAME_EXCL 을 지원하지 않는 볼륨(macOS 26 의 exFAT 은 늘 ENOTSUP)에서는 이름을 먼저 예약하고 옮긴다 (`reserveAndMove`).
    static func moveWithoutOverwriting(
        _ item: URL, into directory: URL, preferredName: String, renameExclusive: ExclusiveRename = systemExclusiveRename
    ) throws -> URL {
        for _ in 0..<20 {
            let target = uniqueURL(in: directory, preferred: preferredName)
            let code = renameExclusive(item.path, target.path)
            switch code {
            case 0:
                return target
            case EEXIST:
                continue
            case ENOTSUP, EINVAL:
                if try reserveAndMove(item, to: target) { return target }
            default:
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
        throw ActionError.failed("결과 이름을 정하지 못했습니다: \(preferredName)")
    }

    /// RENAME_EXCL 대신: 대상 이름에 빈 자리 표시 항목을 배타적으로 만들어(파일은 O_CREAT|O_EXCL, 폴더는 mkdir) 이름을 예약한 뒤
    /// rename 으로 그 자리 표시를 덮는다. 예약이 EEXIST 면 false (다음 번호로). rename 이 실패하면 예약 항목을 지우고 던진다.
    /// 남는 창: 예약과 rename 사이에 다른 프로세스가 그 빈 예약 파일에 쓰면 그 내용은 덮인다 (폴더는 비어 있지 않으면 ENOTEMPTY 로 실패한다).
    /// 이미 있던 사용자 파일은 예약 단계에서 걸러지므로 덮지 않는다.
    private static func reserveAndMove(_ item: URL, to target: URL) throws -> Bool {
        var info = stat()
        guard lstat(item.path, &info) == 0 else { throw posixError(errno) }
        let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        if isDirectory {
            guard mkdir(target.path, 0o755) == 0 else {
                let code = errno
                if code == EEXIST { return false }
                throw posixError(code)
            }
            guard rename(item.path, target.path) == 0 else {
                let code = errno
                rmdir(target.path)
                throw posixError(code)
            }
            return true
        }
        let descriptor = open(target.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            let code = errno
            if code == EEXIST { return false }
            throw posixError(code)
        }
        close(descriptor)
        guard rename(item.path, target.path) == 0 else {
            let code = errno
            unlink(target.path)
            throw posixError(code)
        }
        return true
    }

    private static func posixError(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
}

/// 결과 하나(파일 또는 폴더)를 같은 폴더의 숨김 임시 이름으로 만든 뒤, 다 되면 겹치지 않는 최종 이름으로 옮긴다.
/// 실패하거나 취소되면 임시 항목을 지우므로 반쯤 쓴 파일이 남지 않는다.
struct StagedOutput: Sendable {
    let directory: URL
    let preferredName: String
    /// ".이름-xxxxxx.toktok-tmp.ext". 확장자는 끝에 남긴다: ffmpeg 처럼 확장자로 형식을 고르는 도구가 있다.
    /// 이름이 길면 바탕 이름을 잘라 NAME_MAX(255바이트) 안에 맞춘다 (최종 이름은 `preferredName` 그대로).
    let temporaryURL: URL

    init(directory: URL, preferredName: String) {
        self.directory = directory
        self.preferredName = preferredName
        let token = String(UUID().uuidString.prefix(6).lowercased())
        temporaryURL = directory.appending(path: Self.temporaryName(for: preferredName, token: token))
    }

    /// 한 이름 성분의 최대 길이 (NAME_MAX). APFS 는 유니코드 255자를 받지만 다른 볼륨(SMB·FAT·HFS+ 등)까지 생각해 UTF-8 바이트로 센다.
    static let nameMaxBytes = 255

    /// 임시 이름: 바탕 이름을 (글자 경계에서) 잘라 ".바탕-토큰.toktok-tmp.확장자" 가 255바이트를 넘지 않게 한다.
    /// Foundation 의 파일 URL 은 한글을 자모로 풀어(NFD) 시스템 호출에 넘기므로 푼 꼴의 UTF-8 바이트로 센다 ("가" 는 6바이트).
    /// 확장자만으로 넘치면 확장자를 뺀다. 최종 이름은 이 규칙과 상관없이 `preferredName` 그대로다.
    static func temporaryName(for preferredName: String, token: String) -> String {
        func size(_ text: String) -> Int { text.decomposedStringWithCanonicalMapping.utf8.count }
        let (base, ext) = FileNaming.split(preferredName)
        let fixed = size(".-\(token).toktok-tmp")
        var suffix = ext.isEmpty ? "" : "." + ext
        if fixed + size(suffix) > nameMaxBytes { suffix = "" }
        let budget = nameMaxBytes - fixed - size(suffix)
        var trimmed = ""
        var used = 0
        for character in base {
            let length = size(String(character))
            if used + length > budget { break }
            trimmed.append(character)
            used += length
        }
        return ".\(trimmed)-\(token).toktok-tmp\(suffix)"
    }

    /// 임시 항목을 최종 이름으로 옮긴다. 그 사이 같은 이름이 생겼으면 다음 번호를 쓴다 (RENAME_EXCL: 절대 덮어쓰지 않는다).
    func commit() throws -> URL {
        do {
            return try OutputLocation.moveWithoutOverwriting(temporaryURL, into: directory, preferredName: preferredName)
        } catch {
            discard()
            throw error
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at: temporaryURL)
    }

    /// `body` 가 임시 경로에 결과를 쓰면 최종 이름으로 옮겨 그 URL 을 돌려준다. 실패·취소하면 임시 항목을 지우고 다시 던진다.
    static func write(in directory: URL, name: String, _ body: (URL) async throws -> Void) async throws -> URL {
        let staged = StagedOutput(directory: directory, preferredName: name)
        do {
            try await body(staged.temporaryURL)
            guard OutputLocation.exists(staged.temporaryURL.lastPathComponent, in: directory) else {
                throw ActionError.failed("결과 파일이 만들어지지 않았습니다: \(name)")
            }
            return try staged.commit()
        } catch {
            staged.discard()
            throw error
        }
    }
}

/// 무거운 동기 작업(ImageIO, PDFKit, 파일 복사)을 메인 액터 밖에서 돌린다.
func runDetached<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .userInitiated, operation: work).value
}
