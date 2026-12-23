import AppKit
import Contacts
import ToktokCore

/// F-07 연락처 검색. Contacts 프레임워크의 연락처를 메모리에 두고 이름·초성·전화번호로 찾는다.
///
/// 계약:
/// - `.default` 모드(2글자 이상)와 `call`/`sms`, `email`, `im` 키워드(설정 `IntegrationSettings`, 끌 수 있음)에 응답한다. `.files` 는 빈 배열.
/// - 권한: 첫 연락처 검색 때 한 번 요청한다 (시스템 대화상자). 거부·제한이면 이 프로바이더만 빈 배열을 돌려준다 (N-05). 설정 `contactsEnabled` 로 끌 수도 있다.
/// - 항목은 전화번호마다 하나 (번호가 없는 연락처는 하나). SearchItem.id = "contact:<identifier>:<번호 정규화>" 또는 "contact:<identifier>".
///   kind .contact, kindPriority 70 (앱 100 / 환경설정 90 보다 아래, 폴더 60 보다 위). subtitle = "레이블 하이픈번호".
/// - 이름 매칭: 표시 이름, 별명, 소속에 FuzzyMatcher 를 쓰되 단어 시작 이상(wordStart/prefix/exact)만 받는다 (퍼지만 맞는 이름은 소음). 초성·자모 분해·한영 오타 변형 포함.
/// - 번호 매칭: 질의가 숫자(+, -, 공백 허용)면 3자리 이상일 때 정규화 번호(국내 표기)에 부분 문자열로 찾는다.
/// - `call`/`sms` 키워드로 찾은 항목은 payload["defaultAction"] 이 "call"/"sms" 라 ↩ 가 그 액션을 실행한다.
/// - `email 이름|주소`: 메일 주소마다 한 줄 (주소가 여럿이면 고르는 줄), ↩ 새 메일 (`ComposeEmailAction`). 친 글자가 주소면 맨 위에 그 주소로 쓰는 줄.
/// - `im 이름|번호|주소`: 전화번호·메일 주소마다 한 줄, ↩ iMessage (`IMessageAction`). 친 글자가 번호·주소면 맨 위에 그대로 보내는 줄.
/// - 기본 검색의 줄 ↩ 는 설정 `contactResultAction` (기본 카드 열기). 이름 표시·직함은 `contactNameStyle`·`contactShowsJobTitle` (바뀌면 다시 읽는다).
/// - 연락처 변경(CNContactStoreDidChange)은 1초 합쳐서 다시 읽는다.
@MainActor
final class ContactsProvider: SearchProvider, KeywordSearchProvider {
    let id = "contacts"
    /// 전화·문자 키워드 (고정)
    static let phoneKeywords: Set<String> = ["call", "sms"]
    var keywords: Set<String> { Self.phoneKeywords.union(integrations.emailKeywords).union(integrations.iMessageKeywords) }
    var respondsOutsideKeywordMode: Bool { true }
    /// `email`·`im` 만 친 질의(2글자 이상)도 보통 이름 검색을 받는다 (예: 영문 성 "Im…"), 그 위에 키워드 안내 줄
    var searchesBareKeywordAsPlainQuery: Bool { true }
    /// `call`·`sms`·`email`·`im` 은 파일·앱 이름의 첫 낱말이기도 하다 ("email 보고서.docx"): 원문 전체로 보통 검색도 함께 돌린다
    func sharesQueryWithPlainSearch(keyword: String) -> Bool { true }

    private let settings: SettingsStore
    private let integrations: IntegrationSettings
    /// 연락처 읽기 (테스트는 합성 색인)
    private let loadIndex: @Sendable (ContactLoadOptions) -> ContactIndex
    /// 연락처 권한이 있는지 (테스트는 고정값)
    private let accessGranted: @MainActor () -> Bool
    /// 아직 권한을 묻지 않은 상태인지 (테스트는 고정값)
    private let accessUndetermined: @MainActor () -> Bool
    /// 시스템 권한 대화상자를 띄워 묻는다 (테스트는 가짜: 대화상자를 띄우지 않는다)
    private let requestAccess: @MainActor () async -> Bool
    private var index = ContactIndex()
    /// 지금 색인을 만든 표시 옵션 (설정이 바뀌면 다시 읽는다)
    private var loadedOptions: ContactLoadOptions?
    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0
    private var scheduledReload: Task<Void, Never>?
    /// 이번 실행에서 권한 요청을 띄웠는지 (대화상자를 거듭 띄우지 않으려고)
    private var requestedAccess = false
    private var changeObserver: (any NSObjectProtocol)?

