import Contacts
import Foundation
import ToktokCore

/// File Filter 입력 (WorkflowProvider 의 키워드 모드 한 부분).
///
/// 계약:
/// - 입력이 없으면 안내 줄. 결과 항목의 arg 는 경로, `path` 도 채워 파일 액션·Quick Look 이 걸린다 (workflows-7).
///   제목은 Spotlight 표시 이름(`FileManager.displayName`), 부제는 ~ 로 줄인 경로.
/// - 필드 조건: `{query}` 를 쓰는 필드끼리는 OR (어느 필드든 맞으면), 고정값 필드(예 `kMDItemPhoneNumbers == *`)는 AND 조건이다
///   `[가정]` (공개 도움말은 결합 방식을 적지 않는다. 고정값 필드는 "전화번호가 있는 것" 처럼 거르는 데 쓰인다).
/// - Limit and Sort (workflows-24): 결과 수는 `limit`(10–200, 기본 40)과 런처 결과 수 중 작은 쪽. 날짜 범위(`daterange`)는 Spotlight 조건으로 붙인다.
///   정렬: 생성일·수정일이면 새것부터(날짜는 URLResourceValues), Alfred Knowledge 면 톡톡 학습 선택 횟수 많은 순(안정 정렬).
/// - 연락처(`com.apple.addressbook.person`)를 찾는 File Filter (workflows-6): Spotlight 가 주소록 메타데이터 파일을 돌려주지 않아
///   연락처 데이터베이스(CNContactStore)를 이름으로 찾는다. arg 는 Alfred 와 같은 꼴의
///   `~/Library/Application Support/AddressBook/Metadata/<CNContact.identifier>.abcdp` (펼친 절대 경로) 라 뒤의 AppleScript 가
///   'Metadata/' 와 '.' 사이를 person id 로 잘라 쓴다. 고정값 필드 `kMDItemPhoneNumbers`/`kMDItemEmailAddresses` 는 번호·주소가 있는
///   연락처만 남긴다. 권한이 없으면 안내 줄 하나 (처음이면 권한을 요청한다).
extension WorkflowProvider {
    /// 연락처를 찾는 File Filter 의 형식 (UTI)
    static let contactFileType = "com.apple.addressbook.person"

    func fileFilterItems(_ binding: WorkflowKeywordBinding, input: AlfredFileFilterInput, text: String, limit: Int) async -> [SearchItem] {
        guard !text.isEmpty else {
            return [placeholderItem(binding, title: Self.title(input.title, binding: binding), subtitle: input.subtitle)]
        }
        if input.types.contains(where: { $0.trimmingCharacters(in: CharacterSet(charactersIn: "+")) == Self.contactFileType }) {
            return await contactFileFilterItems(binding, input: input, text: text, limit: limit)
        }
        let resultLimit = min(limit, max(input.limit, 10))
        // 날짜로 정렬하면 자르기 전에 넉넉히 받아 정렬한다 (mdfind 출력 순서는 정해져 있지 않다)
        let candidates = await dependencies.searchFiles(input, text, input.sort.dateField == nil ? resultLimit : WorkflowFileSearch.sortCandidateLimit)
        if Task.isCancelled { return [] }
        var paths = candidates
        if input.sort.dateField != nil {
            // 날짜 읽기(파일마다 stat)와 정렬은 메인 밖에서
            let sort = input.sort
            paths = await Task.detached(priority: .userInitiated) { WorkflowFileSearch.ordered(candidates, by: sort) }.value
            if Task.isCancelled { return [] }
        }
        let items = paths.prefix(resultLimit).map { path in
            makeItem(
                binding,
                uid: "file:\(path)",
                title: FileManager.default.displayName(atPath: path),
                subtitle: (path as NSString).abbreviatingWithTildeInPath,
                arg: [path],
                valid: true,
                autocomplete: nil,
                icon: .fileAtPath(path),
                path: path
            )
        }
        return input.sort == .alfredKnowledge ? orderedByUsage(items) : items
    }

    /// 학습 선택 횟수 많은 순 (안정 정렬). 기록이 없으면 그대로.
    func orderedByUsage(_ items: [SearchItem]) -> [SearchItem] {
        let counts = items.map { usageCount($0.id) }
        guard counts.contains(where: { $0 > 0 }) else { return items }
        return zip(items, counts).enumerated()
            .sorted { lhs, rhs in lhs.element.1 != rhs.element.1 ? lhs.element.1 > rhs.element.1 : lhs.offset < rhs.offset }
            .map(\.element.0)
    }

