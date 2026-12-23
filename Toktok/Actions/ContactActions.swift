import AppKit
import ToktokCore

/// 연락처 항목(kind .contact)의 payload 키 (ContactsProvider 가 채운다)
enum ContactPayload {
    /// CNContact.identifier
    static let contactID = "contactID"
    /// 연락처에 적힌 그대로의 전화번호 (표시용)
    static let phone = "phone"
    /// tel:/sms: 에 넣는 정규화 번호 (PhoneNumber.dialString)
    static let dial = "dial"
    static let name = "name"
    /// 메일 주소 (`email` 키워드 줄은 그 주소, 다른 줄은 연락처의 첫 주소)
    static let email = "email"
}

/// ↩ (연락처 기본): 런처 안에 연락처 카드를 연다 (SPEC F-07 카드). 뷰 모델이 이 액션 ID 를 알아보고 실행 대신 카드 모드로 바꾼다
/// (`LauncherEffect.openContactCard`). 카드를 열 수 없거나(권한 없음, 연락처 삭제됨) 다른 경로에서 그냥 실행되면 연락처 앱에서 보기와 같다.
@MainActor
final class ShowContactCardAction: ItemAction {
    static let actionID = "contactCard"
    let id = ShowContactCardAction.actionID
    let title = "연락처 보기"
    let symbol = "person.text.rectangle"
    let shortcutHint: String? = "↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && item.payload[ContactPayload.contactID] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try SchemeURL.open("addressbook", item.payload[ContactPayload.contactID], failure: "연락처 앱을 열 수 없습니다")
    }
}

/// 연락처 카드의 항목 하나에 대한 액션 (레지스트리에 등록하지 않고 카드가 선택 항목으로 만든다):
/// 이메일 보내기(설정의 메일 앱·Gmail), 전화 걸기(`tel:`), 문자(`sms:`), iMessage, 복사, 지도에서 보기(설정의 지도), 열기.
/// 복사는 보이는 값(하이픈 번호, 여러 줄 주소)을 그대로 쓴다. ↩ 가 무엇인지는 설정 `ContactFieldPreferences` (카드 뷰 모델이 고른다).
@MainActor
final class ContactFieldAction: ItemAction {
    static func actionID(for action: ContactCard.FieldAction) -> String { "contactField." + action.rawValue }
    static func actionID(for choice: ContactFieldChoice) -> String { "contactField." + choice.rawValue }

    let field: ContactCard.Field
    let choice: ContactFieldChoice
    let id: String
    let title: String
    let symbol: String
    let shortcutHint: String?
    private let pasteboard: NSPasteboard
    private let settings: IntegrationSettings
    private let opener: URLOpening

    init(
        field: ContactCard.Field,
        choice: ContactFieldChoice,
        shortcutHint: String? = "↩",
        pasteboard: NSPasteboard = .general,
        settings: IntegrationSettings = .shared,
        opener: URLOpening = WorkspaceURLOpener.shared
    ) {
        self.field = field
        self.choice = choice
        self.id = Self.actionID(for: choice)
        self.title = choice.title
        self.symbol = choice.symbol
        self.shortcutHint = shortcutHint
        self.pasteboard = pasteboard
        self.settings = settings
        self.opener = opener
    }

    /// 카드 뷰 모델이 부르는 모양 (`action:` 이름 그대로, 값은 설정의 ↩ 선택)
    convenience init(field: ContactCard.Field, action: ContactFieldChoice, shortcutHint: String? = "↩", pasteboard: NSPasteboard = .general) {
        self.init(field: field, choice: action, shortcutHint: shortcutHint, pasteboard: pasteboard)
    }

    /// 카드 액션 종류로 만들기 (예전 호출 모양. `.copy` 같은 점 표기는 위의 선택 쪽이 먼저 잡힌다)
    @_disfavoredOverload
    convenience init(field: ContactCard.Field, action: ContactCard.FieldAction, shortcutHint: String? = "↩", pasteboard: NSPasteboard = .general) {
        self.init(field: field, choice: ContactFieldChoice(action), shortcutHint: shortcutHint, pasteboard: pasteboard)
    }

    func canHandle(_ item: SearchItem) -> Bool { true }

