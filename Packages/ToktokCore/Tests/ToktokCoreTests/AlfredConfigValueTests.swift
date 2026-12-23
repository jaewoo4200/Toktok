import Foundation
import Testing
@testable import ToktokCore

@Suite("AlfredConfigValue")
struct AlfredConfigValueTests {
    @Test func readsPlistTypesAndRoundTrips() throws {
        let plist = #"""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
          <key>keyword</key><string>todo</string>
          <key>argumenttype</key><integer>1</integer>
          <key>delay</key><real>0.5</real>
          <key>withspace</key><true/>
          <key>scopes</key><array><string>~/Documents</string></array>
          <key>nested</key><dict><key>n</key><integer>3</integer></dict>
          <key>when</key><date>2026-01-01T00:00:00Z</date>
        </dict></plist>
        """#
        let raw = try #require(try PropertyListSerialization.propertyList(from: Data(plist.utf8), format: nil) as? [String: Any])
        let values = AlfredConfigValue.dictionary(foundation: raw)
        #expect(values["keyword"] == .string("todo"))
        #expect(values["argumenttype"] == .number(1))
        #expect(values["delay"] == .number(0.5))
        #expect(values["withspace"] == .bool(true))
        #expect(values["scopes"] == .array([.string("~/Documents")]))
        #expect(values["nested"] == .dictionary(["n": .number(3)]))
        #expect(values["when"] == nil, "날짜는 읽지 않는다")

        let back = AlfredConfigValue.foundation(values)
        #expect(back["argumenttype"] as? Int == 1, "정수는 Int 로 돌아간다")
        #expect(back["delay"] as? Double == 0.5)
        #expect(back["withspace"] as? Bool == true)
        #expect((back["scopes"] as? [String]) == ["~/Documents"])
    }

    @Test func readsJSONBooleansAsBool() throws {
        let json = try #require(try JSONSerialization.jsonObject(with: Data(#"{"a": true, "b": 1, "c": 0}"#.utf8)) as? [String: Any])
        let values = AlfredConfigValue.dictionary(foundation: json)
        #expect(values["a"] == .bool(true))
        #expect(values["b"] == .number(1))
        #expect(values["c"] == .number(0))
    }
}
