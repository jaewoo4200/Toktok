import AppKit
import Contacts
import Observation

/// 톡톡이 쓰는 시스템 권한 네 가지 (SPEC 6장, N-05). 시작 안내 창, 설정 창 "시스템", 메뉴 막대, 실행 로그가 같이 쓴다.
enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case accessibility
    case folders
    case contacts
    case fullDiskAccess

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accessibility: return "손쉬운 사용"
        case .folders: return "파일 및 폴더"
        case .contacts: return "연락처"
        case .fullDiskAccess: return "전체 디스크 접근"
        }
    }

    /// 무엇에 쓰는지 (행의 부제)
    var purpose: String {
        switch self {
        case .accessibility: return "수정키 더블 탭 감지, 붙여넣기(⌘V) 합성, 드래그 휠 수정키"
        case .folders: return "데스크탑·문서·다운로드 폴더를 파일 검색에 포함"
        case .contacts: return "연락처 검색, 전화·문자"
        case .fullDiskAccess: return "선택 사항 — Safari 북마크 읽기"
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: return "accessibility"
        case .folders: return "folder"
        case .contacts: return "person.crop.circle"
        case .fullDiskAccess: return "internaldrive"
        }
    }

    /// 없으면 톡톡의 기본 기능이 빠지는 권한. 전체 디스크 접근은 Safari 북마크에만 쓰므로 선택이다.
    var isRequired: Bool { self != .fullDiskAccess }

    /// 시스템 설정 > 개인정보 보호 및 보안 의 해당 패널
    var settingsURL: URL? {
        let anchor: String
        switch self {
        case .accessibility: anchor = "Privacy_Accessibility"
        case .folders: anchor = "Privacy_FilesAndFolders"
        case .contacts: anchor = "Privacy_Contacts"
        case .fullDiskAccess: anchor = "Privacy_AllFiles"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }
}

enum PermissionState: Equatable, Sendable {
    case granted
    /// 일부만 허용 (폴더 셋 중 일부). 값은 허용되지 않은 것의 이름
    case partial(String)
    case denied
    /// 아직 묻지 않았다 (요청하면 시스템 대화상자가 뜬다)
    case notRequested
    /// 확인할 수 없다 (예: Safari 데이터가 없어 전체 디스크 접근을 시험할 파일이 없음). 값은 이유
    case unknown(String)

    var isGranted: Bool { self == .granted }

    var label: String {
        switch self {
        case .granted: return "허용됨"
        case .partial(let missing): return "\(missing) 빠짐"
        case .denied: return "꺼져 있음"
        case .notRequested: return "아직 요청 안 함"
        case .unknown(let reason): return reason
        }
    }

    /// 로그용 짧은 이름
    var code: String {
        switch self {
        case .granted: return "granted"
        case .partial: return "partial"
        case .denied: return "denied"
        case .notRequested: return "notRequested"
        case .unknown: return "unknown"
        }
    }
}

/// 한 시점의 권한 상태. 상태를 읽는 것만으로 시스템 대화상자가 뜨지 않게 한다:
/// 폴더는 한 번 요청한 뒤에만 실제로 읽어 보고(그 전에 읽으면 대화상자가 뜬다), 전체 디스크 접근은 대화상자 없이 실패만 한다.
struct PermissionSnapshot: Equatable, Sendable {
    var accessibility: PermissionState
    var folders: PermissionState
    var contacts: PermissionState
    var fullDiskAccess: PermissionState

    subscript(kind: PermissionKind) -> PermissionState {
        switch kind {
        case .accessibility: return accessibility
        case .folders: return folders
        case .contacts: return contacts
        case .fullDiskAccess: return fullDiskAccess
        }
    }

    /// 파일을 읽어 보는 확인(폴더, 전체 디스크 접근)은 메인 스레드 밖에서 한다.
    static func current() async -> PermissionSnapshot {
        let foldersRequested = FolderAccess.hasRequested
        return await Task.detached(priority: .utility) {
            PermissionSnapshot(
                accessibility: AccessibilityPermission.isTrusted ? .granted : .denied,
                folders: foldersRequested ? FolderAccess.readabilityState() : .notRequested,
                contacts: contactsState(CNContactStore.authorizationStatus(for: .contacts)),
                fullDiskAccess: fullDiskAccessState()
            )
        }.value
    }

    /// 꺼져 있는 필수 권한 수. 연락처 검색을 끈 경우 연락처는 세지 않는다.
    func missingRequiredCount(contactsEnabled: Bool) -> Int {
        PermissionKind.allCases.filter { kind in
            guard kind.isRequired, kind != .contacts || contactsEnabled else { return false }
            return !self[kind].isGranted
        }.count
    }

