import Foundation

/// 앱이 뜰 때 무엇을 켤지. `AppDelegate` 의 시작 분기를 한곳에 모아 테스트로 고정한다 (tests-1).
///
/// 앱 테스트의 host 로 뜨면(Debug Toktok.app 을 xcodebuild 가 띄운다) 사용자 입력·화면·남의 데이터에 닿는 것은 하나도 켜지 않는다:
/// - 전역 입력 기능(⌥⌥ 호출·드래그 휠·스니펫 자동 확장·핫키·⌘C⌘C)과 클립보드 기록 감시는 `InstanceOwnership` 이 맡는 인스턴스에서만 켜는데,
///   host 는 판정 자체를 시작하지 않는다 (테스트 중 ⌥⌥·파일 드래그에 두 번째 런처·휠이 뜨지 않게).
/// - 개발용 분산 알림 훅을 등록하지 않는다 (`TOKTOK_PID` 없이 보낸 `toktokctl` 에 host 가 함께 반응하지 않게. `DeveloperHooks.isEnabled` 도 같은 판정).
/// - 남은 임시 파일 쓸기·Caffeinate 알림 정리처럼 같은 번들 ID 의 다른 인스턴스(Release)가 쓰는 것을 건드리는 정리를 하지 않는다.
/// - 첫 실행 안내 창을 띄우지 않는다.
/// - 프로바이더 미리 읽기(`SearchCoordinator.warmUp`: 실제 연락처·Safari/Chrome 북마크·앱 색인)를 하지 않는다.
/// 데이터·캐시·로그 폴더는 `AppDataLocation` 이 host 일 때 임시 폴더로 보낸다 (학습 기록·통계·스니펫·클립보드 기록).
struct LaunchPlan: Equatable, Sendable {
    /// 전역 입력 소유 판정(`InstanceOwnership`)을 시작하고, 맡으면 `OwnedFeatures` 를 켠다
    var startsOwnedFeatures: Bool
    /// 개발용 분산 알림 훅 (Debug 빌드, `TOKTOK_DEV_HOOKS` ≠ 0)
    var installsDeveloperHooks: Bool
    /// 비정상 종료로 남은 클립 미리보기 파일 쓸기, 지난 실행의 Caffeinate 알림 지우기
    var clearsStaleState: Bool
    /// 첫 실행 안내 창
    var showsOnboarding: Bool
    /// 시작할 때 프로바이더 미리 읽기 (`SearchCoordinator.warmUp`)
    var warmsUpProviders: Bool

    static func make(isHostingTests: Bool, developerHooksEnabled: Bool) -> LaunchPlan {
        guard !isHostingTests else {
            return LaunchPlan(
                startsOwnedFeatures: false, installsDeveloperHooks: false, clearsStaleState: false, showsOnboarding: false, warmsUpProviders: false
            )
        }
        return LaunchPlan(
            startsOwnedFeatures: true, installsDeveloperHooks: developerHooksEnabled, clearsStaleState: true, showsOnboarding: true, warmsUpProviders: true
        )
    }

    /// 이 프로세스의 시작 계획
    static var current: LaunchPlan {
        make(isHostingTests: AppDataLocation.isHostingTests, developerHooksEnabled: DeveloperHooks.isEnabled)
    }
}