    // MARK: - 연락처

    private func contactFileFilterItems(_ binding: WorkflowKeywordBinding, input: AlfredFileFilterInput, text: String, limit: Int) async -> [SearchItem] {
        let query = WorkflowContactQuery.make(input: input, text: text, limit: min(limit, max(input.limit, 10)))
        let result = await dependencies.searchContacts(query)
        if Task.isCancelled { return [] }
        switch result {
        case .accessRequested:
            return [errorItem(binding, title: "연락처 접근을 허용하면 결과가 나옵니다", subtitle: "시스템 대화상자에서 톡톡의 연락처 접근을 허용하세요")]
        case .accessDenied:
            return [errorItem(binding, title: "연락처 접근 권한이 없습니다", subtitle: "시스템 설정 > 개인정보 보호 및 보안 > 연락처 에서 톡톡을 허용하세요")]
        case .records(let records):
            let items = records.map { record in
                let path = WorkflowContactRecord.metadataPath(identifier: record.identifier)
                return makeItem(
                    binding,
                    uid: "contact:\(record.identifier)",
                    title: record.name,
                    subtitle: record.organization.isEmpty ? input.subtitle : record.organization,
                    arg: [path],
                    valid: true,
                    autocomplete: nil,
                    icon: record.thumbnail.map { .imageData($0) } ?? .systemSymbol("person.crop.circle.fill")
                )
            }
            return orderedByUsage(items)
        }
    }
}

// MARK: - 연락처 검색

/// 연락처 File Filter 의 질의: 이름 단어들과 고정값 필드 조건
struct WorkflowContactQuery: Equatable, Sendable {
    /// 이름에서 찾을 단어들 (모두 맞아야 한다)
    var words: [String]
    /// 있어야 하는 필드 (kMDItemPhoneNumbers, kMDItemEmailAddresses)
    var requiredFields: Set<String>
    /// 없어야 하는 필드 (NOT 고정값 필드)
    var excludedFields: Set<String>
    var limit: Int

    /// File Filter 설정 → 질의. `{query}` 필드의 split 이 켜져 있으면 단어로 쪼갠다 (하나라도 꺼져 있으면 질의 전체를 한 단어로).
    static func make(input: AlfredFileFilterInput, text: String, limit: Int) -> WorkflowContactQuery {
        let queryFields = input.fields.filter { $0.value.contains("{query}") }
        let splits = queryFields.isEmpty || queryFields.allSatisfy(\.splitsWords)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = splits ? trimmed.split(whereSeparator: \.isWhitespace).map(String.init) : [trimmed]
        var required: Set<String> = []
        var excluded: Set<String> = []
        for field in input.fields where !field.value.contains("{query}") {
            if field.isNegated { excluded.insert(field.field) } else { required.insert(field.field) }
        }
        return WorkflowContactQuery(words: words.filter { !$0.isEmpty }, requiredFields: required, excludedFields: excluded, limit: limit)
    }
}

/// 찾은 연락처 하나
struct WorkflowContactRecord: Equatable, Sendable {
    var identifier: String
    var name: String
    var organization: String
    var thumbnail: Data?

    /// Alfred 의 연락처 메타데이터 파일 꼴 경로 (AppleScript 가 person id 를 잘라 쓴다)
    static func metadataPath(identifier: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        home.appendingPathComponent("Library/Application Support/AddressBook/Metadata/\(identifier).abcdp").path
    }
}

enum WorkflowContactSearchResult: Equatable, Sendable {
    case records([WorkflowContactRecord])
    /// 권한을 처음 요청했다 (대화상자)
    case accessRequested
    case accessDenied
}

/// CNContactStore 로 찾는 실제 검색 (테스트는 `WorkflowProviderDependencies.searchContacts` 에 가짜를 넣는다)
enum WorkflowContactsSearch {
    /// 연락처 필드 이름(Spotlight) → 조건
    static let phoneField = "kMDItemPhoneNumbers"
    static let emailField = "kMDItemEmailAddresses"

