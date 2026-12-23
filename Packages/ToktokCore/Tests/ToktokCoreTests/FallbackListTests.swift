import Foundation
import Testing
@testable import ToktokCore

@Suite("FallbackList")
struct FallbackListTests {
    private let engines = WebSearchEngine.defaults

    @Test func withoutSavedOrderUsesFallbackFlagsInTableOrder() {
        #expect(FallbackList.engines(order: nil, engines: engines).map(\.id) == ["naver", "google", "daum"])
        #expect(FallbackList.initialOrder(engines: engines) == ["naver", "google", "daum"])
    }

    @Test func savedOrderWinsAndSkipsMissingOrDisabledEngines() {
        var list = engines
        list[list.firstIndex { $0.id == "amazon" }!].isEnabled = false
        let order = ["wikipedia", "google", "gone", "amazon", "google"]
        #expect(FallbackList.engines(order: order, engines: list).map(\.id) == ["wikipedia", "google"])
        #expect(FallbackList.engines(order: [], engines: list).isEmpty)
    }

    @Test func togglingAndPruning() {
        var order = ["naver", "google"]
        order = FallbackList.setting("wikipedia", included: true, in: order)
        #expect(order == ["naver", "google", "wikipedia"])
        order = FallbackList.setting("naver", included: false, in: order)
        #expect(order == ["google", "wikipedia"])
        order = FallbackList.setting("google", included: true, in: order)
        #expect(order == ["wikipedia", "google"])
        let pruned = FallbackList.pruned(["google", "custom-gone", "workflow:x#y"], engines: engines)
        #expect(pruned == ["google", "workflow:x#y"])
    }
}

@Suite("OpenSearchDescription")
struct OpenSearchDescriptionTests {
    private let base = URL(string: "https://example.org/start/")!

    @Test func findsSearchLinkInHTML() {
        let html = """
        <html><head>
        <link rel="stylesheet" href="/a.css">
        <LINK type='application/opensearchdescription+xml' title="Example" rel='search' href='/opensearch.xml?x=1&amp;y=2'/>
        </head></html>
        """
        #expect(OpenSearchDescription.descriptionURL(inHTML: html, baseURL: base)?.absoluteString == "https://example.org/opensearch.xml?x=1&y=2")
        #expect(OpenSearchDescription.descriptionURL(inHTML: "<link rel=\"search\" href=\"/x\">", baseURL: base) == nil)
        #expect(OpenSearchDescription.descriptionURL(inHTML: "<p>없음</p>", baseURL: base) == nil)
    }

    @Test func parsesDescriptionXML() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/">
          <ShortName>Example Search</ShortName>
          <Url type="application/x-suggestions+json" template="https://example.org/suggest?q={searchTerms}"/>
          <Url type="text/html" method="get" template="https://example.org/search?q={searchTerms}&amp;page={startPage?}"/>
        </OpenSearchDescription>
        """
        let result = OpenSearchDescription.parse(Data(xml.utf8))
        #expect(result == .init(title: "Example Search", template: "https://example.org/search?q={query}&page="))
    }

    @Test func rejectsTemplatesWithRequiredExtraParameters() {
        #expect(OpenSearchDescription.toktokTemplate("https://x.test/?q={searchTerms}&n={count}") == nil)
        #expect(OpenSearchDescription.toktokTemplate("https://x.test/?q=static") == nil)
        #expect(OpenSearchDescription.toktokTemplate("https://x.test/{searchTerms}/{startIndex?}") == "https://x.test/{query}/")
        let noHTML = #"<OpenSearchDescription><ShortName>x</ShortName><Url type="application/rss+xml" template="https://x/?q={searchTerms}"/></OpenSearchDescription>"#
        #expect(OpenSearchDescription.parse(Data(noHTML.utf8)) == nil)
    }
}
