import SwiftUI
import ToktokCore

/// 런처 패널의 SwiftUI 루트. 검색창, 오류 문구, 결과 목록(또는 액션 목록, 연락처 카드)이 한 장의 유리 판 위에 놓인다.
/// 패널 높이는 컨트롤러가 `LauncherViewModel.preferredHeight` 로 맞추고(보이는 줄 수까지), 이 뷰는 위에서부터 채운다.
/// 그보다 많은 결과는 목록 안에서 스크롤한다: 키보드 선택이 보이는 범위를 벗어나면 따라가고, 휠·트랙패드 스크롤도 된다.
/// 유리 스타일·색조·어둡기·글자 대비는 설정(`PanelGlassAppearance`)을 따른다. 글자·기호는 모두 `LauncherTextPalette` 스타일(고정색 또는 적응형)로 그린다.
struct LauncherView: View {
    let model: LauncherViewModel
    let searchField: LauncherTextField
    /// 명령을 처리했으면 true (텍스트 필드 기본 동작을 막는다)
    let onCommand: (LauncherCommand) -> Bool

    @Environment(\.colorScheme) private var systemColorScheme

    var body: some View {
        let appearance = PanelGlassAppearance(settings: model.settings, systemScheme: systemColorScheme)
        let text = appearance.text
        let shape = RoundedRectangle(cornerRadius: Theme.panelCornerRadius, style: .continuous)
        GlassEffectContainer {
            VStack(spacing: 0) {
                searchBar(text)
                if let message = model.errorMessage {
                    banner(message, isError: true, text)
                } else if let message = model.noticeMessage {
                    banner(message, isError: false, text)
                }
                content(text)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // 유리와 내용 사이의 어둡기 층 (글자 반대색). 유리 판과 같은 모양으로 자른다.
            .background(appearance.dimmingColor, in: shape)
            .glassEffect(appearance.glass, in: shape)
        }
        .environment(\.colorScheme, appearance.colorScheme)
        .ignoresSafeArea()
    }

    // MARK: - 검색창

    private func searchBar(_ text: LauncherTextPalette) -> some View {
        let isCard = model.mode.isContactCard
        return HStack(spacing: Theme.searchBarSpacing) {
            Image(systemName: isCard ? "person.text.rectangle" : model.isFileMode ? "doc.text.magnifyingglass" : model.isBrowsing ? "folder" : "magnifyingglass")
                .font(Theme.searchIconFont)
                .glassText(text.secondary, text)
            if isCard || model.isFileMode || model.isBrowsing {
                // 모드 표시: 파일 검색 모드, 파일 탐색(/·~), 연락처 카드 (카드에서 치는 글자는 검색어가 아니라 항목 걸러내기)
                Text(isCard ? "연락처" : model.isFileMode ? "파일" : "탐색")
                    .font(Theme.badgeFont)
                    .glassText(text.secondary, text)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(text.fill, in: .capsule)
            }
            SearchFieldView(
                field: searchField,
                text: model.fieldText,
                placeholder: model.fieldPlaceholder,
                palette: text,
                onTextChange: { model.fieldTextChanged($0) },
                onCommand: onCommand
            )
            if !model.fileBuffer.isEmpty {
                // 파일 버퍼에 든 항목 수 (⌥→ 로 함께 액션)
                Label("\(model.fileBuffer.count)", systemImage: "arrow.up.doc")
                    .font(Theme.badgeFont)
                    .glassText(text.secondary, text)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(text.fill, in: .capsule)
                    .help("파일 버퍼: ⌥→ 액션, ⌥← 마지막 빼기, ⌥⌫ 비우기")
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("파일 버퍼 \(model.fileBuffer.count)개")
                    .accessibilityHint("⌥→ 로 버퍼 전체에 액션")
            }
            if model.isSearching {
                ProgressView()
                    .controlSize(.small)
                    .opacity(0.6)
            }
        }
        .padding(.horizontal, Theme.searchBarHorizontalPadding)
        .frame(height: Theme.searchBarHeight)
    }

    /// 검색창 아래 한 줄: 오류(빨강, 경고 기호) 또는 안내("복사됨", 보조 글자색, 체크 기호)
    private func banner(_ message: String, isError: Bool, _ text: LauncherTextPalette) -> some View {
        Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(Theme.errorFont)
            .glassText(isError ? AnyShapeStyle(.red) : text.secondary, text)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, Theme.searchBarHorizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: Theme.errorBannerHeight, alignment: .top)
    }

    // MARK: - 목록