    @MainActor
    static func search(_ query: WorkflowContactQuery) async -> WorkflowContactSearchResult {
        guard ContactsAccess.isAuthorized else {
            guard ContactsAccess.isUndetermined else { return .accessDenied }
            Task { _ = await ContactsAccess.request() }
            return .accessRequested
        }
        // 검색이 취소되면(다음 글자) 연락처를 훑던 것도 멈춘다
        let cancellation = CancellationFlag()
        let records = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) { load(query, cancellation: cancellation) }.value
        } onCancel: {
            cancellation.cancel()
        }
        return .records(records)
    }

    /// 이름이 질의 단어에 맞는지: 단어마다 이름·별명·소속의 어느 낱말이 그 단어로 시작하거나, 한글이 든 단어면 이름 어디에든 들어 있어야 한다.
    /// 대소문자·발음 기호는 무시한다.
    static func matches(words: [String], name: String, nickname: String = "", organization: String = "") -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let haystacks = [name, nickname, organization].filter { !$0.isEmpty }
        let tokens = haystacks.flatMap { $0.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "." }).map(String.init) }
        return words.allSatisfy { word in
            if tokens.contains(where: { $0.range(of: word, options: options.union(.anchored)) != nil }) { return true }
            guard word.unicodeScalars.contains(where: { (0xAC00...0xD7A3).contains($0.value) || (0x3131...0x318E).contains($0.value) }) else { return false }
            return haystacks.contains { $0.range(of: word, options: options) != nil }
        }
    }

    /// 조건(번호·주소 있음/없음)에 맞는지
    static func satisfies(_ query: WorkflowContactQuery, hasPhone: Bool, hasEmail: Bool) -> Bool {
        func has(_ field: String) -> Bool? {
            switch field {
            case phoneField: return hasPhone
            case emailField: return hasEmail
            default: return nil // 연락처에서 확인할 수 없는 필드는 조건으로 쓰지 않는다
            }
        }
        return query.requiredFields.allSatisfy { has($0) ?? true } && query.excludedFields.allSatisfy { !(has($0) ?? false) }
    }

    /// 연락처 저장소는 하나만 만들어 둔다 (글자마다 새로 열지 않게)
    nonisolated private static let store = CNContactStore()

    /// 취소 표시 (다른 스레드의 열거 블록이 본다)
    final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func cancel() { lock.withLock { cancelled = true } }
        var isCancelled: Bool { lock.withLock { cancelled } }
    }

    nonisolated private static func load(_ query: WorkflowContactQuery, cancellation: CancellationFlag) -> [WorkflowContactRecord] {
        let store = Self.store
        let keys: [CNKeyDescriptor] = [
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
            CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
        ].map { $0 as CNKeyDescriptor }
        let request = CNContactFetchRequest(keysToFetch: keys)
        request.sortOrder = .userDefault
        var records: [WorkflowContactRecord] = []
        do {
            try store.enumerateContacts(with: request) { contact, stop in
                if cancellation.isCancelled {
                    stop.pointee = true
                    return
                }
                let name = PersonName.display(family: contact.familyName, given: contact.givenName, nickname: contact.nickname, organization: contact.organizationName)
                guard !name.isEmpty,
                      matches(words: query.words, name: name, nickname: contact.nickname, organization: contact.organizationName),
                      satisfies(query, hasPhone: !contact.phoneNumbers.isEmpty, hasEmail: !contact.emailAddresses.isEmpty) else { return }
                let organization = contact.organizationName.trimmingCharacters(in: .whitespacesAndNewlines)
                records.append(WorkflowContactRecord(identifier: contact.identifier, name: name, organization: organization == name ? "" : organization))
                if records.count >= query.limit { stop.pointee = true }
            }
        } catch {
            DebugLog.log("workflow contacts file filter: fetch failed: \(error.localizedDescription)")
            return []
        }
        // 사진은 고른 연락처만 따로 읽는다 (전체를 훑을 때 그림까지 읽지 않게)
        let identifiers = records.map(\.identifier)
        guard !identifiers.isEmpty, !cancellation.isCancelled,
              let withPhotos = try? store.unifiedContacts(
                  matching: CNContact.predicateForContacts(withIdentifiers: identifiers),
                  keysToFetch: [CNContactThumbnailImageDataKey as CNKeyDescriptor]
              ) else { return records }
        var photos: [String: Data] = [:]
        for contact in withPhotos { photos[contact.identifier] = contact.thumbnailImageData }
        return records.map { record in
            var record = record
            record.thumbnail = photos[record.identifier]
            return record
        }
    }
}

