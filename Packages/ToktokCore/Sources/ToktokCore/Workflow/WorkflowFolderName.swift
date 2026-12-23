import Foundation

/// 워크플로 설치·캐시·데이터 폴더 이름. info.plist 의 `bundleid` 는 워크플로 작성자가 마음대로 쓰는 값이라 경로에 붙이기 전에 거른다.
/// 순수 함수.
///
/// `bundleid` 가 `..` 이면 `…/Toktok/Workflows/..` 가 톡톡 폴더 전체를 가리키고, 덮어쓰기 설치가 그 폴더(클립보드 DB, 스니펫, 사용 기록)를
/// 통째로 지운다. `.` 이면 설치 폴더 전체다. 그래서 경로 구분자와 `.` 으로 시작하는 이름을 막는다.
public enum WorkflowFolderName {
    /// 폴더 이름으로 쓸 수 있게 다듬는다. 쓸 수 없으면 nil (호출하는 쪽이 다른 이름으로 대신한다).
    ///
    /// - 제어 문자(줄바꿈, 탭, NUL 등)를 지우고 앞뒤 공백을 잘라 낸다.
    /// - `/`(경로 구분자)와 `:`(Finder 에서 `/` 로 보이는 HFS 구분자)를 `_` 로 바꾼다.
    /// - 결과가 비었거나 `.` 으로 시작하면(`.`, `..`, 숨김 폴더) nil. 숨김 폴더는 워크플로 목록이 훑지 않아 설치해도 보이지 않는다.
    ///
    /// 보통의 번들 ID(`com.example.foo`, 한글, 공백이 든 이름)는 그대로 돌려줘서 이미 만들어진 데이터 폴더 이름과 맞는다.
    public static func sanitize(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars where scalar.properties.generalCategory != .control {
            scalars.append(scalar == "/" || scalar == ":" ? "_" : scalar)
        }
        let name = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        // "." 과 ".." 도 여기서 걸린다
        guard !name.isEmpty, !name.hasPrefix(".") else { return nil }
        return name
    }

    /// `child` 가 `parent` 바로 아래 한 칸인지 경로 글자만 보고 확인한다. 지우거나 만들기 직전의 마지막 확인용.
    ///
    /// `URL.standardized` 는 파일 시스템을 보지 않고 `.`·`..` 만 푼다. `standardizedFileURL` 은 결과 경로가 있을 때만 앞의 `/private` 를
    /// 떼어 내서, 아직 없는 설치 폴더(`/private/var/…/새폴더`)와 있는 부모 폴더(`/var/…`)의 비교가 어긋난다.
    public static func isDirectChild(_ child: URL, of parent: URL) -> Bool {
        child.standardized.deletingLastPathComponent().path == parent.standardized.path
    }
}