    var logDescription: String {
        "ax=\(accessibility.code) folders=\(folders.code) contacts=\(contacts.code) fda=\(fullDiskAccess.code)"
    }

    private static func contactsState(_ status: CNAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: return .granted
        case .notDetermined: return .notRequested
        case .denied, .restricted: return .denied
        @unknown default: return .unknown("알 수 없음")
        }
    }

    /// Safari 북마크 파일(없으면 Safari 폴더)을 열어 본다. 권한이 없으면 대화상자 없이 EPERM 으로 실패한다 (BookmarkProvider 와 같은 판정).
    private static func fullDiskAccessState() -> PermissionState {
        let safari = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Safari", isDirectory: true)
        let bookmarks = safari.appendingPathComponent("Bookmarks.plist")
        do {
            let handle = try FileHandle(forReadingFrom: bookmarks)
            try? handle.close()
            return .granted
        } catch let error as NSError where error.code == NSFileReadNoPermissionError || error.posixCode == EPERM {
            return .denied
        } catch {
            // 북마크 파일이 없으면 폴더 목록으로 시험한다
        }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: safari.path)
            return .granted
        } catch let error as NSError where error.code == NSFileReadNoPermissionError || error.posixCode == EPERM {
            return .denied
        } catch {
            return .unknown("Safari 데이터가 없어 확인 못 함")
        }
    }
}

extension NSError {
    /// Foundation 오류 밑에 깔린 POSIX 오류 번호 (없으면 nil)
    var posixCode: Int32? {
        if domain == NSPOSIXErrorDomain { return Int32(code) }
        return (userInfo[NSUnderlyingErrorKey] as? NSError)?.posixCode
    }
}

/// 권한 상태를 들고 있다가 창이 보일 때·앱이 활성화될 때 다시 읽는다. 시작 안내 창과 설정 창이 같은 인스턴스를 쓴다.
@MainActor
@Observable
final class PermissionMonitor {
    static let shared = PermissionMonitor()

    private(set) var snapshot = PermissionSnapshot(
        accessibility: AccessibilityPermission.isTrusted ? .granted : .denied,
        folders: .unknown("확인 중"),
        contacts: .unknown("확인 중"),
        fullDiskAccess: .unknown("확인 중")
    )
    private var refreshTask: Task<Void, Never>?

    func refresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            let latest = await PermissionSnapshot.current()
            guard !Task.isCancelled else { return }
            if latest != snapshot { snapshot = latest }
        }
    }

    /// 행의 버튼이 할 일. 아직 묻지 않은 권한은 시스템 대화상자로 요청하고, 그 밖에는 시스템 설정의 해당 패널을 연다.
    func perform(_ kind: PermissionKind) {
        let state = snapshot[kind]
        switch (kind, state) {
        case (.folders, .notRequested):
            Task {
                await FolderAccess.requestStandardFolders().value
                refresh()
            }
        case (.contacts, .notRequested):
            Task {
                _ = await ContactsAccess.request()
                refresh()
            }
        default:
            if let url = kind.settingsURL { NSWorkspace.shared.open(url) }
        }
    }

    /// 행 버튼 제목
    func actionTitle(for kind: PermissionKind) -> String {
        switch (kind, snapshot[kind]) {
        case (.folders, .notRequested), (.contacts, .notRequested): return "권한 요청"
        default: return "시스템 설정 열기"
        }
    }

    /// 허용 안 된 권한의 안내 문구 (허용됐으면 nil)
    func hint(for kind: PermissionKind) -> String? {
        let state = snapshot[kind]
        guard !state.isGranted else { return nil }
        switch kind {
        case .accessibility:
            return "목록에서 톡톡을 켭니다. 켜고 나면 몇 초 안에 더블 탭이 동작합니다 (재실행 불필요)."
        case .folders:
            return state == .notRequested
                ? "누르면 폴더마다 허용 창이 뜹니다."
                : "파일 및 폴더 목록에서 톡톡을 펼쳐 데스크탑·문서·다운로드를 켭니다."
        case .contacts:
            return state == .notRequested ? "누르면 연락처 허용 창이 뜹니다." : "연락처 목록에서 톡톡을 켭니다."
        case .fullDiskAccess:
            return "목록에 톡톡이 없으면 + 로 /Applications/Toktok.app 을 넣고 켭니다. 시스템이 다시 열기를 물으면 \"종료 후 다시 열기\"."
        }
    }
}
