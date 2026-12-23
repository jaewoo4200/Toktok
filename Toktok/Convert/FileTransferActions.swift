import AppKit
import ToktokCore

/// AirDrop 으로 보내기 (F-33). 시스템 공유 서비스를 쓴다.
@MainActor
final class AirDropAction: FileAction, ItemAction {
    let id = "action.airdrop"
    let title = "AirDrop"
    let symbol = "antenna.radiowaves.left.and.right"
    let category: ActionCategory = .action
    let shortcutHint: String? = nil

    func canHandle(_ urls: [URL]) -> Bool {
        !urls.isEmpty && FileInspection.allExist(urls)
    }

    func perform(_ urls: [URL]) async throws -> [URL] {
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            throw ActionError.failed("AirDrop 을 쓸 수 없습니다 (Wi-Fi·Bluetooth 를 확인하세요)")
        }
        NSApp.activate()
        service.perform(withItems: urls)
        return []
    }
}

/// 폴더 고르기 창 (복사·이동 대상)
@MainActor
enum FolderPicker {
    static func choose(prompt: String, message: String) -> URL? {
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        panel.message = message
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// 폴더에 복사·폴더로 이동의 공통 부분: 실행 때 폴더를 고르고, 항목마다 겹치지 않는 이름으로 옮긴다.
@MainActor
class FolderTransferAction: ConversionAction {
    /// 폴더를 고르는 함수 (테스트에서 바꿔 끼운다). nil 을 돌려주면 취소.
    var chooseFolder: @MainActor (_ prompt: String, _ message: String) -> URL?
    private let prompt: String

    init(id: String, title: String, symbol: String, prompt: String, settings: DragWheelSettings?) {
        self.prompt = prompt
        self.chooseFolder = FolderPicker.choose(prompt:message:)
        super.init(id: id, title: title, symbol: symbol, category: .action, settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        urls.allSatisfy(\.isFileURL)
    }

    /// 실행마다 폴더를 고르고, 그 폴더로 옮기는 처리 함수를 돌려준다 (폴더는 인스턴스에 두지 않는다: 겹친 실행이 서로의 폴더를 덮지 않게)
    override func prepare(for urls: [URL]) async throws -> FileConversion {
        let what = urls.count == 1 ? "‘\(urls[0].lastPathComponent)’" : "항목 \(urls.count)개"
        guard let folder = chooseFolder(prompt, "\(what)을(를) \(prompt)할 폴더를 고르세요") else { throw CancellationError() }
        return { [self] url, _, _ in try await transfer(url, to: folder) }
    }

    /// 항목 하나를 `destination` 으로 옮긴다 (하위 클래스가 재정의한다)
    func transfer(_ url: URL, to destination: URL) async throws -> [URL] {
        throw ActionError.failed("\(title): 구현되지 않았습니다")
    }

    /// 비교용 경로 (심볼릭 링크와 /private 접두를 정리한 것. 결과 URL 에는 쓰지 않는다)
    static func comparablePath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// 폴더를 자기 자신이나 그 안으로 옮기거나 복사하려는지
    static func isInside(_ destination: URL, of source: URL) -> Bool {
        let source = comparablePath(source)
        let destination = comparablePath(destination)
        return destination == source || destination.hasPrefix(source.hasSuffix("/") ? source : source + "/")
    }
}

/// 취소를 항목 단위로 확인하는 복사 (FileManager.copyItem + 대리자).
/// 폴더를 복사할 때 항목(파일·하위 폴더)마다 `isCancelled` 를 묻고, 취소됐으면 남은 항목을 건너뛴 뒤 CancellationError 를 던진다.
/// 반쯤 된 사본은 호출자가 지운다 (StagedOutput.discard). 파일 하나를 복사하는 도중에는 멈추지 않는다 (동기 호출): 큰 파일 하나는 끝까지 복사한 뒤 취소로 끝난다.
/// 이동에는 쓰지 않는다: 볼륨을 건너는 moveItem 은 복사 뒤 원본을 지우므로 항목을 건너뛰게 하면 안 된다.
enum CancellableCopy {
    static func copy(_ source: URL, to destination: URL, isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }) throws {
        let delegate = Delegate(isCancelled: isCancelled)
        let manager = FileManager()
        manager.delegate = delegate
        do {
            try withExtendedLifetime(delegate) {
                try manager.copyItem(at: source, to: destination)
            }
        } catch {
            if isCancelled() { throw CancellationError() }
            throw error
        }
        if isCancelled() { throw CancellationError() }
    }

    private final class Delegate: NSObject, FileManagerDelegate {
        let isCancelled: @Sendable () -> Bool

        init(isCancelled: @escaping @Sendable () -> Bool) {
            self.isCancelled = isCancelled
        }

        func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
            !isCancelled()
        }
    }
}

/// 폴더에 복사… (F-33): 고른 폴더에 복사본을 만든다. 이름이 겹치면 "이름 2".
/// 실행 중 HUD 로 취소하면 복사를 (항목 단위로) 멈추고 임시 사본을 지운다. 복사가 끝났어도 확정 전에 취소됐으면 확정하지 않는다.
@MainActor
final class CopyToFolderAction: FolderTransferAction {
    /// 항목 하나를 (임시 이름으로) 복사하는 함수. 메인 액터 밖(detached)에서 불린다. 테스트에서 바꿔 끼운다 (끊기지 않는 느린 복사).
    var copyItem: @Sendable (_ source: URL, _ destination: URL) throws -> Void = { try CancellableCopy.copy($0, to: $1) }

