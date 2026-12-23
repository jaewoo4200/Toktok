import Foundation

// 스니펫 전역 자동 확장의 순수 판단부. 아무 앱에서나 "접두 문자 + 키워드"(예: ";addr")를 치면 그 자리에 스니펫 내용이 들어가는 기능의
// 입력 버퍼와 키워드 매칭이다. 키 입력은 앱 계층(SnippetExpansionMonitor)이 `TypingKeystroke` 로 바꿔 넘기고, 백스페이스·⌘V 합성과
// 클립보드 처리도 앱 계층이 맡는다. 버퍼는 메모리에만 있고 어디에도 기록하지 않는다.

/// 전역 키 입력 한 번을 자동 확장이 알아들을 만큼만 추린 것
public enum TypingKeystroke: Sendable, Equatable {
    /// 글자 입력 (키보드 배열과 입력 소스를 거친 문자열)
    case characters(String)
    /// 백스페이스: 버퍼의 마지막 글자를 지운다
    case deleteBackward
    /// 이어서 친 것이 아니다 (화살표·↩·Tab·Esc·수정키 조합·클릭·앱 전환): 버퍼를 비운다
    case interruption
}

/// 최근 입력 글자를 뒤에서부터 `capacity` 개까지만 들고 있는 버퍼
public struct TypingBuffer: Sendable, Equatable {
    public private(set) var text: String
    public let capacity: Int

    public init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
        text = ""
    }

    public var isEmpty: Bool { text.isEmpty }

    /// 뒤에 붙이고, 넘치면 앞을 잘라낸다
    public mutating func append(_ characters: String) {
        guard !characters.isEmpty else { return }
        text += characters
        if text.count > capacity {
            text = String(text.suffix(capacity))
        }
    }

    /// 마지막 글자 하나를 지운다 (비어 있으면 아무 일도 없다)
    public mutating func deleteBackward() {
        guard !text.isEmpty else { return }
        text.removeLast()
    }

    public mutating func clear() {
        text = ""
    }
}

/// 자동 확장 대상 하나: 스니펫 ID, 키워드, 키워드 앞뒤에 붙는 글자(affix).
///
/// 비교 문자열 = (`prefix` ?? 엔진의 전역 접두 문자) + 키워드(앞뒤 공백을 뺀 값) + `suffix`.
/// - `prefix` 가 nil 이면 설정의 전역 접두 문자를 쓴다 (모음 affix 가 없는 스니펫). "" 이면 접두 문자 없이 비교한다 (접미만 있는 모음).
/// - `prefix`·`suffix` 는 받은 그대로 비교한다. 모음에서 만들 때는 `SnippetTrigger.make(snippet:collection:)` 가 앞뒤 공백을 다듬는다.
public struct SnippetTrigger: Sendable, Equatable, Hashable {
    public var snippetID: String
    public var keyword: String
    /// 이 트리거만의 접두 글자. nil = 엔진의 전역 접두 문자
    public var prefix: String?
    /// 키워드 뒤에 붙는 글자 (없으면 "")
    public var suffix: String

    public init(snippetID: String, keyword: String, prefix: String? = nil, suffix: String = "") {
        self.snippetID = snippetID
        self.keyword = keyword
        self.prefix = prefix
        self.suffix = suffix
    }

    /// 비교에 쓰는 키워드 (앞뒤 공백 제거). 비어 있으면 대상이 아니다.
    public var trimmedKeyword: String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 키워드 앞에 올 글자: 자기 접두 글자, 없으면 전역 접두 문자 (문장 중간 확장 판정의 '앞쪽 접두')
    public func leadingText(globalPrefix: String) -> String {
        prefix ?? globalPrefix
    }

    /// 버퍼 끝과 비교할 문자열. 키워드가 비면 nil (대상이 아니다).
    public func comparisonText(globalPrefix: String) -> String? {
        let keyword = trimmedKeyword
        guard !keyword.isEmpty else { return nil }
        return leadingText(globalPrefix: globalPrefix) + keyword + suffix
    }
}

/// 키워드가 완성된 순간의 결과
public struct SnippetTriggerMatch: Sendable, Equatable {
    public var snippetID: String
    /// 버퍼 끝에서 일치한 문자열 (접두 문자 + 키워드 + 접미 글자)
    public var typedText: String
    /// 일치를 보류하는 동안(더 긴 키워드의 앞부분이라서) 이어 친 글자들. 확장할 때 함께 지우고 스니펫 뒤에 다시 붙인다.
    /// 보류 없이 바로 확정된 일치는 빈 문자열.
    public var trailingText: String

