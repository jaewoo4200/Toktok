import SwiftUI
import ToktokCore

/// → 로 여는 액션 목록 (F-06, F-40 의 전신). 위에 대상 항목, 아래에 적용 가능한 액션들.
/// ↑/↓ 이동, ↩ 실행, ← 또는 Esc 로 결과 목록에 돌아간다 (키 처리는 뷰 모델).
struct ActionListView: View {
    let item: RankedSearchItem
    let actions: [any ItemAction]
    let selectedIndex: Int
    /// 머리에 파일 미리보기 썸네일을 보일지 (뷰 모델 `showsActionPreview`, 높이 계산과 같은 판단)
    var showsPreview = false
    /// 지금 실행할 수 없는 줄의 이유 (액션 ID → 이유, 뷰 모델 `actionUnavailableReasons`). 휠처럼 흐리게 그리고 이유를 보인다.
    var unavailableReasons: [String: String] = [:]
    /// 머리 오른쪽의 돌아가기 안내 ("← 결과", Universal Actions 첫 단계는 "⎋ 닫기")
    var dismissLabel = "← 결과"
    /// 글자색·그림자 (런처 패널과 같은 규칙)
    let text: LauncherTextPalette
    let onActivate: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                            ActionRowView(
                                title: action.title,
                                symbol: action.symbol,
                                shortcutHint: action.shortcutHint,
                                unavailableReason: unavailableReasons[action.id],
                                helpText: (action as? ActionHelpText)?.helpText,
                                isSelected: index == selectedIndex,
                                text: text
                            )
                            .equatable()
                            .id(action.id)
                            .contentShape(.rect(cornerRadius: Theme.rowCornerRadius))
                            .onTapGesture { onActivate(index) }
                        }
                    }
                    .padding(.vertical, Theme.listVerticalPadding / 2)
                    .padding(.horizontal, Theme.listHorizontalPadding)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .onChange(of: selectedIndex) { _, newIndex in
                    guard actions.indices.contains(newIndex) else { return }
                    proxy.scrollTo(actions[newIndex].id)
                }
            }
        }
    }

    /// 머리: 아이콘(또는 파일 미리보기 썸네일), 제목, 부제, "← 결과"
    private var header: some View {
        HStack(spacing: Theme.rowSpacing) {
            if showsPreview {
                FilePreviewThumbnail(item: item.item, size: Theme.actionPreviewSize)
            } else {
                Image(nsImage: IconProvider.shared.icon(for: item.item, size: Theme.iconSize))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: Theme.iconSize, height: Theme.iconSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.item.title)
                    .font(Theme.titleFont)
                    .foregroundStyle(text.primary)
                    .lineLimit(1)
                if let subtitle = item.item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Theme.subtitleFont)
                        .foregroundStyle(text.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .glassTextShadow(text)
            Spacer(minLength: 8)
            Text(dismissLabel)
                .font(Theme.shortcutFont)
                .glassText(text.tertiary, text)
        }
        .padding(.horizontal, Theme.listHorizontalPadding + Theme.rowHorizontalPadding)
        .frame(height: showsPreview ? Theme.actionPreviewHeaderHeight : Theme.actionHeaderHeight)
    }
}

/// 액션 한 줄: SF Symbol, 이름, 단축키 힌트. 실행할 수 없으면(변환 도구 없음) 흐리게, 단축키 자리에 이유(설치 안내).
private struct ActionRowView: View, Equatable {
    let title: String
    let symbol: String
    let shortcutHint: String?
    let unavailableReason: String?
    /// 마우스를 올렸을 때 보일 글자 (없으면 제목)
    let helpText: String?
    let isSelected: Bool
    let text: LauncherTextPalette

    var body: some View {
        HStack(spacing: Theme.rowSpacing) {
            Image(systemName: symbol)
                .font(Theme.actionSymbolFont)
                .glassText(text.secondary, text)
                .frame(width: Theme.actionSymbolWidth)
            Text(title)
                .font(Theme.actionTitleFont)
                .glassText(text.primary, text)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let unavailableReason {
                Text(unavailableReason)
                    .font(Theme.subtitleFont)
                    .glassText(text.secondary, text)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else if let shortcutHint {
                Text(shortcutHint)
                    .font(Theme.shortcutFont)
                    .glassText(text.secondary, text)
            }
        }
        .padding(.horizontal, Theme.rowHorizontalPadding)
        .frame(height: Theme.actionRowHeight)
        .opacity(unavailableReason == nil ? 1 : 0.45)
        .help(unavailableReason ?? helpText ?? title)
        .glassEffect(isSelected ? Theme.selectionGlass : .identity, in: .rect(cornerRadius: Theme.rowCornerRadius))
    }
}
