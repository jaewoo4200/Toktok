import Foundation

/// 원문에서 자리 표시자를 찾아 값을 만든다. `snippetChain` 은 지금 펼치는 중인 `{snippet:…}` 키워드(소문자)들로,
/// 깊이 제한과 순환 판정에 쓴다. 맨 바깥 원문은 빈 사슬에서 시작한다.
/// `budget` 은 평가 하나(맨 바깥 원문과 그 안에서 펼친 모든 스니펫)가 같이 쓰는 `{snippet:}` 펼침 횟수다 (`maxSnippetExpansions`).
struct SnippetPlaceholderEvaluator {
    let context: SnippetPlaceholderContext
    let snippetChain: [String]
    let budget: SnippetExpansionBudget

    init(
        context: SnippetPlaceholderContext,
        snippetChain: [String],
        budget: SnippetExpansionBudget = SnippetExpansionBudget(limit: SnippetPlaceholders.maxSnippetExpansions)
    ) {
        self.context = context
        self.snippetChain = snippetChain
        self.budget = budget
    }

    /// 원문의 바꿀 자리들 (앞에서 뒤, 겹치지 않음). `{cursor}` 는 모두 isCursor true 로 돌려준다.
    func replacements(in template: String) -> [SnippetPlaceholderReplacement] {
        SnippetPlaceholderScanner.placeholders(in: template).compactMap { placeholder in
            value(of: placeholder.syntax).map {
                SnippetPlaceholderReplacement(range: placeholder.range, replacement: $0, isCursor: placeholder.syntax.kind == .cursor)
            }
        }
    }

    /// 자리 표시자의 값. 만들 수 없으면(없는 스니펫, 깊이 초과, 순환, 펼침 횟수 초과, 날짜 계산 실패) nil — 원문 그대로 둔다.
    private func value(of syntax: SnippetPlaceholderSyntax) -> String? {
        guard let raw = rawValue(of: syntax.kind) else { return nil }
        return syntax.modifiers.reduce(raw) { text, modifier in modifier.apply(to: text) }
    }

    private func rawValue(of kind: SnippetPlaceholderSyntax.Kind) -> String? {
        switch kind {
        case .cursor: ""
        case let .date(dateKind, offsets, format): dateText(dateKind, offsets: offsets, format: format)
        case let .clipboard(index): context.clipboard(index) ?? ""
        case let .random(choice): randomText(choice)
        case let .snippet(keyword): snippetText(keyword)
        }
    }

    // MARK: - 날짜

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = context.timeZone
        return calendar
    }

    /// 연산 항을 적힌 순서대로 하나씩 더한 뒤 형식에 맞춘다 (월말은 Calendar 가 그 달 마지막 날로 맞추고, DST 는 시간대 규칙을 따른다)
    private func dateText(_ kind: SnippetDateKind, offsets: [SnippetDateOffset], format: SnippetDateFormat?) -> String? {
        let calendar = gregorian
        let shifted = offsets.reduce(Optional(context.date)) { date, offset in
            date.flatMap { calendar.date(byAdding: offset.component, value: offset.amount, to: $0) }
        }
        guard let shifted else { return nil }
        return formatter(for: kind, format: format, calendar: calendar).string(from: shifted)
    }

    private func formatter(for kind: SnippetDateKind, format: SnippetDateFormat?, calendar: Calendar) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = kind.isISO ? Locale(identifier: "en_US_POSIX") : context.locale
        formatter.calendar = calendar
        formatter.timeZone = context.timeZone
        switch format {
        case nil:
            formatter.dateFormat = kind.defaultPattern
        case let .pattern(pattern):
            formatter.dateFormat = pattern
        case let .style(style):
            formatter.dateStyle = kind.showsDate ? style.formatterStyle : .none
            formatter.timeStyle = kind.showsTime ? style.formatterStyle : .none
        }
        return formatter
    }

    // MARK: - 난수

    private func randomText(_ choice: SnippetRandomChoice) -> String {
        switch choice {
        case .uuid:
            return context.uuid().uuidString
        case let .integer(range):
            // 개수가 Int 안에 든다는 것은 문법 단계에서 확인했다
            return String(range.lowerBound + pick(count: range.upperBound - range.lowerBound + 1))
        case let .item(items):
            return items[pick(count: items.count)]
        }
    }

    /// 주입된 난수를 0..<count 로 자른다 (잘못된 주입에도 범위를 벗어나지 않게)
    private func pick(count: Int) -> Int {
        min(max(context.randomIndex(count), 0), count - 1)
    }

    // MARK: - 다른 스니펫

    /// 다른 스니펫의 원문을 같은 맥락으로 치환한 글. 그 안의 `{cursor}` 는 지운다 (캐럿은 바깥 원문의 `{cursor}` 만 정한다).
    /// 펼칠 수 있을 때만(깊이·순환·있는 스니펫을 통과한 뒤) 예산을 하나 쓴다. 예산이 바닥나면 이 자리는 원문 그대로다.
    private func snippetText(_ keyword: String) -> String? {
        let key = keyword.lowercased()
        guard snippetChain.count < SnippetPlaceholders.maxSnippetDepth,
              !snippetChain.contains(key),
              let source = context.snippet(keyword),
              budget.spend() else { return nil }
        let inner = SnippetPlaceholderEvaluator(context: context, snippetChain: snippetChain + [key], budget: budget)
        return SnippetPlaceholders.applying(inner.replacements(in: source), to: source).text
    }
}