    init(
        settings: SettingsStore,
        integrations: IntegrationSettings = .shared,
        loadIndex: @escaping @Sendable (ContactLoadOptions) -> ContactIndex = { ContactLoader.loadAll(options: $0) },
        accessGranted: @escaping @MainActor () -> Bool = { ContactsAccess.isAuthorized },
        accessUndetermined: @escaping @MainActor () -> Bool = { ContactsAccess.isUndetermined },
        requestAccess: @escaping @MainActor () async -> Bool = { await ContactsAccess.request() }
    ) {
        self.settings = settings
        self.integrations = integrations
        self.loadIndex = loadIndex
        self.accessGranted = accessGranted
        self.accessUndetermined = accessUndetermined
        self.requestAccess = requestAccess
        changeObserver = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
    }

    func warmUp() async {
        guard settings.contactsEnabled, accessGranted() else { return }
        startLoad()
        await loadTask?.value
    }

    func minimumQueryLength(for mode: QueryMode) -> Int {
        mode == .default ? 2 : 1
    }

    func search(_ query: ParsedQuery, limit: Int) async -> [SearchItem] {
        switch query.mode {
        case .files: return []
        case .keyword(let keyword) where !keywords.contains(keyword): return []
        default: break
        }
        guard !query.text.isEmpty, limit > 0 else { return [] }
        let purpose = Self.purpose(for: query.keyword, integrations: integrations)
        // 보통 검색에서 `email`·`im` 만 친 질의: 키워드 안내 줄 (그 아래 보통 이름 검색은 그대로)
        let hints = purpose == .search ? bareKeywordHints(query) : []
        // 주소·번호를 그대로 친 줄은 연락처 기능·권한과 무관하다 (N-05). 연락처를 쓸 수 없으면 그 줄만, 권한 대화상자도 띄우지 않는다.
        let directAlone: SearchItem? = switch purpose {
        case .email: Self.directEmailItem(query.text, matched: [])
        case .iMessage: Self.directMessageItem(query.text, matched: [])
        case .search, .phone: nil
        }
        let contactsUsable = settings.contactsEnabled && (directAlone == nil || accessGranted()) && ensureAccess()
        guard contactsUsable else {
            switch purpose {
            case .email, .iMessage: return [directAlone ?? Self.unavailableItem(purpose: purpose, contactsEnabled: settings.contactsEnabled)]
            case .search, .phone: return hints
            }
        }
        if loadTask == nil || loadedOptions != currentOptions { startLoad() }

        let pool: [ContactEntry]
        switch purpose {
        case .email: pool = index.emailEntries
        case .iMessage: pool = index.phoneEntries.filter { $0.item.payload[ContactPayload.dial] != nil } + index.emailEntries
        case .search, .phone: pool = index.phoneEntries
        }
        var matched = match(query.text, in: pool) ?? []

        switch purpose {
        case .phone(let keyword):
            matched = matched.filter { $0.payload[ContactPayload.dial] != nil }
            for i in matched.indices { matched[i].payload[ActionRegistry.defaultActionPayloadKey] = keyword }
        case .email:
            for i in matched.indices { matched[i].payload[ActionRegistry.defaultActionPayloadKey] = ComposeEmailAction.actionID }
            if let direct = Self.directEmailItem(query.text, matched: matched) { matched.insert(direct, at: 0) }
            if matched.isEmpty { matched = [Self.noMatchItem(purpose: purpose)] }
        case .iMessage:
            for i in matched.indices { matched[i].payload[ActionRegistry.defaultActionPayloadKey] = IMessageAction.actionID }
            if let direct = Self.directMessageItem(query.text, matched: matched) { matched.insert(direct, at: 0) }
            if matched.isEmpty { matched = [Self.noMatchItem(purpose: purpose)] }
        case .search:
            if let actionID = Self.resultActionID(integrations.contactResultAction) {
                for i in matched.indices where matched[i].payload[ContactPayload.dial] != nil {
                    matched[i].payload[ActionRegistry.defaultActionPayloadKey] = actionID
                }
            }
        }
        return hints + Array(matched.prefix(limit))
    }