    func perform(_ item: SearchItem) async throws {
        switch choice {
        case .composeEmail:
            try opener.open(EmailCompose.urlString(to: field.actionValue, composer: settings.emailComposer), failure: "메일 앱을 열 수 없습니다")
        case .call:
            try SchemeURL.open("tel", field.actionValue, failure: "전화를 걸 수 없습니다")
        case .message:
            try opener.open(MessagesURL.sms(field.actionValue), failure: "메시지 앱을 열 수 없습니다")
        case .iMessage:
            try opener.open(MessagesURL.iMessage(field.actionValue), failure: "메시지 앱을 열 수 없습니다")
        case .copy:
            Pasteboard.copy(field.value, to: pasteboard)
        case .openInMaps:
            try opener.open(settings.mapsProvider.urlString(for: field.actionValue), failure: "지도를 열 수 없습니다")
        case .openURL:
            try opener.open(ContactCard.webURLString(field.actionValue), failure: "주소를 열 수 없습니다")
        }
    }
}

extension ContactFieldChoice {
    init(_ action: ContactCard.FieldAction) {
        switch action {
        case .composeEmail: self = .composeEmail
        case .call: self = .call
        case .copy: self = .copy
        case .openInMaps: self = .openInMaps
        case .openURL: self = .openURL
        }
    }

    var symbol: String {
        switch self {
        case .message: return "message.fill"
        case .iMessage: return "bubble.left.and.bubble.right.fill"
        default: return cardAction?.symbol ?? "circle"
        }
    }
}

extension ContactCard.FieldAction {
    /// 카드 바닥 안내 줄과 액션 이름
    var title: String {
        switch self {
        case .composeEmail: return "이메일 보내기"
        case .call: return "전화 걸기"
        case .copy: return "복사"
        case .openInMaps: return "지도에서 보기"
        case .openURL: return "열기"
        }
    }

    var symbol: String {
        switch self {
        case .composeEmail: return "envelope.fill"
        case .call: return "phone.fill"
        case .copy: return "doc.on.doc"
        case .openInMaps: return "map.fill"
        case .openURL: return "safari"
        }
    }
}

/// 전화 걸기 (연락처 액션 목록, 카드의 전화번호 항목(설정), `call 이름` 의 ↩). `tel:` 은 연속성 설정에 따라 FaceTime/iPhone 으로 연결된다 (SPEC F-07 [가정]).
@MainActor
final class CallAction: ItemAction {
    let id = "call"
    let title = "전화 걸기"
    let symbol = "phone.fill"
    let shortcutHint: String? = nil

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && item.payload[ContactPayload.dial] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try SchemeURL.open("tel", item.payload[ContactPayload.dial], failure: "전화를 걸 수 없습니다")
    }
}

/// ⌘↩ (연락처): 문자 보내기 (메시지 앱)
@MainActor
final class SendMessageAction: ItemAction {
    let id = "sms"
    let title = "문자 보내기"
    let symbol = "message.fill"
    let shortcutHint: String? = "⌘↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && item.payload[ContactPayload.dial] != nil
    }

    func perform(_ item: SearchItem) async throws {
        try SchemeURL.open("sms", item.payload[ContactPayload.dial], failure: "메시지 앱을 열 수 없습니다")
    }
}

/// ⌥↩ (연락처): 번호 복사 (하이픈 표기)
@MainActor
final class CopyPhoneNumberAction: ItemAction {
    let id = "copyNumber"
    let title = "번호 복사"
    let symbol = "doc.on.doc"
    let shortcutHint: String? = "⌥↩"

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && item.payload[ContactPayload.phone] != nil
    }

    func holdHint(for item: SearchItem) -> String? {
        item.payload[ContactPayload.phone].map(PhoneNumber.formatted)
    }

    func perform(_ item: SearchItem) async throws {
        guard let phone = item.payload[ContactPayload.phone] else { throw ActionError.failed("전화번호가 없습니다") }
        Pasteboard.copy(PhoneNumber.formatted(phone))
    }
}

