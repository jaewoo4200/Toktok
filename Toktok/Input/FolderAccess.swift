import AppKit

/// 데스크탑·문서·다운로드 폴더 접근 권한 (TCC "파일 및 폴더").
/// Spotlight 는 호출한 앱이 접근할 수 있는 곳의 결과만 돌려주므로, 이 권한이 없으면 ~/Downloads 같은 폴더와 그 안의 파일이 검색에서 빠진다.
/// 폴더를 한 번 열어 보는 것으로 시스템 프롬프트가 뜬다. 프롬프트는 호출 스레드를 막으므로 백그라운드에서 수행한다.
enum FolderAccess {
    static let standardFolders = ["Desktop", "Documents", "Downloads"]
    private static let requestedKey = "permissions.standardFoldersRequested"

    /// 표시용 이름 (standardFolders 순서)
    private static let displayNames = ["Desktop": "데스크탑", "Documents": "문서", "Downloads": "다운로드"]

    /// 한 번이라도 요청했는지. 요청 전에 폴더를 읽으면 대화상자가 뜨므로, 상태 확인은 요청한 뒤에만 실제로 읽어 본다.
    static var hasRequested: Bool {
        UserDefaults.standard.bool(forKey: requestedKey)
    }

    /// 설치 후 처음 한 번만 자동으로 요청한다 (첫 파일 검색 시점).
    static func requestStandardFoldersOnce() {
        guard !hasRequested else { return }
        requestStandardFolders()
    }

    /// 메뉴·시작 안내에서 수동으로 다시 요청할 때. 이미 허용·거부된 폴더는 조용히 지나간다.
    /// 돌려주는 작업은 대화상자에 모두 답한 뒤 끝난다 (상태를 다시 읽을 때 기다린다).
    @discardableResult
    static func requestStandardFolders() -> Task<Void, Never> {
        UserDefaults.standard.set(true, forKey: requestedKey)
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Task.detached(priority: .utility) {
            for name in standardFolders {
                _ = try? FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(name).path)
            }
        }
    }

    /// 세 폴더를 읽어 보고 상태를 정한다. 아직 요청하지 않았다면 대화상자가 뜨므로 `hasRequested` 일 때만 부른다. 메인 스레드 밖에서 부른다.
    static func readabilityState() -> PermissionState {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let blocked = standardFolders.filter { name in
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(name).path)
                return false
            } catch let error as NSError {
                return error.code == NSFileReadNoPermissionError || error.posixCode == EPERM
            }
        }
        if blocked.isEmpty { return .granted }
        if blocked.count == standardFolders.count { return .denied }
        return .partial(blocked.map { displayNames[$0] ?? $0 }.joined(separator: "·"))
    }
}
