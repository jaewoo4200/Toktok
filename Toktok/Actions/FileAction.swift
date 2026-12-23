import AppKit
import ToktokCore
import UniformTypeIdentifiers

/// 파일에 적용하는 동작의 공통 인터페이스 (SPEC F-40). 검색창(F-06)과 드래그 휠(F-30)이 같은 구현을 쓴다.
///
/// - 입력은 파일 URL 들. `canHandle` 은 URL 의 종류(UTType, 폴더/번들 여부)로 적용 가능 여부를 판단한다.
/// - `perform` 은 새로 만들어진 결과 파일들을 돌려준다 (변환·압축). 열기·복사처럼 파일을 만들지 않으면 빈 배열.
/// - 원본은 덮어쓰지 않는다 (F-31). 휴지통 이동처럼 되돌릴 수 있는 변경만 확인 없이 한다.
@MainActor
protocol FileAction: AnyObject {
    var id: String { get }
    var title: String { get }
    /// SF Symbol 이름
    var symbol: String { get }
    var category: ActionCategory { get }
    /// 이 입력에 적용은 되지만 지금은 실행할 수 없는 이유 (예: "ffmpeg 필요"). nil 이면 실행 가능. `canHandle` 이 참인 입력에 대해서만 묻는다.
    /// 휠은 이 항목을 흐리게 보여 주고 실행하지 않는다 (F-31 외부 도구 없을 때). 입력에 따라 다를 수 있다 (MOV→MP4 는 내장, MKV→MP4 는 ffmpeg).
    func unavailableReason(for urls: [URL]) -> String?
    func canHandle(_ urls: [URL]) -> Bool
    @discardableResult
    func perform(_ urls: [URL]) async throws -> [URL]
}

extension FileAction {
    func unavailableReason(for urls: [URL]) -> String? { nil }
}

/// FileAction 이면서 ItemAction 인 타입은 SearchItem 의 경로를 URL 로 바꿔 파일 액션에 넘긴다. 경로 없는 항목(연락처, 웹 검색)은 처리하지 않는다.
extension FileAction where Self: ItemAction {
    func canHandle(_ item: SearchItem) -> Bool {
        guard let url = item.url else { return false }
        return canHandle([url])
    }

    func perform(_ item: SearchItem) async throws {
        guard let url = item.url else { throw ActionError.noPath }
        _ = try await perform([url])
    }
}

/// 파일 URL 의 종류 판정 (액션의 canHandle 용)
enum FileKind {
    /// .app 번들
    static func isApplication(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "app"
    }

    /// 환경설정 패널
    static func isPreferencePane(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "prefpane"
    }

    /// 앱·환경설정 패널처럼 "실행"하는 번들
    static func isLaunchable(_ url: URL) -> Bool {
        isApplication(url) || isPreferencePane(url)
    }

    /// 패키지가 아닌 보통 폴더
    static func isPlainFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        return !NSWorkspace.shared.isFilePackage(atPath: url.path)
    }

    /// 파일의 UTType (없으면 nil)
    static func contentType(of url: URL) -> UTType? {
        try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
    }

    /// 모든 URL 이 주어진 유형들 중 하나에 속하는지 (변환 액션의 canHandle 용)
    static func allConform(_ urls: [URL], to types: [UTType]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { url in
            guard let type = contentType(of: url) else { return false }
            return types.contains { type.conforms(to: $0) }
        }
    }
}