    // MARK: - 안내 줄

    /// `email`·`im` 만 친 보통 질의(뒤 공백 없음): 키워드를 채우는 무효 안내 줄 (Music 의 `music` 안내 줄과 같은 방식)
    private func bareKeywordHints(_ query: ParsedQuery) -> [SearchItem] {
        guard query.raw.last?.isWhitespace != true else { return [] }
        let text = query.text.lowercased()
        var hints: [SearchItem] = []
        if integrations.emailKeywords.contains(text) {
            hints.append(Self.keywordHint(text, title: "이메일 보내기", subtitle: "‘\(text) 이름’ 또는 ‘\(text) 주소’ 로 새 메일 · ↩ 채우기", symbol: "envelope"))
        }
        if integrations.iMessageKeywords.contains(text) {
            hints.append(Self.keywordHint(text, title: "iMessage 보내기", subtitle: "‘\(text) 이름’ 또는 ‘\(text) 번호’ 로 메시지 · ↩ 채우기", symbol: "bubble.left.and.bubble.right"))
        }
        return hints
    }

    static let hintKindPriority = 60

    static func keywordHint(_ keyword: String, title: String, subtitle: String, symbol: String) -> SearchItem {
        SearchItem(
            id: "contact:hint:\(keyword)",
            title: title,
            subtitle: subtitle,
            kind: .command,
            matchKeys: [keyword],
            icon: .systemSymbol(symbol),
            payload: [LauncherViewModel.invalidPayloadKey: "1", LauncherViewModel.autocompletePayloadKey: keyword + " "],
            kindPriority: hintKindPriority
        )
    }

    /// `email 글자`·`im 글자` 에 맞는 연락처도 직접 줄도 없을 때 (빈 화면 대신)
    static func noMatchItem(purpose: Purpose) -> SearchItem {
        let what = purpose == .email ? "메일 주소" : "번호나 메일 주소"
        return SearchItem(
            id: "contact:none",
            title: "맞는 연락처가 없습니다",
            subtitle: "이름의 첫 글자부터 치거나 \(what)를 그대로 치세요",
            kind: .command,
            icon: .systemSymbol("person.crop.circle.badge.questionmark"),
            payload: [LauncherViewModel.invalidPayloadKey: "1"],
            kindPriority: hintKindPriority
        )
    }

    /// 연락처를 쓸 수 없는데(꺼짐·권한 없음) 주소·번호 꼴도 아닐 때
    static func unavailableItem(purpose: Purpose, contactsEnabled: Bool) -> SearchItem {
        let what = purpose == .email ? "메일 주소" : "번호나 메일 주소"
        return SearchItem(
            id: "contact:unavailable",
            title: contactsEnabled ? "연락처 권한이 없어 이름으로 찾지 못합니다" : "연락처 검색이 꺼져 있습니다",
            subtitle: "\(what)를 그대로 치면 바로 보낼 수 있습니다 · 설정 › 검색 › 연락처",
            kind: .command,
            icon: .systemSymbol("person.crop.circle.badge.exclamationmark"),
            payload: [LauncherViewModel.invalidPayloadKey: "1"],
            kindPriority: hintKindPriority
        )
    }

    // MARK: - 매칭

    /// 이름(단어 시작 이상)·번호(3자리 이상)로 찾는다. 번호 질의가 3자리보다 짧으면 nil (결과 없음). 취소되면 nil.
    private func match(_ text: String, in pool: [ContactEntry]) -> [SearchItem]? {
        if PhoneNumber.isNumericQuery(text) {
            let digits = PhoneNumber.localDigits(text)
            guard digits.count >= 3 else { return nil }
            return pool.filter { entry in entry.phoneKeys.contains { $0.contains(digits) } }.map(\.item)
        } else {
            let variants = QueryVariants.expand(text).all
            var hits: [(item: SearchItem, score: Double)] = []
            for (position, entry) in pool.enumerated() {
                if position & 255 == 0, Task.isCancelled { return nil }
                var best: Double?
                for variant in variants {
                    if let match = FuzzyMatcher.bestMatch(variant, keys: entry.nameKeys),
                       match.kind >= .wordStart, match.score > (best ?? -1) {
                        best = match.score
                    }
                }
                if let best { hits.append((entry.item, best)) }
            }
            hits.sort { $0.score != $1.score ? $0.score > $1.score : $0.item.title < $1.item.title }
            return hits.map(\.item)
        }
    }

