import Foundation
import ToktokCore

/// Alfred 기본 기능 프로바이더 묶음. AppDelegate 가 기존 프로바이더 목록 뒤에 한 줄로 붙인다.
/// 순서: 계산기(맨 위 고정)가 먼저 끝나도록 앞에 둔다. 나머지는 서로 독립.
@MainActor
enum FeatureProviders {
    static func make(features: FeatureSettings = .shared, snippets: SnippetStore = .shared) -> [SearchProvider] {
        [
            CalculatorProvider(features: features),
            URLProvider(),
            URLHistoryProvider(),
            TerminalProvider(features: features),
            SystemCommandProvider(features: features),
            DictionaryProvider(features: features),
            BookmarkProvider(features: features),
            SnippetProvider(features: features, store: snippets),
            HelpProvider(),
        ] + IntegrationProviders.make()
    }
}