    public init(snippetID: String, typedText: String, trailingText: String = "") {
        self.snippetID = snippetID
        self.typedText = typedText
        self.trailingText = trailingText
    }

    /// 백스페이스로 지울 글자 수: 키워드 부분 + 보류 뒤에 친 글자
    public var typedLength: Int { typedText.count + trailingText.count }
}

/// 문장 중간 확장 모드: 비교 문자열(접두 문자 + 키워드) 바로 앞 글자를 보고 확장할지 정한다.
/// Alfred 의 고급 설정 "expand mid-string" 대응 (공개 도움말은 뜻만 적고 기본값을 적지 않는다). 톡톡 기본은 `.automatic`.
public enum SnippetMidStringMode: String, Sendable, CaseIterable {
    /// 앞쪽 접두 문자가 비었으면 낱말 시작에서만, 있으면 경계 조건 없음 (접두 문자 자체가 경계)
    case automatic
    /// 경계 조건 없음: 낱말 중간에서도 확장한다 (접두 문자 없이 "myaddr" 의 "addr" 도 터진다)
    case always
    /// 접두 문자가 있어도 낱말 시작에서만: 비교 문자열 앞 글자가 버퍼의 시작이거나 글자·숫자가 아니어야 한다 ("x;addr" 은 안 터진다)
    case wordStart

    /// 앞쪽 접두 문자(`leadingText`)가 이 값일 때 낱말 시작 조건이 필요한지
    public func requiresWordStart(leadingText: String) -> Bool {
        switch self {
        case .automatic: leadingText.isEmpty
        case .always: false
        case .wordStart: true
        }
    }
}

/// 버퍼 ↔ 키워드 매칭. 순수 함수.
///
/// 규칙:
/// 1. 비교 문자열 = 접두 문자 + 키워드 + 접미 글자 (`SnippetTrigger.comparisonText`). 접두 문자는 트리거 자신의 것(모음 affix), 없으면 전역 접두 문자.
///    키워드는 앞뒤 공백을 뺀 값, 빈 키워드는 대상이 아니다. 대소문자를 구별한다 (`;Addr` 과 `;addr` 은 다르다).
/// 2. 버퍼가 비교 문자열로 끝나면 일치. 같은 순간 여러 개가 맞으면 가장 긴 것 (같은 길이면 먼저 온 것).
///    글자마다 판정하므로 다른 트리거의 앞부분인 트리거(`sig` 와 `sig2`)는 엔진이 보류한다 (`SnippetExpansionEngine` 참고).
/// 3. 문장 중간 확장은 `SnippetMidStringMode` 를 따른다. 기본 `.automatic`: 그 트리거의 접두 문자가 비어 있으면 비교 문자열 앞이 버퍼의 시작이거나
///    글자·숫자가 아닌 문자여야 한다 ("myaddr" 안의 "addr" 로는 터지지 않게). 접두 문자가 있으면 경계 조건이 없다 (접두 문자 자체가 경계다).
/// 4. 자동 확장은 공백 없는 ASCII 키워드·affix 만 쓴다 (`isAutoExpandable`). 한글 등 입력기 조합 글자는 전역 키 입력과 화면 글자가 1:1 이 아니어서
///    지울 글자 수를 맞출 수 없다. 걸러내는 것은 앱 계층이 트리거를 만들 때 한다 (런처 검색 키워드로는 그대로 쓴다).
public enum SnippetTriggerMatcher {
    /// 설정 칸의 접두 문자 원문 → 비교에 쓸 값 (공백·줄바꿈 제거). 비어 있으면 "" (규칙 3).
    public static func normalizedPrefix(_ raw: String) -> String {
        raw.filter { !$0.isWhitespace }
    }

    /// 자동 확장에 쓸 수 있는 키워드인지 (규칙 4): 앞뒤 공백을 뺀 값이 비어 있지 않고, 모든 글자가 공백·제어 문자가 아닌 ASCII (U+0021…U+007E).
    public static func isAutoExpandable(keyword: String) -> Bool {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return isPrintableASCII(trimmed)
    }

