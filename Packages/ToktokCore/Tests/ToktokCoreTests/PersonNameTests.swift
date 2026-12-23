import Foundation
import Testing
@testable import ToktokCore

@Suite("PersonName")
struct PersonNameTests {
    @Test func koreanNamesAreJoined() {
        #expect(PersonName.display(family: "홍", given: "길동") == "홍길동")
        #expect(PersonName.display(family: "남궁", given: "민수") == "남궁민수")
    }

    @Test func westernNamesAreGivenFirst() {
        #expect(PersonName.display(family: "Appleseed", given: "John") == "John Appleseed")
        #expect(PersonName.display(family: "Hong", given: "길동") == "길동 Hong")
    }

    @Test func singlePartNames() {
        #expect(PersonName.display(family: "홍", given: "") == "홍")
        #expect(PersonName.display(family: "", given: "Madonna") == "Madonna")
        #expect(PersonName.display(family: " ", given: " 길동 ") == "길동")
    }

    @Test func fallsBackToNicknameThenOrganization() {
        #expect(PersonName.display(family: "", given: "", nickname: "철수", organization: "회사") == "철수")
        #expect(PersonName.display(family: "", given: "", nickname: "", organization: "우리은행") == "우리은행")
        #expect(PersonName.display(family: "", given: "") == "")
    }
}