    // MARK: - 키워드별 처리 (순수)

    enum Purpose: Equatable {
        /// 기본 검색
        case search
        /// `call`/`sms` (값은 액션 ID 와 같은 키워드)
        case phone(String)
        case email
        case iMessage
    }

    /// 키워드 → 할 일. 같은 말이 여러 설정에 있으면 전화·문자 → 이메일 → iMessage 순.
    static func purpose(for keyword: String?, integrations: IntegrationSettings) -> Purpose {
        guard let keyword else { return .search }
        if phoneKeywords.contains(keyword) { return .phone(keyword) }
        if integrations.emailKeywords.contains(keyword) { return .email }
        if integrations.iMessageKeywords.contains(keyword) { return .iMessage }
        return .search
    }

    /// 결과 줄 ↩ 설정 → 액션 ID (카드 열기는 nil: 레지스트리의 기본)
    static func resultActionID(_ action: ContactResultAction) -> String? {
        switch action {
        case .card: return nil
        case .call: return "call"
        case .message: return "sms"
        case .iMessage: return IMessageAction.actionID
        case .copyNumber: return "copyNumber"
        }
    }

    /// `email a@b.co`: 연락처에 없는 주소면 그 주소로 쓰는 줄
    static func directEmailItem(_ text: String, matched: [SearchItem]) -> SearchItem? {
        let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard EmailCompose.isAddress(address),
              !matched.contains(where: { $0.payload[ContactPayload.email]?.caseInsensitiveCompare(address) == .orderedSame })
        else { return nil }
        return SearchItem(
            id: "contact:direct:email:" + address.lowercased(),
            title: "새 메일: \(address)",
            subtitle: "연락처에 없는 주소로 씁니다",
            kind: .contact,
            icon: .systemSymbol("envelope.fill"),
            payload: [ContactPayload.email: address, ActionRegistry.defaultActionPayloadKey: ComposeEmailAction.actionID],
            kindPriority: 70
        )
    }