    @ViewBuilder
    private func content(_ text: LauncherTextPalette) -> some View {
        switch model.mode {
        case .results:
            if !model.results.isEmpty {
                divider(text)
                resultList(text)
            } else if model.showsFileModeHint {
                divider(text)
                fileModeHintRow(text)
            }
        case .actions(let item, let list, let selected):
            divider(text)
            ActionListView(
                item: item, actions: list, selectedIndex: selected, showsPreview: model.showsActionPreview,
                unavailableReasons: model.actionUnavailableReasons, dismissLabel: model.actionListDismissLabel, text: text
            ) { index in
                _ = onCommand(.activateAction(index))
            }
        case .contactCard(let item, let state):
            divider(text)
            ContactCardView(
                item: item.item,
                state: state,
                hint: model.contactCardHint ?? "",
                maxFieldsHeight: model.contactCardMaxFieldsHeight,
                text: text
            ) { index in
                _ = onCommand(.activateRow(index))
            }
        }
    }

    /// 파일 검색 모드에 막 들어갔을 때의 안내 줄 (`find `·`tags ` 는 문구가 다르다, `LauncherViewModel.fileModeHint`). 아이콘은 시스템 Finder 아이콘.
    private func fileModeHintRow(_ text: LauncherTextPalette) -> some View {
        let hint = model.fileModeHint
        let finder = SearchItem(
            id: "hint:files", title: "Finder", kind: .application,
            path: Self.finderPath, icon: .fileAtPath(Self.finderPath)
        )
        return HStack(spacing: Theme.rowSpacing) {
            Image(nsImage: IconProvider.shared.icon(for: finder, size: Theme.iconSize))
                .resizable()
                .interpolation(.high)
                .frame(width: Theme.iconSize, height: Theme.iconSize)
            VStack(alignment: .leading, spacing: 2) {
                Text(hint.title)
                    .font(Theme.titleFont)
                    .foregroundStyle(text.primary)
                Text(hint.subtitle)
                    .font(Theme.subtitleFont)
                    .foregroundStyle(text.secondary)
                    .lineLimit(1)
            }
            .glassTextShadow(text)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, Theme.rowHorizontalPadding)
        .frame(height: Theme.resultRowHeight)
        .padding(.vertical, Theme.listVerticalPadding / 2)
        .padding(.horizontal, Theme.listHorizontalPadding)
    }

    private static let finderPath = "/System/Library/CoreServices/Finder.app"

    private func divider(_ text: LauncherTextPalette) -> some View {
        Rectangle()
            .fill(text.separator)
            .frame(height: Theme.dividerThickness)
            .padding(.horizontal, Theme.listHorizontalPadding + Theme.rowHorizontalPadding)
    }

    /// 결과 목록. 줄은 필요할 때 만들고(LazyVStack), 선택이 바뀌면 그 줄이 보이도록 최소한으로 스크롤한다.
    /// 새 결과 목록이 오고 선택이 맨 위면 스크롤도 맨 위로 되돌린다 (휠로 내려 둔 채 다음 글자를 쳐도 위부터 보이게).
    private func resultList(_ text: LauncherTextPalette) -> some View {
        let results = model.results
        let selection = model.selectedIndex
        let hint = model.selectedRowHint
        let buffer = model.fileBuffer
        let showsShortcutNumbers = model.settings.showsRowShortcuts
        let headerCount = model.leadingHeaderCount
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, ranked in
                        // ⌘N 번호는 맨 위 안내 줄(클립보드 뷰어의 '모든 스니펫')을 빼고 센다 (LauncherCommand.activateShortcut 과 같게)
                        ResultRowView(ranked: ranked, index: index - headerCount, isSelected: index == selection, hint: index == selection ? hint : nil, text: text,
                                      showsShortcutNumber: showsShortcutNumbers && index >= headerCount)
                            .buffered(buffer.contains(path: ranked.item.path))
                            .equatable()
                            .id(ranked.id)
                            .contentShape(.rect(cornerRadius: Theme.rowCornerRadius))
                            .onTapGesture { _ = onCommand(.activateRow(index)) }
                    }
                }
                .padding(.vertical, Theme.listVerticalPadding / 2)
                .padding(.horizontal, Theme.listHorizontalPadding)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selection) { _, newIndex in
                guard results.indices.contains(newIndex) else { return }
                proxy.scrollTo(results[newIndex].id)
            }
            .onChange(of: results.first?.id) { _, firstID in
                guard selection == 0, let firstID else { return }
                proxy.scrollTo(firstID, anchor: .top)
            }
        }
    }
}