/// 연락처 앱에서 보기 (`addressbook://<identifier>`). 카드에서는 ⌘↩.
/// 설정 `contactOpenerBundleID` 에 다른 앱(BusyContacts 등 `addressbook:` 을 처리하는 앱)을 고르면 그 앱으로 연다.
@MainActor
final class ShowInContactsAction: ItemAction {
    static let actionID = "showContact"
    /// 연락처를 여는 앱이 처리하는지 볼 때 쓰는 주소
    static let sampleURL = URL(string: "addressbook://")!
    let id = ShowInContactsAction.actionID
    let title = "연락처 앱에서 보기"
    let symbol = "person.crop.circle"
    let shortcutHint: String? = nil
    private let settings: IntegrationSettings
    private let opener: URLOpening

    init(settings: IntegrationSettings = .shared, opener: URLOpening = WorkspaceURLOpener.shared) {
        self.settings = settings
        self.opener = opener
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && item.payload[ContactPayload.contactID] != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let identifier = item.payload[ContactPayload.contactID],
              let encoded = identifier.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { throw ActionError.failed("연락처 앱을 열 수 없습니다") }
        let bundleID = settings.contactOpenerBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        try opener.open("addressbook:" + encoded, bundleID: bundleID.isEmpty ? nil : bundleID, failure: "연락처 앱을 열 수 없습니다")
    }
}

/// 이메일 보내기 (`email 이름` 의 ↩, 메일 주소가 있는 연락처의 액션 목록). 설정에 따라 기본 메일 앱(`mailto:`) 또는 Gmail 웹.
@MainActor
final class ComposeEmailAction: ItemAction {
    static let actionID = "composeEmail"
    let id = ComposeEmailAction.actionID
    let title = "이메일 보내기"
    let symbol = "envelope.fill"
    let shortcutHint: String? = nil
    private let settings: IntegrationSettings
    private let opener: URLOpening

    init(settings: IntegrationSettings = .shared, opener: URLOpening = WorkspaceURLOpener.shared) {
        self.settings = settings
        self.opener = opener
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && item.payload[ContactPayload.email] != nil
    }

    func holdHint(for item: SearchItem) -> String? { item.payload[ContactPayload.email] }

    func perform(_ item: SearchItem) async throws {
        let url = item.payload[ContactPayload.email].flatMap { EmailCompose.urlString(to: $0, composer: settings.emailComposer) }
        try opener.open(url, failure: "메일 앱을 열 수 없습니다")
    }
}

/// iMessage 보내기 (`im 이름` 의 ↩, 연락처 액션 목록). 줄의 번호가 있으면 번호로, 없으면 메일 주소로 (`imessage://`, 안 되면 `sms:`).
@MainActor
final class IMessageAction: ItemAction {
    static let actionID = "imessage"
    let id = IMessageAction.actionID
    let title = "iMessage 보내기"
    let symbol = "bubble.left.and.bubble.right.fill"
    let shortcutHint: String? = nil
    private let opener: URLOpening

    init(opener: URLOpening = WorkspaceURLOpener.shared) {
        self.opener = opener
    }

    static func target(of item: SearchItem) -> String? {
        item.payload[ContactPayload.dial] ?? item.payload[ContactPayload.email]
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && Self.target(of: item) != nil
    }

    func perform(_ item: SearchItem) async throws {
        guard let target = Self.target(of: item) else { throw ActionError.failed("번호나 메일 주소가 없습니다") }
        if let url = MessagesURL.iMessage(target).flatMap(URL.init(string:)), opener.open(url, bundleID: nil) { return }
        try opener.open(MessagesURL.sms(target), failure: "메시지 앱을 열 수 없습니다")
    }
}

/// 워크플로의 Contact Action 트리거 하나 (켜진 워크플로에서 찾는다)
struct ContactWorkflowTrigger: Equatable {
    let workflowID: String
    let workflowName: String
    let objectUID: String
}

