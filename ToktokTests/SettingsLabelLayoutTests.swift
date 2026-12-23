import AppKit
import SwiftUI
import Testing
@testable import Toktok

/// 설정 창 grouped Form 안의 짧은 입력 칸: 제목이 칸 옆에 한 번 더 그려져 칸이 좁아지지 않는지 (SETTINGS-2).
/// 창은 화면에 띄우지 않는다 (테두리 없는 창에 붙여 배치만 한다).
@Suite("SettingsLabelLayout")
@MainActor
struct SettingsLabelLayoutTests {
    /// grouped Form 에 넣어 배치한 뒤 편집 가능한 NSTextField 들의 (폭, 안내 글자)
    private func editableFields<Content: View>(_ content: Content) -> [(width: CGFloat, placeholder: String?)] {
        let hosting = NSHostingView(rootView: Form { content }.formStyle(.grouped))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 240), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
        defer { window.close() }
        var found: [(CGFloat, String?)] = []
        func visit(_ view: NSView) {
            if let field = view as? NSTextField, field.isEditable {
                found.append((field.bounds.width, field.placeholderString))
            }
            view.subviews.forEach(visit)
        }
        visit(hosting)
        return found
    }

    @Test func keywordFieldDrawsNoSecondTitleAndKeepsItsWidth() throws {
        let fields = editableFields(KeywordField(title: "앱 종료 (⌘↩ 강제 종료)", text: .constant(""), placeholder: "quit"))
        let field = try #require(fields.first, "입력 칸이 NSTextField 로 배치된다")
        #expect(fields.count == 1)
        #expect(field.placeholder == "quit", "기본 키워드는 칸 안의 흐린 안내로만 보인다")
        // frame(width: 140) 전체가 입력 칸이다 (제목이 옆에 그려지면 그 폭만큼 줄어든다)
        // (고치기 전에는 제목 "quit" 이 칸 옆에 그려져 111pt 로 줄었다)
        #expect(field.width >= 130, "칸 폭 \(field.width)")
    }
}

