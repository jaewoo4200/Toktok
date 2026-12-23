import AppKit
import Charts
import SwiftUI
import ToktokCore

/// 사용 통계 창 (SPEC F-54, Alfred 의 Usage 탭에 대응). 일반 NSWindow + SwiftUI UsageStatisticsView.
/// 단일 인스턴스, 열면 앱을 활성화해 앞으로 가져온다.
@MainActor
final class UsageStatisticsWindowController {
    static let shared = UsageStatisticsWindowController()

    private var window: NSWindow?

    func show() {
        let window = self.window ?? makeWindow()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// 개발용: 열려 있는 통계 창을 PNG 로 저장하고 닫는다
    func writeSnapshotAndClose(to url: URL) -> Bool {
        guard let window, window.isVisible else { return false }
        let ok = WindowSnapshot.write(window, to: url)
        window.orderOut(nil)
        return ok
    }

    private func makeWindow() -> NSWindow {
        let window = StatisticsWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "톡톡 사용 통계"
        window.isReleasedWhenClosed = false
        // 다른 Space 에서 열어도 지금 보고 있는 Space 로 데려온다.
        window.collectionBehavior.insert(.moveToActiveSpace)
        let hostingView = NSHostingView(rootView: UsageStatisticsView(statistics: UsageStatistics.shared))
        // 창 크기는 고정(640×560). SwiftUI 내용 크기로 창이 늘어나지 않게 한다.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.center()
        self.window = window
        return window
    }
}

/// 메뉴 막대 상주 앱이라 주 메뉴의 "닫기"가 없으므로 ⌘W 를 창이 직접 처리한다.
private final class StatisticsWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 그래프·표에서 카테고리마다 고정으로 쓰는 색. 다크/라이트 모두 보이도록 시스템 색만 쓴다.
extension UsageCategory {
    var chartColor: Color {
        switch self {
        case .panelDoubleTap: return .blue
        case .panelMenu: return .cyan
        case .panelHook: return .gray
        case .panelClipboardHotkey: return .yellow
        case .panelLauncherHotkey: return .red
        case .panelSnippetHotkey: return .pink.opacity(0.6)
        case .panelWorkflow: return .indigo
        case .panelUniversalActionsHotkey: return .orange.opacity(0.6)
        case .search: return .purple
        case .openApp: return .green
        case .openFile: return .orange
        case .contact: return .pink
        case .webSearch: return .teal
        case .command: return .indigo
        case .clipboard: return .mint
        case .other: return .brown
        }
    }
}

/// 사용 통계 화면: 요약, 최근 28일 일별 적층 막대 그래프, 종류별 합계, 통계 복사·초기화.
struct UsageStatisticsView: View {
    let statistics: UsageStatistics

    @State private var didCopy = false