/// 액션 목록 "워크플로로 보내기 ›": 켜진 워크플로의 Contact Action 트리거마다 하위 액션 (Alfred Contact Action 트리거 대응).
/// 트리거를 따라 체인을 돌린다 (`WorkflowEngine.runHotkey(objectUID:in:arg:)`, 인자는 줄의 번호 → 메일 주소 → 이름).
/// [가정] 트리거 객체 타입 이름은 `alfred.workflow.trigger.contact` (파서는 `.unsupported` 로 남기고, 여기서는 타입 이름만 본다).
@MainActor
final class ContactWorkflowMenuAction: ItemActionMenu {
    static let actionID = "contactWorkflows"
    static let triggerType = "alfred.workflow.trigger.contact"
    let id = ContactWorkflowMenuAction.actionID
    let title = "워크플로로 보내기"
    let symbol = "flowchart"
    let shortcutHint: String? = "›"
    private let triggers: @MainActor () -> [ContactWorkflowTrigger]
    private let run: @MainActor (ContactWorkflowTrigger, String) -> Void

    init(
        // 테스트 host 에서는 실제 워크플로(사용자 Alfred·톡톡 폴더)를 읽지 않는다: 연락처 액션 목록이 설치 환경에 따라 달라지지 않게
        triggers: @escaping @MainActor () -> [ContactWorkflowTrigger] = {
            ClipboardHistory.isHostingTests ? [] : ContactWorkflowMenuAction.enabledTriggers(in: .shared)
        },
        run: @escaping @MainActor (ContactWorkflowTrigger, String) -> Void = ContactWorkflowMenuAction.runInEngine
    ) {
        self.triggers = triggers
        self.run = run
    }

    func canHandle(_ item: SearchItem) -> Bool {
        item.kind == .contact && !triggers().isEmpty
    }

    func childActions(for item: SearchItem) -> [any ItemAction] {
        triggers().map { trigger in ContactWorkflowTriggerAction(trigger: trigger, run: run) }
    }

    /// 트리거가 하나뿐이면 그것을 돌린다 (여럿이면 하위 목록에서 고른다)
    func perform(_ item: SearchItem) async throws {
        let all = triggers()
        guard all.count == 1 else { throw ActionError.failed("→ 로 하위 목록을 열어 워크플로를 고르세요") }
        run(all[0], Self.argument(for: item))
    }

    /// 워크플로에 넘길 값: 번호(하이픈 표기) → 메일 주소 → 이름
    static func argument(for item: SearchItem) -> String {
        item.payload[ContactPayload.phone].map(PhoneNumber.formatted)
            ?? item.payload[ContactPayload.email]
            ?? item.payload[ContactPayload.name]
            ?? item.title
    }

    static func enabledTriggers(in store: WorkflowStore) -> [ContactWorkflowTrigger] {
        store.enabledWorkflows.flatMap { installed in
            installed.workflow.objects.filter { $0.type == triggerType }.map { object in
                ContactWorkflowTrigger(workflowID: installed.id, workflowName: installed.name, objectUID: object.uid)
            }
        }
    }

    static func runInEngine(_ trigger: ContactWorkflowTrigger, argument: String) {
        guard let workflow = WorkflowStore.shared.workflow(id: trigger.workflowID) else { return }
        WorkflowEngine.shared.runHotkey(objectUID: trigger.objectUID, in: workflow, arg: argument)
    }
}

/// "워크플로로 보내기" 의 하위 액션 하나
@MainActor
final class ContactWorkflowTriggerAction: ItemAction {
    let trigger: ContactWorkflowTrigger
    let id: String
    let title: String
    let symbol = "flowchart"
    let shortcutHint: String? = nil
    private let run: @MainActor (ContactWorkflowTrigger, String) -> Void

    init(trigger: ContactWorkflowTrigger, run: @escaping @MainActor (ContactWorkflowTrigger, String) -> Void) {
        self.trigger = trigger
        self.id = "contactWorkflow." + trigger.objectUID
        self.title = trigger.workflowName
        self.run = run
    }

    func canHandle(_ item: SearchItem) -> Bool { item.kind == .contact }

    func perform(_ item: SearchItem) async throws {
        run(trigger, ContactWorkflowMenuAction.argument(for: item))
    }
}

/// `scheme:value` URL 열기 공통 처리
@MainActor
enum SchemeURL {
    static func open(_ scheme: String, _ value: String?, failure: String) throws {
        guard let value, !value.isEmpty,
              let encoded = value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "\(scheme):\(encoded)")
        else { throw ActionError.failed(failure) }
        if !NSWorkspace.shared.open(url) {
            throw ActionError.failed(failure)
        }
    }
}
