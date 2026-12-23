import Foundation
import Testing
@testable import ToktokCore

/// 연락처 카드 모델: 항목 정렬·ID, 종류별 기본 액션, 걸러내기, 선택 이동 (SPEC F-07 카드)
@Suite("ContactCard")
struct ContactCardTests {
    typealias Field = ContactCard.Field

    /// 가짜 연락처: 전화 둘, 이메일 셋, 주소(두 줄), 생일, 웹, 소셜. 종류 순서와 다르게 넣는다.
    static func sample() -> ContactCard {
        ContactCard(
            name: "홍길동",
            detail: "활빈당 · 대표",
            fields: [
                Field(kind: .phone, label: "휴대전화", value: "010-1234-5678", actionValue: "01012345678",
                      searchKeys: PhoneNumber.searchKeys(for: "010-1234-5678")),
                Field(kind: .email, label: "집", value: "gildong@example.com"),
                Field(kind: .birthday, label: "생일", value: "1990년 5월 17일"),
                Field(kind: .email, label: "iCloud", value: "gil.dong@icloud.com"),
                Field(kind: .phone, label: "회사", value: "02-123-4567", actionValue: "021234567",
                      searchKeys: PhoneNumber.searchKeys(for: "02-123-4567")),
                Field(kind: .address, label: "집", value: "서울특별시 강남구 테헤란로 1\n대한민국", actionValue: "서울특별시 강남구 테헤란로 1 대한민국"),
                Field(kind: .email, label: "회사", value: "work@example.org"),
                Field(kind: .url, label: "홈페이지", value: "example.com", actionValue: "https://example.com"),
                Field(kind: .social, label: "Twitter", value: "@gildong", actionValue: "https://twitter.com/gildong"),
            ]
        )
    }

    @Test func fieldsAreOrderedByKindAndGetStableIDs() {
        let card = Self.sample()
        #expect(card.fields.map(\.kind) == [.email, .email, .email, .phone, .phone, .address, .birthday, .url, .social])
        #expect(card.fields.map(\.id) == ["email:0", "email:1", "email:2", "phone:0", "phone:1", "address:0", "birthday:0", "url:0", "social:0"])
        // 같은 종류 안에서는 넣은 순서
        #expect(card.fields.prefix(3).map(\.value) == ["gildong@example.com", "gil.dong@icloud.com", "work@example.org"])
        #expect(card.fields[3].value == "010-1234-5678")
        #expect(card.detail == "활빈당 · 대표")
    }

    @Test func emptyValuesAndBlankDetailAreDropped() {
        let card = ContactCard(name: "x", detail: "  ", fields: [
            Field(kind: .email, label: "집", value: "   "),
            Field(kind: .phone, label: "", value: "010-0000-0000"),
        ])
        #expect(card.fields.map(\.id) == ["phone:0"])
        #expect(card.detail == nil)
        #expect(!card.isEmpty)
        #expect(ContactCard(name: "y", fields: []).isEmpty)
    }

    @Test func lineCountFollowsNewlines() {
        let card = Self.sample()
        #expect(card.fields.first { $0.kind == .address }?.lineCount == 2)
        #expect(card.fields.first { $0.kind == .email }?.lineCount == 1)
        #expect(Field(kind: .address, label: "", value: "한 줄\n\n세 줄").lineCount == 3)
    }

    @Test(arguments: [
        (ContactCard.FieldKind.email, ContactCard.PhonePreference.copy, ContactCard.FieldAction.composeEmail),
        (.email, .call, .composeEmail),
        (.phone, .copy, .copy),
        (.phone, .call, .call),
        (.address, .copy, .openInMaps),
        (.birthday, .call, .copy),
        (.url, .copy, .openURL),
    ])
    func defaultActionFollowsKindAndPhonePreference(kind: ContactCard.FieldKind, phone: ContactCard.PhonePreference, expected: ContactCard.FieldAction) {
        let field = Field(kind: kind, label: "", value: "v", actionValue: "https://example.com")
        #expect(field.defaultAction(phone: phone) == expected)
    }

    @Test func socialOpensOnlyWithWebURL() {
        #expect(Field(kind: .social, label: "Twitter", value: "@a", actionValue: "https://twitter.com/a").defaultAction(phone: .copy) == .openURL)
        #expect(Field(kind: .social, label: "Game Center", value: "@a", actionValue: "").defaultAction(phone: .copy) == .copy)
        #expect(Field(kind: .social, label: "x", value: "@a", actionValue: "x-social://a").defaultAction(phone: .copy) == .copy)
    }

    @Test func webURLStringAddsSchemeWhenMissing() {
        #expect(ContactCard.webURLString("example.com") == "https://example.com")
        #expect(ContactCard.webURLString(" http://example.com/a ") == "http://example.com/a")
        #expect(ContactCard.webURLString("   ") == nil)
        #expect(ContactCard.isWebURL("HTTPS://x.y"))
        #expect(!ContactCard.isWebURL("mailto:a@b"))
    }