// MARK: - Spotlight

/// File Filter 입력을 `mdfind` 로 돌린다 (Spotlight). NSMetadataQuery 보다 취소가 쉽고 런루프가 필요 없다.
enum WorkflowFileSearch {
    /// 날짜로 정렬할 때 자르기 전에 받는 후보 수
    static let sortCandidateLimit = 1_000

    /// 날짜 정렬 (메인 밖에서 부른다)
    nonisolated static func ordered(_ paths: [String], by sort: AlfredFileFilterSort) -> [String] {
        guard let field = sort.dateField else { return paths }
        return sort.ordered(paths) { date(of: $0, field: field) }
    }

    /// 파일의 생성일·수정일 (읽지 못하면 nil)
    static func date(of path: String, field: AlfredFileDateField) -> Date? {
        let url = URL(fileURLWithPath: path)
        switch field {
        case .created: return (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
        case .modified: return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        }
    }

    static func search(_ input: AlfredFileFilterInput, query: String, limit: Int) async -> [String] {
        let predicate = predicate(for: input, query: query)
        var arguments: [String] = []
        for scope in input.scopes {
            arguments += ["-onlyin", (scope as NSString).expandingTildeInPath]
        }
        arguments.append(predicate)
        DebugLog.log("workflow filefilter mdfind scopes=\(input.scopes.count) queryLength=\(query.count)")
        guard let result = try? await WorkflowScriptRunner.launch(
            executable: "/usr/bin/mdfind",
            arguments: arguments,
            currentDirectory: FileManager.default.homeDirectoryForCurrentUser,
            environment: [:],
            timeout: 5
        ) else { return [] }
        let lines = result.stdout.split(whereSeparator: \.isNewline).map(String.init)
        return Array(lines.filter { !$0.isEmpty && (input.includesSystemFiles || !$0.hasPrefix("/System")) }.prefix(limit))
    }

    /// Spotlight 질의 문자열. `{query}` 필드마다 `(필드 == "단어*"cd)` 를 만들고(split 이면 질의의 단어마다 AND), 그 필드들은 OR 로 잇는다.
    /// 고정값 필드(값에 `{query}` 가 없는 것)는 따로 AND 조건으로 붙인다. 형식(UTI)은 마지막에 AND.
    static func predicate(for input: AlfredFileFilterInput, query: String) -> String {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let fields = input.fields.isEmpty ? [AlfredFileFilterField(field: "kMDItemDisplayName"), AlfredFileFilterField(field: "kMDItemFSName")] : input.fields
        var queryGroups: [String] = []
        var fixedClauses: [String] = []
        for field in fields {
            guard field.value.contains("{query}") else {
                fixedClauses.append(clause(field, value: field.value))
                continue
            }
            let values = (field.splitsWords ? words : [query]).map { AlfredTemplate.substitute(field.value, query: $0) }
            let clauses = values.map { clause(field, value: $0) }
            if !clauses.isEmpty { queryGroups.append("(" + clauses.joined(separator: " && ") + ")") }
        }
        var parts: [String] = []
        if !queryGroups.isEmpty { parts.append("(" + queryGroups.joined(separator: " || ") + ")") }
        parts += fixedClauses
        if let range = input.dateRangeFilter { parts.append(range.spotlightClause) }
        if !input.types.isEmpty {
            let typeClauses = input.types.map { type -> String in
                if type.hasPrefix("+") { return "kMDItemContentTypeTree == \"\(type.dropFirst())\"" }
                return "kMDItemContentType == \"\(type)\""
            }
            parts.append("(" + typeClauses.joined(separator: " || ") + ")")
        }
        return parts.isEmpty ? "true" : parts.joined(separator: " && ")
    }

    private static func clause(_ field: AlfredFileFilterField, value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let pattern = value == "*" ? "*" : (field.matchesWords ? "\(escaped)*" : "*\(escaped)*")
        let clause = field.matchesWords && value != "*" ? "\(field.field) == \"\(pattern)\"cdw" : "\(field.field) == \"\(pattern)\"cd"
        return field.isNegated ? "!(\(clause))" : clause
    }
}
