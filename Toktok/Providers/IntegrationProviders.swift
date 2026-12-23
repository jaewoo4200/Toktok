import Foundation
import ToktokCore

/// 연동 기능 프로바이더 묶음 (배터리, Music, 1Password, 사용자 정의 명령). `FeatureProviders.make` 가 한 줄로 붙인다.
/// 이메일·iMessage 키워드는 연락처 색인을 같이 쓰므로 `ContactsProvider` 가 맡는다.
@MainActor
enum IntegrationProviders {
    static func make(settings: IntegrationSettings = .shared) -> [SearchProvider] {
        [
            BatteryProvider(settings: settings),
            MusicProvider(settings: settings),
            OnePasswordProvider(settings: settings),
            CustomCommandProvider(settings: settings),
        ]
    }
}