    /// affix 를 포함한 트리거 전체가 자동 확장에 쓸 수 있는지 (규칙 4): 키워드가 `isAutoExpandable(keyword:)` 이고,
    /// 트리거 자신의 접두·접미 글자도 공백·제어 문자가 아닌 ASCII (비어 있어도 된다).
    /// `prefix` 가 nil 인 트리거의 전역 접두 문자는 보지 않는다 (예전처럼 설정 칸이 책임진다).
    public static func isAutoExpandable(trigger: SnippetTrigger) -> Bool {
        isAutoExpandable(keyword: trigger.keyword) && isPrintableASCII((trigger.prefix ?? "") + trigger.suffix)
    }

    /// 모든 글자가 공백·제어 문자가 아닌 ASCII (U+0021…U+007E) 인지. 빈 문자열은 true.
    static func isPrintableASCII(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }

    /// `typed` 로 시작하는 더 긴 비교 문자열(접두 문자 + 키워드 + 접미 글자)이 있는지. 있으면 엔진은 `typed` 의 일치를 바로 확정하지 않는다.
    public static func hasLongerTrigger(startingWith typed: String, triggers: [SnippetTrigger], prefix: String) -> Bool {
        guard !typed.isEmpty else { return false }
        return triggers.contains { trigger in
            guard let candidate = trigger.comparisonText(globalPrefix: prefix) else { return false }
            return candidate.count > typed.count && candidate.hasPrefix(typed)
        }
    }

    public static func match(
        buffer: String,
        triggers: [SnippetTrigger],
        prefix: String,
        midStringMode: SnippetMidStringMode = .automatic
    ) -> SnippetTriggerMatch? {
        guard !buffer.isEmpty else { return nil }
        var best: SnippetTriggerMatch?
        for trigger in triggers {
            guard let typed = trigger.comparisonText(globalPrefix: prefix), buffer.hasSuffix(typed) else { continue }
            if midStringMode.requiresWordStart(leadingText: trigger.leadingText(globalPrefix: prefix)),
               !isAtWordStart(buffer: buffer, typedCount: typed.count) {
                continue
            }
            if let current = best, current.typedText.count >= typed.count { continue }
            best = SnippetTriggerMatch(snippetID: trigger.snippetID, typedText: typed)
        }
        return best
    }

    /// 버퍼 끝의 `typedCount` 글자 바로 앞이 버퍼의 시작이거나 글자·숫자가 아닌 문자인지
    private static func isAtWordStart(buffer: String, typedCount: Int) -> Bool {
        let start = buffer.index(buffer.endIndex, offsetBy: -typedCount)
        guard start > buffer.startIndex else { return true }
        let before = buffer[buffer.index(before: start)]
        return !(before.isLetter || before.isNumber)
    }

    /// 버퍼가 들고 있어야 할 최소 글자 수: 가장 긴 비교 문자열 + 경계 판단용 한 글자
    public static func requiredCapacity(triggers: [SnippetTrigger], prefix: String) -> Int {
        let longest = triggers.compactMap { $0.comparisonText(globalPrefix: prefix)?.count }.max() ?? 0
        return longest + 1
    }
}

/// 버퍼 + 매칭을 묶은 상태 기계. `feed` 에 키 입력을 넣으면 키워드가 완성된 순간 일치를 돌려주고 버퍼를 비운다.
/// 트리거·접두 문자가 바뀌면 버퍼 크기를 다시 맞춘다 (그때 버퍼와 보류 중인 일치는 비워진다). 문장 중간 확장 모드가 바뀌어도 비운다.
///
/// 보류 (다른 트리거의 앞부분인 트리거, 예: `;sig` 와 `;sig2`):
/// - 일치 m 이 나왔는데 m 의 친 글자로 시작하는 더 긴 비교 문자열이 있으면 바로 돌려주지 않고 `pendingMatch` 로 들고 nil 을 돌려준다.
/// - 다음 글자로 더 긴 트리거가 완성되면 그 일치를 돌려준다 (그것도 또 다른 트리거의 앞부분이면 다시 보류한다).
///   아직 더 긴 트리거의 앞부분이면 계속 보류한다.
/// - 그 밖의 글자면 보류한 일치를 확정해 돌려준다. 보류 뒤에 친 글자들은 `trailingText` 에 담긴다 (`;sig␣` → sig, trailingText " ").
/// - ⌫ 와 끊김(`.interruption`)은 보류를 버린다 (확장하지 않는다). 화살표·↩ 등은 이미 대상 앱에 반영돼 지울 범위가 틀어지기 때문이다.
/// - 더 이상 키가 오지 않을 때 확정하는 것(시간 초과)은 앱 계층이 `flushPending()` 으로 한다.
public struct SnippetExpansionEngine: Sendable, Equatable {
    public var triggers: [SnippetTrigger] {
        didSet { resizeIfNeeded() }
    }
    public var prefix: String {
        didSet { resizeIfNeeded() }
    }
    /// 문장 중간 확장 모드. 바뀌면 버퍼와 보류 중인 일치를 비운다.
    public var midStringMode: SnippetMidStringMode {
        didSet {
            guard midStringMode != oldValue else { return }
            reset()
        }
    }
    private var buffer: TypingBuffer
    private let minimumCapacity: Int
    /// 더 긴 트리거를 기다리며 보류 중인 일치 (`trailingText` 는 보류 뒤에 친 글자). 로그에 쓰지 않는다.
    public private(set) var pendingMatch: SnippetTriggerMatch?