    var body: some View {
        // ledger 를 body 에서 읽어야 기록이 늘 때 이 뷰가 다시 그려진다 (Observation 추적).
        let ledger = statistics.ledger
        // 창을 열어 둔 채 자정을 넘겨도 "오늘"과 일수가 맞도록 1분마다 다시 그린다.
        TimelineView(.everyMinute) { context in
            let now = context.date
            let summary = ledger.summary(now: now)
            let ranked = ledger.rankedTotals()
            Form {
                Section {
                    StatisticsHeader(summary: summary)
                }

                Section("최근 \(UsageStatisticsLedger.recentDays)일") {
                    DailyUsageChart(series: ledger.dailySeries(days: UsageStatisticsLedger.recentDays, endingOn: now))
                        .padding(.vertical, 4)
                }

                Section("종류별 합계") {
                    if ranked.isEmpty {
                        Text("기록이 없습니다")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(ranked) { total in
                            CategoryTotalRow(total: total, grandTotal: summary.totalCount)
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        // safeAreaBar: 목록이 막대 밑으로 스크롤될 때 가장자리 효과(흐림)가 들어가 글자가 겹쳐 보이지 않는다 (safeAreaInset 은 효과 없음)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            actionBar(isEmpty: ledger.totalCount == 0)
        }
    }

    private func actionBar(isEmpty: Bool) -> some View {
        HStack(spacing: 10) {
            Text("최근 \(UsageStatistics.retentionDays)일의 기록을 보관합니다")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer(minLength: 12)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: copyReport) {
                        Label(didCopy ? "복사됨" : "통계 복사", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                    }
                    .help("요약·종류별 합계·최근 28일 일별 합계를 텍스트로 복사합니다")
                    Button("초기화…", role: .destructive, action: confirmReset)
                        .disabled(isEmpty)
                }
                .buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func copyReport() {
        Pasteboard.copy(statistics.ledger.report(now: Date()))
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            didCopy = false
        }
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "사용 통계를 초기화할까요?"
        alert.informativeText = "지금까지 쌓인 사용 기록이 모두 지워집니다. 되돌릴 수 없습니다."
        let resetButton = alert.addButton(withTitle: "초기화")
        resetButton.hasDestructiveAction = true
        let cancelButton = alert.addButton(withTitle: "취소")
        cancelButton.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        statistics.reset()
    }
}

/// 창 맨 위: 표식과 요약 줄
private struct StatisticsHeader: View {
    let summary: UsageStatisticsLedger.Summary

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(.tint)
                .frame(width: 46, height: 46)
                .glassEffect(.regular.tint(.accentColor.opacity(0.25)), in: .circle)
            VStack(alignment: .leading, spacing: 2) {
                Text("사용 통계")
                    .font(.title2.weight(.semibold))
                Text(summary.firstDay == nil ? "아직 기록이 없습니다. 톡톡을 쓰면 여기에 쌓입니다." : summary.text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }
}

/// 최근 N일 일별 적층 막대. x = 날짜(하루 단위), y = 횟수, 색 = 종류. 0 인 종류는 범례에서 뺀다.
private struct DailyUsageChart: View {
    let series: [UsageStatisticsLedger.DailyCount]

    private struct Point: Identifiable {
        var id: String { "\(day)|\(category.rawValue)" }
        let day: String
        let date: Date
        let category: UsageCategory
        let count: Int
    }

    var body: some View {
        let points = Self.points(from: series)
        let shown = UsageCategory.allCases.filter { category in points.contains { $0.category == category } }
        // 기록이 하나도 없으면 범례를 숨기고, 빈 도메인을 넘기지 않도록 아무 카테고리 하나를 둔다.
        let domain = shown.isEmpty ? [UsageCategory.other] : shown
        Chart(points) { point in
            BarMark(
                x: .value("날짜", point.date, unit: .day),
                y: .value("횟수", point.count)
            )
            .foregroundStyle(by: .value("종류", point.category.displayName))
        }
        .chartForegroundStyleScale(domain: domain.map(\.displayName), range: domain.map(\.chartColor))
        // 기록 없는 날도 x축에 자리를 잡도록 기간 전체를 도메인으로 고정한다.
        .chartXScale(domain: xDomain)
        .chartXAxis {
            AxisMarks(values: tickDates) { _ in
                AxisGridLine()
                AxisTick()
                AxisValueLabel(format: .dateTime.month(.defaultDigits).day())
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading)
        }
        .chartLegend(shown.isEmpty ? .hidden : .automatic)
        .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
        .overlay {
            if points.isEmpty {
                Text("이 기간에는 기록이 없습니다")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: 220)
    }

    /// 0 이 아닌 (날, 종류) 만 점으로. 쌓는 순서는 `UsageCategory.allCases` 순서.
    private static func points(from series: [UsageStatisticsLedger.DailyCount]) -> [Point] {
        series.flatMap { day in
            UsageCategory.allCases.compactMap { category in
                guard let count = day.counts[category], count > 0 else { return nil }
                return Point(day: day.day, date: day.date, category: category, count: count)
            }
        }
    }

    /// 첫날 0시 ~ 마지막 날 다음 날 0시 (막대 하나가 하루 폭을 차지한다)
    private var xDomain: ClosedRange<Date> {
        guard let first = series.first?.date, let last = series.last?.date else {
            let now = Date()
            return now...now.addingTimeInterval(24 * 3600)
        }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: last) ?? last.addingTimeInterval(24 * 3600)
        return first...max(first, end)
    }

    /// 오늘부터 7일 간격으로 거꾸로 센 날들. 그날 정오에 두어 눈금 글자가 막대 가운데 오게 한다.
    private var tickDates: [Date] {
        stride(from: series.count - 1, through: 0, by: -7)
            .reversed()
            .map { series[$0].date.addingTimeInterval(12 * 3600) }
    }
}

/// 종류별 합계 한 줄: 색 점, 표시 이름, 횟수, 비율
private struct CategoryTotalRow: View {
    let total: UsageStatisticsLedger.CategoryTotal
    let grandTotal: Int

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(total.category.chartColor)
                .frame(width: 9, height: 9)
            Text(total.category.displayName)
            Spacer(minLength: 12)
            Text("\(total.count.formatted())회")
                .monospacedDigit()
            Text(percentText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 56, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var percentText: String {
        guard grandTotal > 0 else { return "—" }
        return String(format: "%.1f%%", Double(total.count) / Double(grandTotal) * 100)
    }
}