    /// `im 010…`/`im a@b.co`: 연락처에 없는 번호·주소면 그대로 보내는 줄
    static func directMessageItem(_ text: String, matched: [SearchItem]) -> SearchItem? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload: [String: String] = [ActionRegistry.defaultActionPayloadKey: IMessageAction.actionID]
        if EmailCompose.isAddress(raw) {
            guard !matched.contains(where: { $0.payload[ContactPayload.email]?.caseInsensitiveCompare(raw) == .orderedSame }) else { return nil }
            payload[ContactPayload.email] = raw
        } else if PhoneNumber.isNumericQuery(raw), PhoneNumber.localDigits(raw).count >= 7, let dial = PhoneNumber.dialString(raw) {
            guard !matched.contains(where: { $0.payload[ContactPayload.dial] == dial }) else { return nil }
            payload[ContactPayload.dial] = dial
            payload[ContactPayload.phone] = raw
        } else {
            return nil
        }
        return SearchItem(
            id: "contact:direct:im:" + raw.lowercased(),
            title: "iMessage: \(raw)",
            subtitle: "연락처에 없는 번호·주소로 보냅니다",
            kind: .contact,
            icon: .systemSymbol("message.fill"),
            payload: payload,
            kindPriority: 70
        )
    }

    private var currentOptions: ContactLoadOptions {
        ContactLoadOptions(nameStyle: integrations.contactNameStyle, showsJobTitle: integrations.contactShowsJobTitle)
    }

    // MARK: - 권한

    /// 권한이 있으면 true. 아직 묻지 않았으면 (한 번만) 요청을 띄우고 false — 허용되면 바로 읽어 다음 입력부터 결과가 나온다.
    private func ensureAccess() -> Bool {
        if accessGranted() { return true }
        guard accessUndetermined(), !requestedAccess else {
            if !requestedAccess { DebugLog.log("contacts access unavailable: \(ContactsAccess.statusDescription)") }
            requestedAccess = true
            return false
        }
        requestedAccess = true
        DebugLog.log("contacts access: requesting (status \(ContactsAccess.statusDescription))")
        let requestAccess = requestAccess
        Task { [weak self] in
            let granted = await requestAccess()
            DebugLog.log("contacts access requested → \(granted)")
            guard granted, let self else { return }
            // 허용 직후에는 contactsd 연결이 아직 새 권한을 반영하지 못해 빈 결과가 올 수 있다 (실측). 잠깐 기다렸다 읽고, 비어 있으면 몇 번 더 시도한다.
            try? await Task.sleep(for: .seconds(1))
            self.startLoad(retriesIfEmpty: Self.postGrantRetries)
        }
        return false
    }

    /// 권한 허용 직후 빈 결과가 오면 다시 읽는 횟수
    private static let postGrantRetries = 3

    // MARK: - 읽기

    /// 연락처를 다시 읽는다. `retriesIfEmpty` 가 0 보다 크면 빈 결과일 때 3초 뒤 그 횟수만큼 더 시도한다 (권한 허용 직후용).
    private func startLoad(retriesIfEmpty: Int = 0) {
        loadTask?.cancel()
        loadGeneration &+= 1
        let generation = loadGeneration
        let options = currentOptions
        loadedOptions = options
        let loadIndex = loadIndex
        loadTask = Task { [weak self] in
            var attempt = 0
            while true {
                let started = Date()
                let loaded = await Task.detached(priority: .utility) { loadIndex(options) }.value
                guard let self, generation == self.loadGeneration else { return }
                self.index = loaded
                DebugLog.log("contacts loaded: \(loaded.phoneEntries.count) entries, \(loaded.emailEntries.count) emails in \(Int(Date().timeIntervalSince(started) * 1000)) ms (attempt \(attempt + 1))")
                guard loaded.phoneEntries.isEmpty, attempt < retriesIfEmpty, self.accessGranted() else { return }
                attempt += 1
                try? await Task.sleep(for: .seconds(3))
                if Task.isCancelled { return }
            }
        }
    }

    private func scheduleReload() {
        guard scheduledReload == nil else { return }
        scheduledReload = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.scheduledReload = nil
            if self.accessGranted() { self.startLoad() }
        }
    }
}

/// 연락처 항목 + 매칭 키 (이름용과 번호용을 나눠 둔다). 테스트는 합성 항목으로 색인을 만든다.
struct ContactEntry: Sendable {
    var item: SearchItem
    var nameKeys: [String]
    var phoneKeys: [String]
}

/// 읽은 연락처: 전화번호마다 한 줄(기본 검색·`call`/`sms`), 메일 주소마다 한 줄(`email`/`im`)
struct ContactIndex: Sendable {
    var phoneEntries: [ContactEntry] = []
    var emailEntries: [ContactEntry] = []
}

/// 색인을 만들 때의 표시 옵션
struct ContactLoadOptions: Sendable, Equatable {
    var nameStyle: ContactNameStyle
    var showsJobTitle: Bool
}

/// CNContactStore 에서 항목을 만든다 (메인 스레드 밖에서 실행).
enum ContactLoader {
    private static let keys: [CNKeyDescriptor] = [
        CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
        CNContactPhoneNumbersKey, CNContactThumbnailImageDataKey,
        CNContactEmailAddressesKey, CNContactJobTitleKey, CNContactNamePrefixKey,
    ].map { $0 as CNKeyDescriptor }

    static func loadAll(options: ContactLoadOptions) -> ContactIndex {
        let store = CNContactStore()
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault
        var index = ContactIndex()
        do {
            try store.enumerateContacts(with: request) { contact, stop in
                if Task.isCancelled { stop.pointee = true; return }
                let entries = Self.entries(for: contact, options: options)
                index.phoneEntries.append(contentsOf: entries.phone)
                index.emailEntries.append(contentsOf: entries.email)
            }
        } catch {
            DebugLog.log("contacts fetch failed: \(error.localizedDescription)")
        }
        return index
    }