    // MARK: - 상태

    @Test func initialStateShowsAllFieldsWithFirstSelected() {
        let state = ContactCardState(card: Self.sample())
        #expect(state.visibleFields.count == 9)
        #expect(state.selectedIndex == 0)
        #expect(state.selectedField?.id == "email:0")
        #expect(state.selectedAction == .composeEmail)
        #expect(state.isFilterEmpty)
        #expect(state.visibleGroups.map { $0.count } == [3, 2, 1, 1, 1, 1])
    }

    @Test func emptyCardHasNoSelection() {
        var state = ContactCardState(card: ContactCard(name: "x", fields: []))
        #expect(state.selectedField == nil)
        #expect(state.selectedAction == nil)
        state.moveSelection(by: 1)
        #expect(state.selectedIndex == 0)
        #expect(state.visibleGroups.isEmpty)
    }

    @Test(arguments: [
        ("work", ["email:2"]),
        ("WORK", ["email:2"]),
        ("icloud", ["email:1"]),
        ("example", ["email:0", "email:2", "url:0"]),
        ("집", ["email:0", "address:0"]),
        ("ㅎㅅ", ["email:2", "phone:1"]),
        ("9941", []),
        ("1234", ["phone:0", "phone:1"]),
        ("010 1234", ["phone:0"]),
        ("+82 10-1234", ["phone:0"]),
        ("강남", ["address:0"]),
        ("1990", ["birthday:0"]),
        ("@gil", ["social:0"]),
        ("   ", ["email:0", "email:1", "email:2", "phone:0", "phone:1", "address:0", "birthday:0", "url:0", "social:0"]),
    ])
    func filterMatchesLabelValueDigitsAndChosung(filter: String, expected: [String]) {
        var state = ContactCardState(card: Self.sample())
        state.setFilter(filter)
        #expect(state.visibleFields.map(\.id) == expected)
        #expect(state.filter == filter)
    }

    @Test func filterKeepsSelectedFieldWhenStillVisibleOtherwiseFirst() {
        var state = ContactCardState(card: Self.sample())
        state.select(id: "phone:1")
        #expect(state.selectedField?.id == "phone:1")

        // 회사 번호는 "회사" 에 남는다 → 선택 유지 (보이는 목록에서의 위치는 바뀐다)
        state.setFilter("회사")
        #expect(state.visibleFields.map(\.id) == ["email:2", "phone:1"])
        #expect(state.selectedIndex == 1)
        #expect(state.selectedField?.id == "phone:1")

        // 사라지면 첫 항목
        state.setFilter("icloud")
        #expect(state.selectedField?.id == "email:1")
        #expect(state.selectedIndex == 0)

        // 아무것도 안 맞으면 선택 없음
        state.setFilter("없는글자")
        #expect(state.visibleFields.isEmpty)
        #expect(state.selectedField == nil)
        #expect(state.selectedAction == nil)

        // 지우면 전부 돌아오고 선택은 첫 항목
        state.setFilter("")
        #expect(state.visibleFields.count == 9)
        #expect(state.selectedIndex == 0)
    }

    @Test func clearingFilterKeepsChosenFieldInFullList() {
        var state = ContactCardState(card: Self.sample())
        state.setFilter("회사")
        state.moveSelection(by: 1)
        #expect(state.selectedField?.id == "phone:1")
        state.setFilter("")
        #expect(state.selectedField?.id == "phone:1")
        #expect(state.selectedIndex == 4)
    }

    @Test func moveSelectionClampsAndSurvivesOverflow() {
        var state = ContactCardState(card: Self.sample())
        state.moveSelection(by: -1)
        #expect(state.selectedIndex == 0)
        state.moveSelection(by: 2)
        #expect(state.selectedIndex == 2)
        state.moveSelection(by: Int.max)
        #expect(state.selectedIndex == 8)
        state.moveSelection(by: Int.min)
        #expect(state.selectedIndex == 0)
        state.select(100)
        #expect(state.selectedIndex == 8)
        state.select(-5)
        #expect(state.selectedIndex == 0)
    }

    @Test func selectByIDFailsForHiddenField() {
        var state = ContactCardState(card: Self.sample())
        state.setFilter("회사")
        let hidden = state.select(id: "email:0")
        #expect(!hidden)
        #expect(state.selectedField?.id == "email:2")
        let visible = state.select(id: "phone:1")
        #expect(visible)
        #expect(state.selectedField?.id == "phone:1")
    }

    @Test func phonePreferenceChangesSelectedAction() {
        var state = ContactCardState(card: Self.sample(), phonePreference: .call)
        state.select(id: "phone:0")
        #expect(state.selectedAction == .call)
        state.phonePreference = .copy
        #expect(state.selectedAction == .copy)
    }
}
