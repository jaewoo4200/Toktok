import Foundation

/// 키워드 칸 하나에 여러 키워드를 `||` 로 이어 쓴 것 (Alfred 5.1 "Advanced Keywords": `first||second||third`).
/// 키워드·스크립트 필터·파일 필터·목록 필터 등 모든 키워드 칸에 적용된다 (alfredapp.com/help/workflows/advanced/keywords).
///
/// 앱의 `WorkflowStore.keywordBindings` 는 `{var:…}` 를 먼저 치환한 뒤 이 함수로 나눈다.
public enum AlfredKeywordList {
    public static let separator = "||"

    /// `||` 로 나눠 앞뒤 공백을 지우고, 빈 것과 중복을 뺀다 (처음 나온 순서 유지).
    /// `|` 하나는 구분자가 아니다. `a|||b` 는 앞에서부터 `||` 를 찾으므로 `["a", "|b"]`.
    /// `[가정]` 공백 처리와 중복 제거는 공개 문서에 없어 톡톡이 정한 것이다.
    public static func split(_ raw: String) -> [String] {
        var seen = Set<String>()
        return raw.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
