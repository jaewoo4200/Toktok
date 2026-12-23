import AppKit
import SwiftUI

/// 설정 창 "검색" 페이지의 브라우저 북마크 섹션: Safari·Chrome 북마크 검색 켜기, 북마크만 찾기 키워드, Safari 전체 디스크 접근 안내.
/// 북마크는 기본 검색 결과에 섞여 나오므로 기능 페이지가 아니라 검색 페이지에 둔다 (leftovers-11).
struct BookmarkSettingsSection: View {
    @Bindable var features: FeatureSettings

    /// Safari 북마크를 읽을 수 있는지 (nil: 파일 없음). 앱이 활성화될 때마다 다시 확인한다 (권한을 켜고 돌아오는 경우).
    @State private var safariReadable = BookmarkProvider.isSafariReadable()

    var body: some View {
        Section {
            FeatureRow(
                title: "브라우저 북마크",
                symbol: "bookmark",
                detail: "기본 검색에서 북마크 제목·주소로 찾습니다. ↩ 그 브라우저에서 열기, ⌥↩ 주소 복사. 5분마다 다시 읽습니다.",
                isOn: bookmarksEnabled
            ) {
                Toggle("Safari", isOn: $features.safariBookmarksEnabled)
                if features.safariBookmarksEnabled, safariReadable == false {
                    LabeledContent("Safari 권한") {
                        HStack(spacing: 10) {
                            Label("전체 디스크 접근 필요", systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(.orange)
                            Button("시스템 설정 열기") {
                                if let url = URL(string: BookmarkProvider.fullDiskAccessURL) { NSWorkspace.shared.open(url) }
                            }
                            .buttonStyle(.glass)
                        }
                    }
                }
                Toggle("Chrome (모든 프로필)", isOn: $features.chromeBookmarksEnabled)
                KeywordField(title: "북마크만 찾기", text: $features.bookmarkKeyword, placeholder: FeatureSettings.Defaults.bookmarkKeyword)
            }
            // 설정 검색·show(section:) 으로 스크롤할 자리 (한 행에 붙인다)
            .id(SettingsSection.bookmarks)
        } header: {
            SettingsSectionHeader(section: .bookmarks)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            safariReadable = BookmarkProvider.isSafariReadable()
        }
    }

    /// 두 브라우저 중 하나라도 켜져 있으면 켜짐. 끄면 둘 다 끄고, 켜면 둘 다 켠다.
    private var bookmarksEnabled: Binding<Bool> {
        Binding(
            get: { features.safariBookmarksEnabled || features.chromeBookmarksEnabled },
            set: { isOn in
                features.safariBookmarksEnabled = isOn
                features.chromeBookmarksEnabled = isOn
            }
        )
    }
}