/// 평가 하나가 같이 쓰는 `{snippet:}` 펼침 횟수. 가지가 많은 스니펫(a 가 b 를 여러 번, b 가 c 를 여러 번 …)이
/// 깊이 제한 안에서도 지수적으로 펼쳐지지 않게 한다. 평가 하나는 한 스레드에서 동기로 돌므로 잠그지 않는다.
final class SnippetExpansionBudget {
    private(set) var remaining: Int

    init(limit: Int) {
        remaining = max(0, limit)
    }

    /// 하나를 쓴다. 남은 것이 없으면 false.
    func spend() -> Bool {
        guard remaining > 0 else { return false }
        remaining -= 1
        return true
    }
}

/// 원문에서 문법이 맞는 자리 표시자를 찾는다 (값은 만들지 않는다). 치환과 `highestClipboardIndex` 가 같이 쓴다.
enum SnippetPlaceholderScanner {
    struct Placeholder {
        /// 원문 안의 범위 (중괄호 포함)
        let range: Range<String.Index>
        let syntax: SnippetPlaceholderSyntax
    }

    /// 앞에서 뒤, 겹치지 않음. 짝이 없거나 문법이 틀린 자리는 빠진다.
    static func placeholders(in template: String) -> [Placeholder] {
        var result: [Placeholder] = []
        var index = template.startIndex
        while let open = template[index...].firstIndex(of: "{") {
            let bodyStart = template.index(after: open)
            // 다음 중괄호가 `{` 면 지금 `{` 는 짝이 없다 — 거기서 다시 찾는다 (한 번 훑기로 끝난다)
            guard let brace = template[bodyStart...].firstIndex(where: { $0 == "{" || $0 == "}" }) else { break }
            guard template[brace] == "}" else {
                index = brace
                continue
            }
            let range = open..<template.index(after: brace)
            if let syntax = SnippetPlaceholderParser.parse(template[bodyStart..<brace]) {
                result.append(Placeholder(range: range, syntax: syntax))
            }
            index = range.upperBound
        }
        return result
    }
}

extension SnippetPlaceholders {
    /// 원문과, 원문에서 따라 들어갈 `{snippet:…}` 원문들(깊이 `maxSnippetDepth` 까지)이 쓰는 `{clipboard:N}` 중 가장 큰 N.
    /// `{clipboard}` 는 0. 쓰지 않으면 nil.
    ///
    /// 문법만 본다: 날짜·난수 값을 만들지 않고, 같은 키워드(소문자)의 스니펫은 한 번만 훑는다 (스니펫 수에 비례, 펼침 횟수와 무관).
    /// 앱이 클립보드 기록을 그 번호까지만 미리 읽을 때 쓴다. 실제 치환에서 펼침 횟수 상한(`maxSnippetExpansions`)이나 순환 때문에
    /// 펼치지 않는 스니펫의 번호까지 셀 수는 있다 (기록을 조금 더 읽을 뿐 결과는 같다).
    /// `snippet` 은 `SnippetPlaceholderContext.snippet` 과 같은 조회 (키워드는 적힌 그대로 넘긴다).
    public static func highestClipboardIndex(in template: String, snippet: (String) -> String?) -> Int? {
        var highest: Int?
        var visited: Set<String> = []
        var sources = [template]
        // 깊이 d 의 원문 안 `{snippet:}` 은 d < maxSnippetDepth 일 때만 펼쳐진다 (평가기의 snippetChain.count 와 같다)
        for depth in 0...maxSnippetDepth {
            var next: [String] = []
            for source in sources where source.contains("{") {
                for placeholder in SnippetPlaceholderScanner.placeholders(in: source) {
                    switch placeholder.syntax.kind {
                    case let .clipboard(index):
                        highest = max(highest ?? 0, max(0, index))
                    case let .snippet(keyword) where depth < maxSnippetDepth:
                        guard visited.insert(keyword.lowercased()).inserted, let inner = snippet(keyword) else { continue }
                        next.append(inner)
                    default:
                        continue
                    }
                }
            }
            guard !next.isEmpty else { break }
            sources = next
        }
        return highest
    }
}
