import Foundation
import Testing
@testable import ToktokCore

@Suite("PhoneNumber")
struct PhoneNumberTests {
    @Test(arguments: [
        ("010-1234-5678", "01012345678"),
        ("+82 10-1234-5678", "+821012345678"),
        ("(02) 123-4567", "021234567"),
        ("010 1234 5678", "01012345678"),
        ("1588-1234", "15881234"),
        ("+1 (415) 555-2671", "+14155552671"),
        ("", ""),
        ("abc", ""),
        ("010-1234-5678+", "01012345678"),
    ])
    func normalizes(raw: String, expected: String) {
        #expect(PhoneNumber.normalize(raw) == expected)
    }

    @Test(arguments: [
        ("+82 10-1234-5678", "01012345678"),
        ("+82 010-1234-5678", "01012345678"),
        ("010-1234-5678", "01012345678"),
        ("+1 415 555 2671", "14155552671"),
    ])
    func localDigits(raw: String, expected: String) {
        #expect(PhoneNumber.localDigits(raw) == expected)
    }

    @Test(arguments: [
        ("01012345678", "010-1234-5678"),
        ("+82 10-1234-5678", "010-1234-5678"),
        ("0212345678", "02-1234-5678"),
        ("021234567", "02-123-4567"),
        ("0311234567", "031-123-4567"),
        ("15881234", "1588-1234"),
        ("+1 415 555 2671", "+1 415 555 2671"),
        ("123", "123"),
    ])
    func formats(raw: String, expected: String) {
        #expect(PhoneNumber.formatted(raw) == expected)
    }

    @Test func searchKeysAreDeduplicated() {
        #expect(PhoneNumber.searchKeys(for: "+82 10-1234-5678") == ["+821012345678", "01012345678", "010-1234-5678"])
        #expect(PhoneNumber.searchKeys(for: "010-1234-5678") == ["01012345678", "010-1234-5678"])
        #expect(PhoneNumber.searchKeys(for: "") == [])
    }

    @Test func dialString() {
        #expect(PhoneNumber.dialString("010-1234-5678") == "01012345678")
        #expect(PhoneNumber.dialString("+82 10 1234 5678") == "+821012345678")
        #expect(PhoneNumber.dialString("") == nil)
        #expect(PhoneNumber.dialString("+") == nil)
    }

    @Test(arguments: [("010", true), ("010-1234", true), ("+82 10", true), ("1234", true), ("홍길동", false), ("a1", false), ("-", false), ("", false)])
    func numericQuery(text: String, expected: Bool) {
        #expect(PhoneNumber.isNumericQuery(text) == expected)
    }
}
