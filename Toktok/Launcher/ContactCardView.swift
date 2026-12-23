import SwiftUI
import ToktokCore

/// ↩ 로 여는 연락처 카드 (SPEC F-07 카드). 위에 이름(과 소속)·사진, 아래에 이메일 → 전화 → 주소 → 생일 → URL → 소셜 묶음,
/// 바닥에 선택 항목에 맞는 안내 줄. 라벨은 옅게, 값은 본문색. 항목 선택·걸러내기·키 처리는 뷰 모델(`ContactCardState`).
/// 높이는 `LauncherViewModel.preferredHeight` 와 같은 Theme 값으로 맞춘다 (헤더·줄·묶음 간격·바닥 줄).
struct ContactCardView: View {
    /// 카드를 연 결과 항목 (사진이 없을 때의 아이콘용)
    let item: SearchItem
    let state: ContactCardState
    let hint: String
    /// 항목 영역의 최대 높이 (넘치면 안에서 스크롤)
    let maxFieldsHeight: CGFloat
    let text: LauncherTextPalette
    /// 항목 줄 클릭 (보이는 목록의 순번)
    let onActivate: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            fieldList
                .frame(height: min(Theme.contactCardFieldsHeight(state), maxFieldsHeight) + Theme.listVerticalPadding)
            footer
        }
    }

    // MARK: - 머리: 이름, 소속, 사진

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.rowSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                Text(state.card.name)
                    .font(Theme.contactCardNameFont)
                    .foregroundStyle(text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let detail = state.card.detail {
                    Text(detail)
                        .font(Theme.contactCardDetailFont)
                        .foregroundStyle(text.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .glassTextShadow(text)
            Spacer(minLength: 8)
            Image(nsImage: IconProvider.shared.icon(for: photoItem, size: Theme.contactCardPhotoSize))
                .resizable()
                .interpolation(.high)
                .frame(width: Theme.contactCardPhotoSize, height: Theme.contactCardPhotoSize)
        }
        .padding(.horizontal, Theme.listHorizontalPadding + Theme.rowHorizontalPadding)
        .frame(height: Theme.contactCardHeaderHeight)
    }

    /// 카드 사진이 있으면 그것, 없으면 결과 항목의 아이콘(썸네일 또는 사람 기호). 연락처 종류라 동그랗게 잘린다.
    private var photoItem: SearchItem {
        SearchItem(id: item.id, title: item.title, kind: .contact, icon: state.card.photo.map { .imageData($0) } ?? item.icon)
    }

    // MARK: - 항목

    private var fieldList: some View {
        let fields = state.visibleFields
        let selection = state.selectedIndex
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if fields.isEmpty {
                        emptyRow
                    }
                    ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                        ContactFieldRow(field: field, isSelected: index == selection, text: text)
                            .equatable()
                            // 종류가 바뀌는 첫 줄 위에 묶음 간격
                            .padding(.top, index > 0 && fields[index - 1].kind != field.kind ? Theme.contactCardGroupSpacing : 0)
                            .id(field.id)
                            .contentShape(.rect(cornerRadius: Theme.rowCornerRadius))
                            .onTapGesture { onActivate(index) }
                    }
                }
                .padding(.vertical, Theme.listVerticalPadding / 2)
                .padding(.horizontal, Theme.listHorizontalPadding)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selection) { _, newIndex in
                guard fields.indices.contains(newIndex) else { return }
                proxy.scrollTo(fields[newIndex].id)
            }
        }
    }

    private var emptyRow: some View {
        Text("맞는 항목이 없습니다")
            .font(Theme.contactCardValueFont)
            .glassText(text.secondary, text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.rowHorizontalPadding)
            .frame(height: Theme.contactCardRowHeight(lines: 1))
    }

    // MARK: - 바닥 안내

    private var footer: some View {
        Text(hint)
            .font(Theme.contactCardFooterFont)
            .glassText(text.tertiary, text)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity)
            .frame(height: Theme.contactCardFooterHeight)
    }
}

/// 카드 항목 한 줄: 오른쪽 정렬 라벨(옅게), 값(본문색, 주소는 여러 줄), 선택 줄에 ↩.
private struct ContactFieldRow: View, Equatable {
    let field: ContactCard.Field
    let isSelected: Bool
    let text: LauncherTextPalette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.rowSpacing) {
            Text(field.label)
                .font(Theme.contactCardLabelFont)
                .glassText(text.secondary, text)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Theme.contactCardLabelWidth, alignment: .trailing)
            Text(field.value)
                .font(Theme.contactCardValueFont)
                .glassText(text.primary, text)
                .lineLimit(field.lineCount)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if isSelected {
                Text("↩")
                    .font(Theme.shortcutFont)
                    .glassText(text.secondary, text)
            }
        }
        .padding(.horizontal, Theme.rowHorizontalPadding)
        .frame(height: Theme.contactCardRowHeight(lines: field.lineCount))
        .glassEffect(isSelected ? Theme.selectionGlass : .identity, in: .rect(cornerRadius: Theme.rowCornerRadius))
    }
}
