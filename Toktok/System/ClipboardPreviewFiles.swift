import AppKit
import Darwin
import Foundation
import ToktokCore

/// 클립 항목을 Quick Look(⇧ 짧게·⌘Y)과 → 액션 목록 머리 미리보기로 보여 줄 파일 (F-13).
///
/// 계약:
/// - 이미지 클립: 저장소의 원본 PNG (`ClipboardStore.imageURL(id:)`). 파일 클립: 복사한 경로 가운데 처음으로 있는 것.
///   텍스트 클립: 임시 폴더(`NSTemporaryDirectory()/toktok-quicklook/<pid>/<id>.txt`)에 전체 텍스트를 UTF-8 로 써서 그 파일.
/// - 텍스트 파일은 같은 항목이면 다시 쓰지 않는다 (기록 항목의 내용은 바뀌지 않는다).
/// - 텍스트 파일은 런처가 보이는 동안만 쓴다 (`setActive`: 런처가 보일 때 true, 숨길 때 false + 폴더 삭제). 숨긴 뒤에 늦게 도는
///   썸네일 작업(SwiftUI `.task` 취소는 다음 갱신 때 온다)이 지운 파일을 다시 쓰지 않게.
/// - 런처를 숨길 때·앱이 끝날 때 `removeAll` 로 이 프로세스의 폴더를 지운다. 기록에서 항목을 지우면(⌘⌫·전체 삭제) 그 파일도 지운다
///   (`ClipboardHistory.previewFiles`). 시작할 때 `sweepStale` 이 톡톡이 아닌(끝났거나 PID 가 다른 프로세스에 다시 쓰인) 폴더를 지운다
///   (비정상 종료로 남은 것). 프로세스마다 폴더를 나누는 것은 함께 떠 있는 다른 톡톡 인스턴스가 숨길 때 이쪽 미리보기 파일을 지우지 않게.
/// - 한계: 텍스트 파일은 메인 스레드에서 동기로 읽고 쓴다 (저장소가 메인 액터. 클립 하나는 많아야 수 MB).
/// - 클립보드 기록에는 비밀번호 같은 값이 있을 수 있어 폴더는 0700, 파일은 0600 으로 쓰고 오래 남기지 않는다.
@MainActor
final class ClipboardPreviewFiles {
    static let shared = ClipboardPreviewFiles(history: .shared)

