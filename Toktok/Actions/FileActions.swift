import AppKit
import ToktokCore

/// 기본 파일 액션 (SPEC F-06 → F-40). 모두 `FileAction` 이라 드래그 휠(F-30)에서도 그대로 쓴다.

/// ↩: 앱은 실행, 폴더는 Finder 로, 파일은 기본 앱으로 연다.
@MainActor
final class OpenAction: FileAction, ItemAction {
    let id = "open"
    let title = "열기"
    let symbol = "arrow.up.forward.app"
    let shortcutHint: String? = "↩"

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }

    func perform(_ urls: [URL]) async throws -> [URL] {
        for url in urls {
            if FileKind.isApplication(url) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            } else if !NSWorkspace.shared.open(url) {
                throw ActionError.failed("열 수 없습니다: \(url.path)")
            }
        }
        return []
    }
}

/// ⌘↩: Finder 에서 보기
@MainActor
final class RevealInFinderAction: FileAction, ItemAction {
    /// `find ` 질의 결과의 ↩ 기본 액션 (SearchCoordinator.applyingFileIntent)
    static let actionID = "reveal"
    let id = actionID
    let title = "Finder에서 보기"
    let symbol = "folder"
    let shortcutHint: String? = "⌘↩"

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }

    func perform(_ urls: [URL]) async throws -> [URL] {
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        return []
    }
}

/// ⌥↩: 경로 복사 (여러 개면 줄바꿈으로 잇는다)
@MainActor
final class CopyPathAction: FileAction, ItemAction {
    let id = "copyPath"
    let title = "경로 복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = "⌥↩"

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }

    /// ⌥ 를 누르고 있으면 복사될 전체 경로를 보여준다
    func holdHint(for item: SearchItem) -> String? { item.path }

    func perform(_ urls: [URL]) async throws -> [URL] {
        Pasteboard.copy(urls.map(\.path).joined(separator: "\n"))
        return []
    }
}

/// ⌃↩: 터미널에서 열기 (폴더면 그 폴더, 파일이면 상위 폴더)
@MainActor
final class OpenInTerminalAction: FileAction, ItemAction {
    let id = "terminal"
    let title = "터미널에서 열기"
    let symbol = "terminal"
    let shortcutHint: String? = "⌃↩"

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && !urls.contains(where: FileKind.isLaunchable)
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        // 패키지(.xcodeproj, .rtfd, .photoslibrary 등)는 폴더지만 사용자에게는 파일이므로 상위 폴더를 연다.
        let targets = urls.map { FileKind.isPlainFolder($0) ? $0 : $0.deletingLastPathComponent() }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        try await NSWorkspace.shared.open(targets, withApplicationAt: terminal, configuration: config)
        return []
    }
}

/// 휴지통으로 이동 (앱 제외). 되돌릴 수 있으므로 확인 없이 수행하되, 액션 목록에서만 접근 가능.
@MainActor
final class MoveToTrashAction: FileAction, ItemAction {
    let id = "trash"
    let title = "휴지통으로 이동"
    let symbol = "trash"
    let shortcutHint: String? = nil

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && !urls.contains(where: FileKind.isLaunchable)
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        for url in urls {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        }
        return []
    }
}

/// 클립보드에 문자열 하나 넣기 (여러 액션이 같이 쓴다)
@MainActor
enum Pasteboard {
    /// 문자열을 클립보드에 쓴다. 테스트는 이름 붙은 보드를 넘긴다.
    static func copy(_ string: String, to pasteboard: NSPasteboard = .general) {
        // 같은 핫키 눌림의 선택 텍스트 ⌘C 늦은 복원 감시가 이 결과를 되돌리지 않게 (E-hotkeys-1)
        SelectedTextCapture.cancelLateRestore(on: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }
}