    init(settings: DragWheelSettings? = nil) {
        super.init(id: "action.copyTo", title: "폴더에 복사…", symbol: "doc.on.clipboard", prompt: "복사", settings: settings)
    }

    override func transfer(_ url: URL, to destination: URL) async throws -> [URL] {
        guard !Self.isInside(destination, of: url) else {
            throw ActionError.failed("폴더를 자기 안으로 복사할 수 없습니다: \(url.lastPathComponent)")
        }
        let name = url.lastPathComponent
        let copyItem = self.copyItem
        return [try await runDetachedCancellable {
            // 대상 폴더 안의 숨김 임시 이름에 복사하고, 다 되면 최종 이름으로 옮긴다 (StagedOutput).
            // 복사가 중간에 실패하거나 취소되면 임시 항목을 지우므로 반쯤 복사된 항목이 최종 이름으로 남지 않는다.
            // 임시 이름은 UUID 라 겹치지 않고, 최종 이름이 그 사이 생겼으면 commit 이 다음 번호를 쓴다 (RENAME_EXCL, 덮어쓰지 않음).
            let staged = StagedOutput(directory: destination, preferredName: name)
            do {
                try Task.checkCancellation()
                try copyItem(url, staged.temporaryURL)
                // 복사가 끝났어도 그 사이 취소됐으면 확정하지 않는다 (사본을 지우고 취소로 끝낸다)
                try Task.checkCancellation()
                return try staged.commit()
            } catch {
                staged.discard()
                throw error
            }
        }]
    }
}

/// 폴더로 이동… (F-33): 고른 폴더로 옮긴다. 이미 그 폴더에 있으면 건너뛴다. 이름이 겹치면 "이름 2".
@MainActor
final class MoveToFolderAction: FolderTransferAction {
    init(settings: DragWheelSettings? = nil) {
        super.init(id: "action.moveTo", title: "폴더로 이동…", symbol: "folder.badge.plus", prompt: "이동", settings: settings)
    }

    override func canHandle(_ urls: [URL], descriptors: [FileDescriptor]) -> Bool {
        super.canHandle(urls, descriptors: descriptors) && !urls.contains(where: FileKind.isLaunchable)
    }

    override func transfer(_ url: URL, to destination: URL) async throws -> [URL] {
        // 이미 그 폴더에 있다
        if Self.comparablePath(url.deletingLastPathComponent()) == Self.comparablePath(destination) { return [] }
        guard !Self.isInside(destination, of: url) else {
            throw ActionError.failed("폴더를 자기 안으로 옮길 수 없습니다: \(url.lastPathComponent)")
        }
        let name = url.lastPathComponent
        return [try await runDetachedCancellable {
            var lastError: Error?
            for _ in 0..<5 {
                // 옮기기 전에만 취소를 본다. 시작한 이동은 끝까지 간다 (볼륨을 건너면 복사 뒤 원본 삭제라 중간에 멈추면 안 된다):
                // 그렇게 옮겨진 항목은 결과로 돌려주고, 실행기는 "취소됨 · N개는 이미 처리됨" 으로 알린다.
                try Task.checkCancellation()
                let target = OutputLocation.uniqueURL(in: destination, preferred: name)
                do {
                    try FileManager.default.moveItem(at: url, to: target)
                    return target
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    lastError = error
                }
            }
            throw lastError ?? ActionError.failed("옮기지 못했습니다: \(name)")
        }]
    }
}
