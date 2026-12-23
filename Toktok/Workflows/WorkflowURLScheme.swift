import Foundation

/// 톡톡 URL 스킴 (workflows-21). `toktok://runtrigger/<번들 ID>/<트리거>/?argument=…` 를 워크플로 엔진의 External Trigger 처리로 넘긴다.
///
/// - Info.plist(`project.yml`)에는 `toktok` 스킴만 등록한다. `alfred` 는 등록하지 않는다: Alfred 가 깔려 있으면 Alfred 자신의 URL 을
///   가로채게 되고, 실행 중에 기본 처리 앱을 바꾸는 것은 시스템 설정을 바꾸는 일이다.
/// - 다만 `open -a Toktok "alfred://runtrigger/…"` 처럼 `alfred://runtrigger` 가 직접 넘어오면 같은 처리로 받는다 (해석은 엔진이 맡는다).
/// - 그 밖의 URL(다른 호스트·스킴)은 로그만 남기고 버린다. 인자에는 사용자 글자가 들어 있을 수 있어 로그에 남기지 않는다.
@MainActor
enum WorkflowURLScheme {
    /// 받는 스킴 (소문자). 등록은 `toktok` 만 (`project.yml` 의 CFBundleURLTypes).
    static let acceptedSchemes: Set<String> = ["toktok", "alfred"]
    static let runTriggerHost = "runtrigger"

    /// External Trigger URL 인지 (스킴·호스트는 대소문자를 가리지 않는다)
    static func isRunTrigger(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), acceptedSchemes.contains(scheme) else { return false }
        return url.host()?.lowercased() == runTriggerHost
    }

    /// AppDelegate `application(_:open:)` 가 부른다. 처리기가 처리했다고 한 URL 수를 돌려준다. 테스트는 처리기를 바꾼다.
    @discardableResult
    static func open(_ urls: [URL], handler: ((URL) -> Bool)? = nil) -> Int {
        let handler = handler ?? { WorkflowEngine.shared.handleExternalTriggerURL($0) }
        var handled = 0
        for url in urls {
            guard isRunTrigger(url) else {
                DebugLog.log("url scheme: ignored \(url.scheme ?? "-")://\(url.host() ?? "-")")
                continue
            }
            if handler(url) { handled += 1 }
        }
        return handled
    }
}
