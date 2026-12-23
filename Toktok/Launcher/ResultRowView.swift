import SwiftUI
import ToktokCore

/// 결과 한 줄: 아이콘 32pt, 제목(매칭 글자 굵게), 부제(경로, 가운데 생략), 오른쪽에 종류 표시와 단축키.
/// 값만 받는 Equatable 뷰라 입력이 그대로면 SwiftUI 가 본문을 다시 계산하지 않는다.
/// `hint` 가 있으면(선택된 줄에서 수정키를 누르고 있을 때) 부제와 단축키를 그 액션의 것으로 바꿔 보여준다.
/// 글자색은 선택 여부와 상관없이 `text` 의 스타일 (선택 줄의 색조 유리 위에서도 같은 톤·그림자).
struct ResultRowView: View, Equatable {
    let ranked: RankedSearchItem
    /// 목록 안 위치 (0 기반). ⌘1…⌘9 표시에 쓴다 (보이는 줄이 아니라 목록의 1~9번째).
    let index: Int
    let isSelected: Bool
    let hint: RowHint?
    let text: LauncherTextPalette
    /// 다른 줄의 ⌘1…⌘9 표시 (설정 `showsRowShortcuts`). 선택 줄의 ↩·수정키 힌트는 늘 보인다.
    let showsShortcutNumber: Bool
    /// 파일 버퍼에 든 항목이면 아이콘 모서리에 위쪽 화살표 (`buffered(_:)` 로 정한다)
    private(set) var isBuffered = false

    init(ranked: RankedSearchItem, index: Int, isSelected: Bool, hint: RowHint? = nil, text: LauncherTextPalette, showsShortcutNumber: Bool = true) {
        self.ranked = ranked
        self.index = index
        self.isSelected = isSelected
        self.hint = hint
        self.text = text
        self.showsShortcutNumber = showsShortcutNumber
    }

    var body: some View {
        HStack(spacing: Theme.rowSpacing) {
            Image(nsImage: IconProvider.shared.icon(for: ranked.item, size: Theme.iconSize))
                .resizable()
                .interpolation(.high)
                .frame(width: Theme.iconSize, height: Theme.iconSize)
                .overlay(alignment: .bottomTrailing) { bufferMark }

            VStack(alignment: .leading, spacing: 2) {
                Text(highlightedTitle)
                    .font(Theme.titleFont)
                    .foregroundStyle(text.primary)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    // 수정키 힌트는 평소 부제보다 진하게 (주 글자색)
                    Text(subtitle)
                        .font(Theme.subtitleFont)
                        .foregroundStyle(hint == nil ? text.secondary : text.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .glassTextShadow(text)

            Spacer(minLength: 8)

            if let badge = ranked.item.kind.launcherBadge {
                Text(badge)
                    .font(Theme.badgeFont)
                    .glassText(text.secondary, text)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(text.fill, in: .capsule)
            }

            shortcut
                .frame(width: Theme.shortcutColumnWidth, alignment: .trailing)
        }
        .padding(.horizontal, Theme.rowHorizontalPadding)
        .frame(height: Theme.resultRowHeight)
        .glassEffect(isSelected ? Theme.selectionGlass : .identity, in: .rect(cornerRadius: Theme.rowCornerRadius))
    }

    /// 파일 버퍼 표시를 정한 사본
    func buffered(_ isBuffered: Bool) -> ResultRowView {
        var copy = self
        copy.isBuffered = isBuffered
        return copy
    }

    /// 버퍼에 든 항목의 표시: 아이콘 오른쪽 아래의 위쪽 화살표 (Alfred 버퍼 표시와 같은 뜻, 모양은 시스템 기호)
    @ViewBuilder
    private var bufferMark: some View {
        if isBuffered {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 13, weight: .bold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .offset(x: 3, y: 3)
                .accessibilityLabel("버퍼에 있음")
        }
    }

    /// 수정키 힌트가 있으면 그 문구, 아니면 항목의 부제
    private var subtitle: String? {
        hint?.subtitle ?? ranked.item.subtitle
    }

    @ViewBuilder
    private var shortcut: some View {
        if isSelected {
            Text(hint?.shortcut ?? "↩")
                .font(Theme.shortcutFont)
                .glassText(text.secondary, text)
        } else if showsShortcutNumber, index < 9 {
            Text("⌘\(index + 1)")
                .font(Theme.shortcutFont)
                .glassText(text.tertiary, text)
        }
    }

    /// 제목 + 매칭된 글자 굵게 (MatchResult.ranges 는 Character 오프셋)
    private var highlightedTitle: AttributedString {
        var text = AttributedString(ranked.item.title)
        for range in LauncherViewModel.highlightRanges(for: ranked) {
            let start = text.characters.index(text.startIndex, offsetBy: range.lowerBound)
            let end = text.characters.index(start, offsetBy: range.count)
            text[start..<end].font = Theme.titleMatchFont
        }
        return text
    }
}
