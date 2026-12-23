import Foundation
import ToktokCore

/// F-08 Caffeinate 키워드 (`caf`, `caff`). 인자를 `CaffeinateCommand` 로 해석해 실행 항목을 만든다.
///
/// 계약:
/// - `caf` (인자 없음): [끄기(켜져 있을 때만)], 무기한, 30분, 1시간, 2시간 순. 켜져 있으면 끄기가 맨 위.
/// - `caf 1h`, `caf 30m`, `caf 1h30m`, `caf off`: 해당 명령 항목 하나.
/// - `caf until <앱>` (조건부, `while` 도 같다): 이름이 맞는 실행 중인 앱마다 한 줄 (최대 `conditionLimit`), `caf until` 만 치면 실행 중인 앱 전부.
///   `caf until pid 123` 은 그 pid 한 줄. 맞는 게 없으면 안내 줄 하나.
/// - 해석 불가: 사용법 항목 하나 (실행하면 사용법 오류 문구).
/// - SearchItem.id = "caffeinate:on" / "caffeinate:on:<초>" / "caffeinate:off" / "caffeinate:until:<pid>" / "caffeinate:help". kind .command, payload["caffeinate"].
@MainActor
final class CaffeinateProvider: SearchProvider, KeywordSearchProvider {
    let id = "caffeinate"
    let keywords: Set<String> = ["caf", "caff", "caffeinate"]
    private let controller: CaffeinateController

    init(controller: CaffeinateController = .shared) {
        self.controller = controller
    }

    func warmUp() async {}

    func minimumQueryLength(for mode: QueryMode) -> Int { 0 }

    /// 조건부 모드에서 보일 앱 줄의 최대 수
    static let conditionLimit = 8

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        guard let keyword = query.keyword, keywords.contains(keyword) else { return [] }
        if let name = CaffeinateCommand.conditionQuery(query.text) {
            return conditionItems(for: name, limit: min(limit, Self.conditionLimit))
        }
        if query.text.isEmpty {
            var items: [SearchItem] = []
            if controller.isActive { items.append(item(for: .off)) }
            items += [CaffeinateCommand.indefinite, .timed(1800), .timed(3600), .timed(7200)].map(item(for:))
            return items
        }
        guard let command = CaffeinateCommand.parse(query.text) else { return [helpItem(for: query.text)] }
        return [item(for: command)]
    }

    private func item(for command: CaffeinateCommand) -> SearchItem {
        let status = "지금: \(controller.statusText)"
        switch command {
        case .indefinite:
            return SearchItem(
                id: "caffeinate:on",
                title: "잠자기 방지 켜기 (무기한)",
                subtitle: controller.isActive ? status : "끌 때까지 Mac 이 잠들지 않습니다",
                kind: .command,
                icon: .systemSymbol("cup.and.saucer.fill"),
                payload: [CaffeinatePayload.command: CaffeinatePayload.indefinite],
                kindPriority: 100
            )
        case .timed(let seconds):
            return SearchItem(
                id: "caffeinate:on:\(Int(seconds))",
                title: "잠자기 방지 \(DurationFormatter.korean(seconds)) 동안",
                subtitle: controller.isActive ? status : "시간이 지나면 자동으로 꺼집니다",
                kind: .command,
                icon: .systemSymbol("cup.and.saucer.fill"),
                payload: [CaffeinatePayload.command: CaffeinatePayload.timed(seconds)],
                kindPriority: 100
            )
        case .untilProcess(let target):
            return SearchItem(
                id: "caffeinate:until:\(target.displayName)",
                title: "잠자기 방지: \(target.displayName) 종료까지",
                subtitle: controller.isActive ? status : "그 프로세스가 끝나면 자동으로 꺼집니다",
                kind: .command,
                icon: .systemSymbol("cup.and.saucer.fill"),
                payload: [CaffeinatePayload.command: CaffeinatePayload.until(target)],
                kindPriority: 100
            )
        case .off:
            return SearchItem(
                id: "caffeinate:off",
                title: "잠자기 방지 끄기",
                subtitle: controller.isActive ? status : "지금은 꺼져 있습니다",
                kind: .command,
                icon: .systemSymbol("moon.zzz"),
                payload: [CaffeinatePayload.command: CaffeinatePayload.off],
                kindPriority: 100
            )
        }
    }

    /// `caf until …`: pid 면 그 프로세스 한 줄, 아니면 이름이 맞는 실행 중인 앱들 (`CaffeinateAppMatcher`)
    private func conditionItems(for name: String, limit: Int) -> [SearchItem] {
        let watcher = controller.processWatcher
        if case .pid(let pid)? = CaffeinateProcessTarget.parse(name) {
            guard let process = watcher.resolve(.pid(pid)) else {
                return [conditionHint("pid \(pid) 프로세스가 실행 중이 아닙니다")]
            }
            return [conditionItem(process)]
        }
        let apps = CaffeinateAppMatcher.matches(name, in: watcher.runningApps()).prefix(max(limit, 1))
        guard !apps.isEmpty else {
            return [conditionHint(name.isEmpty ? "실행 중인 앱이 없습니다" : "실행 중인 앱에서 “\(name)” 을(를) 찾지 못했습니다")]
        }
        return apps.map { conditionItem(CaffeinateCondition(pid: $0.pid, name: $0.name)) }
    }

    private func conditionItem(_ process: CaffeinateCondition) -> SearchItem {
        let waiting = controller.condition == process
        return SearchItem(
            id: "caffeinate:until:\(process.pid)",
            title: "잠자기 방지: \(process.name) 종료까지",
            subtitle: waiting ? "지금 이 프로세스를 기다리는 중 · ↩ 다시 켜기" : "pid \(process.pid) · 끝나면 자동으로 꺼집니다",
            kind: .command,
            icon: .systemSymbol("hourglass"),
            payload: [CaffeinatePayload.command: CaffeinatePayload.until(.pid(process.pid))],
            kindPriority: 100
        )
    }

    private func conditionHint(_ text: String) -> SearchItem {
        SearchItem(
            id: "caffeinate:help",
            title: "caf until <앱 이름 | pid 번호>",
            subtitle: text,
            kind: .command,
            icon: .systemSymbol("questionmark.circle"),
            payload: [CaffeinatePayload.command: CaffeinatePayload.help],
            kindPriority: 100
        )
    }

    private func helpItem(for text: String) -> SearchItem {
        SearchItem(
            id: "caffeinate:help",
            title: "caf [시간 | off | until 앱]",
            subtitle: "“\(text)” 을(를) 이해하지 못했습니다 · 예: caf 1h, caf 30m, caf off, caf until Xcode, caf until pid 123",
            kind: .command,
            icon: .systemSymbol("questionmark.circle"),
            payload: [CaffeinatePayload.command: CaffeinatePayload.help],
            kindPriority: 100
        )
    }
}