    /// 모든 프로세스의 미리보기 폴더가 들어가는 곳
    nonisolated static var defaultRoot: URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appending(path: "toktok-quicklook", directoryHint: .isDirectory)
    }

    /// 이 프로세스가 텍스트 파일을 쓰는 폴더
    let directory: URL
    private let history: ClipboardHistory
    /// 텍스트 파일을 새로 써도 되는지 (런처가 보이는 동안)
    private(set) var isActive = true

    /// 테스트는 임시 저장소의 기록과 임시 폴더를 넘긴다.
    init(history: ClipboardHistory, directory: URL? = nil) {
        self.history = history
        self.directory = directory ?? Self.defaultRoot.appending(
            path: String(ProcessInfo.processInfo.processIdentifier), directoryHint: .isDirectory
        )
        history.previewFiles = self
    }

    /// 미리보기를 보일 수 있는 클립 항목인지. 파일을 읽거나 쓰지 않는 가벼운 판단이라 높이 계산에 써도 된다
    /// (실제 파일을 찾지 못하면 미리보기 자리에 아이콘이 보인다). 안내 줄(빈 기록)은 아니다.
    nonisolated static func canPreview(_ item: SearchItem) -> Bool {
        guard item.kind == .clipboard, item.payload[ClipboardPayload.entryID] != nil,
              let raw = item.payload[ClipboardPayload.kind] else { return false }
        return ClipboardContentKind(rawValue: raw) != nil
    }

    /// 미리볼 파일. 클립 항목이 아니거나 내용을 찾지 못하면 nil. 텍스트 클립은 처음 부를 때 임시 파일을 쓴다.
    func url(for item: SearchItem) -> URL? {
        guard let id = ClipboardPayload.entryID(of: item),
              let kind = item.payload[ClipboardPayload.kind].flatMap(ClipboardContentKind.init(rawValue:)) else { return nil }
        let fileManager = FileManager.default
        switch kind {
        case .image:
            guard let url = history.store?.imageURL(id: id), fileManager.fileExists(atPath: url.path) else { return nil }
            return url
        case .files:
            guard let path = history.entry(id: id)?.filePaths.first(where: { fileManager.fileExists(atPath: $0) }) else { return nil }
            return URL(fileURLWithPath: path)
        case .text:
            return textFileURL(id: id, preloaded: item.payload[LargeTypePayload.text])
        }
    }

    /// 런처가 보일 때 true, 숨길 때 false. false 로 바꾸면 폴더를 지우고 다시 true 가 될 때까지 텍스트 파일을 쓰지 않는다.
    func setActive(_ active: Bool) {
        isActive = active
        if !active { removeAll() }
    }

    /// 이 프로세스의 미리보기 폴더를 지운다 (없으면 아무 일도 하지 않는다)
    func removeAll() {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    /// 기록에서 지운 항목의 텍스트 파일을 지운다 (없으면 아무 일도 하지 않는다)
    func remove(id: String) {
        guard let name = Self.fileName(for: id) else { return }
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 지금 떠 있는 톡톡이 쓰지 않는 폴더를 지운다: 이름이 pid 인 폴더 가운데 그 pid 가 톡톡 프로세스가 아닌 것
    /// (끝났거나, 끝난 뒤 그 번호가 다른 프로세스에 다시 쓰였다). 앱 시작 때 한 번.
    nonisolated static func sweepStale(root: URL = defaultRoot, isToktok: (pid_t) -> Bool = ClipboardPreviewFiles.isToktokProcess) {
        let fileManager = FileManager.default
        guard let names = try? fileManager.contentsOfDirectory(atPath: root.path) else { return }
        for name in names {
            guard let pid = pid_t(name), !isToktok(pid) else { continue }
            try? fileManager.removeItem(at: root.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// pid 가 지금 이 앱과 같은 번들 ID 의 프로세스인지
    nonisolated static func isToktokProcess(_ pid: pid_t) -> Bool {
        isToktokProcess(pid, bundleID: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier })
    }

    /// 판정 규칙 (테스트는 번들 ID 조회를 바꾼다): 살아 있고 번들 ID 가 톡톡과 같다
    nonisolated static func isToktokProcess(_ pid: pid_t, bundleID: (pid_t) -> String?) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        return bundleID(pid) == toktokBundleID
    }

    nonisolated static var toktokBundleID: String { Bundle.main.bundleIdentifier ?? "com.jaewoolee.toktok" }

    // MARK: - 텍스트

    /// 파일 이름에 쓸 수 있는 항목 ID (저장소 ID 는 UUID 다. 그 밖의 글자가 섞이면 쓰지 않는다)
    nonisolated static func fileName(for id: String) -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !id.isEmpty, id.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        return id + ".txt"
    }

    private func textFileURL(id: String, preloaded: String?) -> URL? {
        guard let name = Self.fileName(for: id) else { return nil }
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: url.path) { return url }
        // 런처를 숨긴 뒤(늦게 도는 썸네일 작업)에는 쓰지 않는다
        guard isActive else { return nil }
        // 요약이 전체면 provider 가 payload 에 실어 두었다. 아니면 저장소에서 전체를 읽는다.
        guard let text = preloaded ?? history.store?.text(for: id) else { return nil }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            DebugLog.log("clipboard preview: cannot create \(directory.path): \(error.localizedDescription)")
            return nil
        }
        guard fileManager.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            DebugLog.log("clipboard preview: cannot write \(name)")
            return nil
        }
        Self.markUTF8(url)
        return url
    }

    /// Quick Look·텍스트 편집기가 인코딩을 짐작하지 않게 UTF-8 표식(확장 속성)을 단다
    nonisolated private static func markUTF8(_ url: URL) {
        // 값 형식은 "이름;CFStringEncoding" (UTF-8 = 0x08000100)
        let value = "UTF-8;\(CFStringBuiltInEncodings.UTF8.rawValue)"
        _ = value.withCString { pointer in
            setxattr(url.path, "com.apple.TextEncoding", pointer, strlen(pointer), 0, 0)
        }
    }
}