    public init(triggers: [SnippetTrigger], prefix: String, capacity: Int = 64, midStringMode: SnippetMidStringMode = .automatic) {
        self.triggers = triggers
        self.prefix = prefix
        self.midStringMode = midStringMode
        minimumCapacity = max(1, capacity)
        buffer = TypingBuffer(capacity: max(minimumCapacity, SnippetTriggerMatcher.requiredCapacity(triggers: triggers, prefix: prefix)))
    }

    /// 테스트·진단용. 로그에 쓰지 않는다.
    public var bufferedText: String { buffer.text }

    public mutating func feed(_ keystroke: TypingKeystroke) -> SnippetTriggerMatch? {
        switch keystroke {
        case .characters(let characters):
            guard !characters.isEmpty else { return nil }
            buffer.append(characters)
            let match = SnippetTriggerMatcher.match(buffer: buffer.text, triggers: triggers, prefix: prefix, midStringMode: midStringMode)
            guard let pending = pendingMatch else {
                guard let match else { return nil }
                return settle(match)
            }
            // 보류 중: 보류한 일치의 시작부터 지금까지 친 글자
            let trailing = pending.trailingText + characters
            let sincePending = pending.typedText + trailing
            if let match, match.typedText.count >= sincePending.count {
                // 보류한 자리(또는 그 앞)에서 시작하는 더 긴 트리거가 완성됐다
                pendingMatch = nil
                return settle(match)
            }
            if SnippetTriggerMatcher.hasLongerTrigger(startingWith: sincePending, triggers: triggers, prefix: prefix) {
                pendingMatch?.trailingText = trailing
                return nil
            }
            pendingMatch = nil
            buffer.clear()
            return SnippetTriggerMatch(snippetID: pending.snippetID, typedText: pending.typedText, trailingText: trailing)
        case .deleteBackward:
            pendingMatch = nil
            buffer.deleteBackward()
            return nil
        case .interruption:
            reset()
            return nil
        }
    }

    /// 보류 중인 일치를 지금 확정해 돌려준다 (더 긴 키워드를 기다리다 키 입력이 멈췄을 때). 없으면 nil. 버퍼도 비운다.
    public mutating func flushPending() -> SnippetTriggerMatch? {
        guard let pending = pendingMatch else { return nil }
        pendingMatch = nil
        buffer.clear()
        return pending
    }

    public mutating func reset() {
        buffer.clear()
        pendingMatch = nil
    }

    /// 새 일치: 더 긴 트리거의 앞부분이면 보류하고 nil, 아니면 확정 (버퍼를 비우고 돌려준다)
    private mutating func settle(_ match: SnippetTriggerMatch) -> SnippetTriggerMatch? {
        if SnippetTriggerMatcher.hasLongerTrigger(startingWith: match.typedText, triggers: triggers, prefix: prefix) {
            pendingMatch = match
            return nil
        }
        buffer.clear()
        return match
    }

    private mutating func resizeIfNeeded() {
        let needed = max(minimumCapacity, SnippetTriggerMatcher.requiredCapacity(triggers: triggers, prefix: prefix))
        if needed != buffer.capacity {
            buffer = TypingBuffer(capacity: needed)
            pendingMatch = nil
        }
    }
}