    private static func entries(for contact: CNContact, options: ContactLoadOptions) -> (phone: [ContactEntry], email: [ContactEntry]) {
        let plainName = PersonName.display(
            family: contact.familyName,
            given: contact.givenName,
            nickname: contact.nickname,
            organization: contact.organizationName
        )
        guard !plainName.isEmpty else { return ([], []) }
        let name = options.nameStyle.display(
            family: contact.familyName, given: contact.givenName, prefix: contact.namePrefix,
            nickname: contact.nickname, organization: contact.organizationName
        )

        var nameKeys: [String] = []
        for candidate in [name, plainName, contact.nickname, contact.organizationName] {
            let key = candidate.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            guard !key.isEmpty, !nameKeys.contains(key) else { continue }
            nameKeys.append(key)
            for extra in QueryVariants.hangulAuxiliaryKeys(for: key) where !nameKeys.contains(extra) {
                nameKeys.append(extra)
            }
        }

        let icon: IconHint = contact.thumbnailImageData.map { .imageData($0) } ?? .systemSymbol("person.crop.circle.fill")
        let organization = ContactNameStyle.detail(
            name: plainName, organization: contact.organizationName, jobTitle: contact.jobTitle, showsJobTitle: options.showsJobTitle
        )
        var basePayload: [String: String] = [ContactPayload.contactID: contact.identifier, ContactPayload.name: name]
        let emails = emailAddresses(of: contact)
        if let primary = emails.first { basePayload[ContactPayload.email] = primary.address }
        let emailEntries = emails.map { email in
            var payload = basePayload
            payload[ContactPayload.email] = email.address
            var subtitle = email.label.isEmpty ? email.address : "\(email.label) \(email.address)"
            if !organization.isEmpty { subtitle += " · \(organization)" }
            let keys = nameKeys + [email.address]
            let item = SearchItem(
                id: "contact:\(contact.identifier):email:\(email.address.lowercased())",
                title: name,
                subtitle: subtitle,
                kind: .contact,
                matchKeys: keys,
                icon: icon,
                payload: payload,
                kindPriority: 70
            )
            return ContactEntry(item: item, nameKeys: keys, phoneKeys: [])
        }

        let phones = contact.phoneNumbers
        guard !phones.isEmpty else {
            let item = SearchItem(
                id: "contact:\(contact.identifier)",
                title: name,
                subtitle: organization.isEmpty ? (emails.first?.address ?? "전화번호 없음") : organization,
                kind: .contact,
                matchKeys: nameKeys,
                icon: icon,
                payload: basePayload,
                kindPriority: 70
            )
            return ([ContactEntry(item: item, nameKeys: nameKeys, phoneKeys: [])], emailEntries)
        }

        var seenDial = Set<String>()
        let phoneEntries = phones.compactMap { labeled -> ContactEntry? in
            let raw = labeled.value.stringValue
            guard let dial = PhoneNumber.dialString(raw), seenDial.insert(dial).inserted else { return nil }
            let label = labeled.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? ""
            let formatted = PhoneNumber.formatted(raw)
            var subtitle = label.isEmpty ? formatted : "\(label) \(formatted)"
            if !organization.isEmpty { subtitle += " · \(organization)" }
            basePayload[ContactPayload.phone] = raw
            basePayload[ContactPayload.dial] = dial
            let phoneKeys = PhoneNumber.searchKeys(for: raw)
            let item = SearchItem(
                id: "contact:\(contact.identifier):\(dial)",
                title: name,
                subtitle: subtitle,
                kind: .contact,
                matchKeys: nameKeys + phoneKeys,
                icon: icon,
                payload: basePayload,
                kindPriority: 70
            )
            return ContactEntry(item: item, nameKeys: nameKeys, phoneKeys: phoneKeys.map(PhoneNumber.localDigits))
        }
        return (phoneEntries, emailEntries)
    }

    /// 메일 주소 (라벨은 지역화, 같은 주소는 한 번만, 빈 값 제외)
    private static func emailAddresses(of contact: CNContact) -> [(label: String, address: String)] {
        var seen = Set<String>()
        return contact.emailAddresses.compactMap { labeled in
            let address = String(labeled.value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty, seen.insert(address.lowercased()).inserted else { return nil }
            let label = labeled.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
            return (label, address)
        }
    }
}
