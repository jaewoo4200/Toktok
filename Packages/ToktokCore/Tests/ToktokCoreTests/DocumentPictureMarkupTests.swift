import Foundation
import Testing
@testable import ToktokCore

/// 문서 속 그림 자리에 표식을 넣는 순수 로직 (DOCX·ODT·RTF). 문서 조각은 모두 여기서 글로 만든다.
private let marker = PictureMarker(token: "TKPICTEST")

private func text(_ markup: PictureMarkup?) -> String {
    markup.map { String(decoding: $0.data, as: UTF8.self) } ?? "(nil)"
}

@Suite("그림 표식")
struct PictureMarkerTests {
    @Test func findsEachMarkerWithItsIndex() {
        let string = "앞\(marker.text(0))\(marker.text(12))뒤"
        let found = marker.matches(in: string)
        #expect(found.map(\.index) == [0, 12])
        #expect(found.map { (string as NSString).substring(with: $0.range) } == [marker.text(0), marker.text(12)])
    }

    @Test func survivesLowercasing() {
        #expect(marker.matches(in: marker.text(3).lowercased()).map(\.index) == [3])
    }

    @Test func freshMarkersDiffer() {
        #expect(PictureMarker().text(0) != PictureMarker().text(0))
    }
}

@Suite("그림 놓기")
struct PicturePlacementTests {
    private func picture(
        width: Double? = nil, height: Double? = nil, crop: PictureCrop = .none, turns: Int = 0
    ) -> EmbeddedPicture {
        EmbeddedPicture(source: .references(["a"]), width: width, height: height, crop: crop, quarterTurns: turns)
    }

    @Test func usesTheSizeWrittenInTheDocument() {
        let placed = PicturePlacement(picture(width: 90, height: 60), naturalWidth: 1800, naturalHeight: 1200)
        #expect(placed == PicturePlacement(visible: .full, width: 90, height: 60, quarterTurns: 0))
    }

    @Test func fillsInAMissingSideFromTheAspectRatio() {
        #expect(PicturePlacement(picture(width: 90), naturalWidth: 1800, naturalHeight: 1200).height == 60)
        #expect(PicturePlacement(picture(height: 60), naturalWidth: 1800, naturalHeight: 1200).width == 90)
        #expect(PicturePlacement(picture(), naturalWidth: 180, naturalHeight: 120).width == 180)
    }

    @Test func cropsByFractionAndByLength() {
        let uneven = PictureInsets(left: 0.125, top: 0.25, right: 0.375, bottom: 0.5)
        let byFraction = PicturePlacement(picture(crop: .fraction(uneven)), naturalWidth: 200, naturalHeight: 100)
        #expect(byFraction.visible == PictureRegion(x: 0.125, y: 0.25, width: 0.5, height: 0.25))
        #expect(byFraction.width == 100 && byFraction.height == 25)

        let lengths = PictureInsets(left: 25, top: 25, right: 75, bottom: 50)
        let byLength = PicturePlacement(picture(crop: .points(lengths)), naturalWidth: 200, naturalHeight: 100)
        #expect(byLength.visible == byFraction.visible)
    }

    @Test func ignoresCropsThatLeaveNothing() {
        let all = PictureInsets(left: 0.6, top: 0, right: 0.6, bottom: 0)
        #expect(PicturePlacement(picture(crop: .fraction(all)), naturalWidth: 10, naturalHeight: 10).visible == .full)
    }

    @Test func swapsTheBoxForQuarterTurns() {
        let placed = PicturePlacement(picture(width: 90, height: 60, turns: 1), naturalWidth: 9, naturalHeight: 6)
        #expect(placed.width == 60 && placed.height == 90 && placed.quarterTurns == 1)
    }
}

@Suite("DOCX 그림 자리")
struct WordPictureMarkupTests {
    /// 그림 하나 (본문 크기 180×120pt)
    private func drawing(_ id: String, extra: String = "", spPr: String = "", box: String = "inline") -> String {
        "<w:drawing><wp:\(box)><wp:extent cx=\"2286000\" cy=\"1524000\"/><a:graphic><a:graphicData><pic:pic><pic:blipFill>"
            + "<a:blip r:embed=\"\(id)\"/>\(extra)</pic:blipFill><pic:spPr>\(spPr)</pic:spPr></pic:pic></a:graphicData></a:graphic></wp:\(box)></w:drawing>"
    }

    private func run(_ body: String) -> String { "<w:r>\(body)</w:r>" }
    private func document(_ body: String) -> Data {
        Data("<?xml version=\"1.0\"?><w:document><w:body>\(body)</w:body></w:document>".utf8)
    }

    private func extract(_ body: String) -> PictureMarkup? { WordPictureMarkup.extract(from: document(body), marker: marker) }

    @Test func putsAMarkerRunTextBeforeTheDrawing() throws {
        let body = "<w:p>\(run("<w:t>앞</w:t>"))\(run(drawing("rId7")))</w:p>"
        let markup = try #require(extract(body))
        #expect(text(markup) == String(decoding: document(body), as: UTF8.self)
            .replacingOccurrences(of: "<w:drawing>", with: "<w:t>\(marker.text(0))</w:t><w:drawing>"))
        #expect(markup.pictures == [EmbeddedPicture(source: .references(["rId7"]), width: 180, height: 120)])
    }

    @Test func documentsWithoutPicturesAreLeftAlone() throws {
        let body = "<w:p>\(run("<w:t>글</w:t>"))</w:p>"
        let markup = try #require(extract(body))
        #expect(markup.pictures.isEmpty)
        #expect(markup.data == document(body))
    }

    @Test func readsCropAndRotation() throws {
        let markup = try #require(extract("<w:p>" + run(drawing(
            "rId1", extra: "<a:srcRect l=\"25000\" b=\"50000\"/>", spPr: "<a:xfrm rot=\"5400000\"><a:ext cx=\"1\" cy=\"1\"/></a:xfrm>"
        )) + "</w:p>"))
        #expect(markup.pictures[0].crop == .fraction(PictureInsets(left: 0.25, top: 0, right: 0, bottom: 0.5)))
        #expect(markup.pictures[0].quarterTurns == 1)
        #expect(markup.pictures[0].width == 180, "본문 크기는 wp:extent 를 쓴다")
    }

    /// 새 Word 는 같은 그림을 새 방식(Choice)과 옛 방식(Fallback)으로 두 번 적는다: 한 번만 넣는다
    @Test func countsAlternateContentOnce() throws {
        let old = "<w:pict><v:shape style=\"width:90pt;height:60pt\"><v:imagedata r:id=\"rId2\"/></v:shape></w:pict>"
        let both = "<mc:AlternateContent><mc:Choice>\(drawing("rId1", box: "anchor"))</mc:Choice><mc:Fallback>\(old)</mc:Fallback></mc:AlternateContent>"
        let markup = try #require(extract("<w:p>\(run(both))</w:p>"))
        #expect(markup.pictures.map(\.source) == [.references(["rId1"])])
        #expect(text(markup).contains("<w:t>\(marker.text(0))</w:t><mc:AlternateContent>"), "표식은 바깥 묶음 앞에 둔다")

        let onlyOld = "<mc:AlternateContent><mc:Choice><w:drawing><wp:inline/></w:drawing></mc:Choice><mc:Fallback>\(old)</mc:Fallback></mc:AlternateContent>"
        let fallback = try #require(extract("<w:p>\(run(onlyOld))</w:p>"))
        #expect(fallback.pictures == [EmbeddedPicture(source: .references(["rId2"]), width: 90, height: 60)])
    }

    @Test func findsPicturesInsideTextBoxes() throws {
        let inner = "<w:p>\(run(drawing("rId5")))\(run("<w:t>캡션</w:t>"))</w:p>"
        let box = "<w:drawing><wp:anchor><wp:extent cx=\"1\" cy=\"1\"/><wps:txbx><w:txbxContent>\(inner)</w:txbxContent></wps:txbx></wp:anchor></w:drawing>"
        let markup = try #require(extract("<w:p>\(run(box))</w:p>"))
        #expect(markup.pictures == [EmbeddedPicture(source: .references(["rId5"]), width: 180, height: 120)])
        #expect(text(markup).contains("<w:p><w:r><w:t>\(marker.text(0))</w:t><w:drawing><wp:inline>"))
    }

    @Test func skipsDeletedAndHiddenPictures() throws {
        let deleted = "<w:del>\(run(drawing("rId1")))</w:del><w:moveFrom>\(run(drawing("rId2")))</w:moveFrom>"
        let hidden = run("<w:rPr><w:vanish/></w:rPr>" + drawing("rId3"))
        let shown = run("<w:rPr><w:vanish w:val=\"0\"/></w:rPr>" + drawing("rId4"))
        let markup = try #require(extract("<w:p>\(deleted)\(hidden)\(shown)</w:p>"))
        #expect(markup.pictures.map(\.source) == [.references(["rId4"])])
    }

    @Test func linkedPicturesAndChartsAreListedAsUnsupported() throws {
        let linked = drawing("x").replacingOccurrences(of: "r:embed=\"x\"", with: "r:link=\"rId9\"")
        let chart = "<w:drawing><wp:inline><a:graphic><a:graphicData><c:chart r:id=\"rId3\"/></a:graphicData></a:graphic></wp:inline></w:drawing>"
        let markup = try #require(extract("<w:p>\(run(linked))\(run(chart))</w:p>"))
        #expect(markup.pictures.map(\.source) == [.unsupported, .unsupported])
    }

    /// 여러 그림을 묶은 도형: 그림마다 제 크기, 묶음보다 크면 묶음 안으로
    @Test func groupedPicturesKeepTheirOwnSizes() throws {
        func pic(_ id: String, _ cx: Int, _ cy: Int) -> String {
            "<pic:pic><pic:blipFill><a:blip r:embed=\"\(id)\"/></pic:blipFill><pic:spPr><a:xfrm><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm></pic:spPr></pic:pic>"
        }
        let group = "<w:drawing><wp:anchor><wp:extent cx=\"1270000\" cy=\"1270000\"/><wpg:wgp>\(pic("a", 635_000, 317_500))\(pic("b", 2_540_000, 1_270_000))</wpg:wgp></wp:anchor></w:drawing>"
        let markup = try #require(extract("<w:p>\(run(group))</w:p>"))
        #expect(markup.pictures == [
            EmbeddedPicture(source: .references(["a"]), width: 50, height: 25),
            EmbeddedPicture(source: .references(["b"]), width: 100, height: 50),
        ])
        #expect(text(markup).contains("<w:t>\(marker.text(0))</w:t><w:t>\(marker.text(1))</w:t><w:drawing>"))
    }

    /// 줄인 묶음: 자식 크기는 묶음 안 좌표라 ext/chExt 를 곱해야 한다. 겹친 묶음은 배율도 겹친다.
    @Test func groupScalesApplyToTheirPictures() throws {
        func scale(_ ext: Int, _ child: Int) -> String {
            "<wpg:grpSpPr><a:xfrm><a:ext cx=\"\(ext)\" cy=\"\(ext)\"/><a:chExt cx=\"\(child)\" cy=\"\(child)\"/></a:xfrm></wpg:grpSpPr>"
        }
        let pic = "<pic:pic><pic:blipFill><a:blip r:embed=\"a\"/></pic:blipFill><pic:spPr><a:xfrm><a:ext cx=\"1016000\" cy=\"508000\"/></a:xfrm></pic:spPr></pic:pic>"
        // 그림으로 채운 도형: 크기가 그림보다 먼저 적힌다
        let filled = "<wps:wsp><wps:spPr><a:xfrm flipV=\"1\"><a:ext cx=\"508000\" cy=\"508000\"/></a:xfrm><a:blipFill><a:blip r:embed=\"b\"/></a:blipFill></wps:spPr></wps:wsp>"
        let group = "<w:drawing><wp:anchor><wp:extent cx=\"12700000\" cy=\"12700000\"/><wpg:wgp>\(scale(500, 1000))<wpg:grpSp>\(scale(500, 1000))\(pic)</wpg:grpSp>\(filled)</wpg:wgp></wp:anchor></w:drawing>"
        let markup = try #require(extract("<w:p>\(run(group))</w:p>"))
        #expect(markup.pictures == [
            EmbeddedPicture(source: .references(["a"]), width: 20, height: 10),
            EmbeddedPicture(source: .references(["b"]), width: 20, height: 20, flipsVertically: true),
        ])
    }

    /// 옛 방식 묶음: 단위 없는 크기는 coordsize 기준 좌표다. 회전·뒤집기·자르기는 style 과 imagedata 에 적힌다.
    @Test func oldStyleGroupsUseTheirCoordinates() throws {
        let shape = "<v:shape style=\"width:1000;height:1000;rotation:90;flip:x\"><v:imagedata r:id=\"a\" cropleft=\"16384f\" croptop=\"0.5\"/></v:shape>"
        let nested = "<v:group style=\"width:1000;height:500\" coordsize=\"100,100\"><v:rect style=\"width:50;height:100\"><v:fill r:id=\"b\" type=\"frame\"/></v:rect></v:group>"
        let body = "<w:pict><v:group style=\"width:100pt;height:50pt\" coordsize=\"2000,1000\">\(shape)\(nested)</v:group></w:pict>"
        let markup = try #require(extract("<w:p>\(run(body))</w:p>"))
        #expect(markup.pictures == [
            EmbeddedPicture(
                source: .references(["a"]), width: 50, height: 50,
                crop: .fraction(PictureInsets(left: 0.25, top: 0.5, right: 0, bottom: 0)), quarterTurns: 1, flipsHorizontally: true
            ),
            EmbeddedPicture(source: .references(["b"]), width: 25, height: 25),
        ])
    }

    @Test func readsMirroredPictures() throws {
        let markup = try #require(extract("<w:p>" + run(drawing("a", spPr: "<a:xfrm rot=\"10800000\" flipH=\"1\"/>")) + "</w:p>"))
        #expect(markup.pictures[0].flipsHorizontally && !markup.pictures[0].flipsVertically && markup.pictures[0].quarterTurns == 2)
    }

    /// 새 차트는 Choice 에 차트, Fallback 에 그 그림이 있다: 그릴 수 있는 쪽을 쓴다
    @Test func chartsFallBackToTheirPicture() throws {
        let chart = "<w:drawing><wp:inline><a:graphic><a:graphicData><cx:chart r:id=\"c\"/></a:graphicData></a:graphic></wp:inline></w:drawing>"
        func both(_ fallback: String) -> String { "<mc:AlternateContent><mc:Choice>\(chart)</mc:Choice><mc:Fallback>\(fallback)</mc:Fallback></mc:AlternateContent>" }
        #expect(try #require(extract("<w:p>\(run(both(drawing("p"))))</w:p>")).pictures.map(\.source) == [.references(["p"])])
        #expect(try #require(extract("<w:p>\(run(both(chart)))</w:p>")).pictures.map(\.source) == [.unsupported], "같은 차트를 두 번 세지 않는다")
    }

    /// 편지 병합의 IF 필드: 명령 쪽 그림은 보이지 않고 결과 쪽 그림만 보인다
    @Test func skipsPicturesInFieldCodes() throws {
        func field(_ type: String) -> String { run("<w:fldChar w:fldCharType=\"\(type)\"/>") }
        let body = field("begin") + run(drawing("code")) + field("separate") + run(drawing("result")) + field("end") + run(drawing("after"))
        #expect(try #require(extract("<w:p>\(body)</w:p>")).pictures.map(\.source) == [.references(["result"]), .references(["after"])])
    }

    /// 닫히지 않은 필드: Word 도 AppKit 도 뒤의 본문을 보여 주므로 그 그림도 남는다
    @Test func unfinishedFieldsKeepTheFollowingPictures() throws {
        let begin = run("<w:fldChar w:fldCharType=\"begin\"/>") + run("<w:instrText>PAGE</w:instrText>")
        let markup = try #require(extract("<w:p>\(begin)</w:p><w:p>\(run(drawing("a")))</w:p>"))
        #expect(markup.pictures.map(\.source) == [.references(["a"])] && marker.matches(in: text(markup)).count == 1)
    }

    /// Choice 를 쓸 때는 거기서 그리지 못한 것을 모두 센다. 겹쳐 적힌 다른 갈래는 세지 않는다.
    @Test func countsWhatTheChosenAlternativeCannotDraw() throws {
        let chart = "<w:drawing><wp:inline><a:graphic><a:graphicData><c:chart r:id=\"c\"/></a:graphicData></a:graphic></wp:inline></w:drawing>"
        func both(_ choice: String, _ fallback: String) -> String {
            "<w:p>\(run("<mc:AlternateContent><mc:Choice>\(choice)</mc:Choice><mc:Fallback>\(fallback)</mc:Fallback></mc:AlternateContent>"))</w:p>"
        }
        func sources(_ body: String) throws -> [EmbeddedPicture.Source] { try #require(extract(body)).pictures.map(\.source) }
        #expect(try sources(both(drawing("a") + chart + chart, drawing("a"))) == [.references(["a"]), .unsupported, .unsupported])
        #expect(try sources(both(chart + chart, chart)) == [.unsupported, .unsupported])
        #expect(try sources(both("", chart)) == [.unsupported])
        // 갈래가 셋이면 그림이 든 첫 갈래만 쓴다
        let two = "<mc:AlternateContent><mc:Choice>\(drawing("a"))</mc:Choice><mc:Choice>\(drawing("b"))</mc:Choice><mc:Fallback>\(drawing("c"))</mc:Fallback></mc:AlternateContent>"
        #expect(try sources("<w:p>\(run(two))</w:p>") == [.references(["a"])])
        // 안쪽에서 빠진 것도 바깥에서 센다
        let nested = "<mc:AlternateContent><mc:Choice>\(chart)</mc:Choice></mc:AlternateContent>"
        #expect(try sources(both(drawing("a") + nested, "")) == [.references(["a"]), .unsupported])
    }

    /// 묶음 전체를 돌리거나 뒤집으면 안의 그림도 따라간다. 그림판(`lc:lockedCanvas`)도 묶음이다.
    @Test func groupsTurnAndFlipTheirPictures() throws {
        func group(_ name: String, _ xfrm: String, _ rotation: Int) -> String {
            "<w:drawing><wp:inline><wp:extent cx=\"1270000\" cy=\"1270000\"/><\(name)><a:grpSpPr><a:xfrm \(xfrm)><a:ext cx=\"500\" cy=\"500\"/><a:chExt cx=\"1000\" cy=\"1000\"/></a:xfrm></a:grpSpPr>"
                + "<pic:pic><a:blip r:embed=\"a\"/><pic:spPr><a:xfrm rot=\"\(rotation * 60_000)\"><a:ext cx=\"508000\" cy=\"254000\"/></a:xfrm></pic:spPr></pic:pic></\(name)></wp:inline></w:drawing>"
        }
        func picture(_ body: String) throws -> EmbeddedPicture { try #require(extract("<w:p>\(run(body))</w:p>")?.pictures.first) }
        #expect(try picture(group("wpg:wgp", "rot=\"5400000\"", 90)) == EmbeddedPicture(source: .references(["a"]), width: 20, height: 10, quarterTurns: 2))
        // 좌우로 뒤집힌 묶음 안에서 시계 방향 90° 는 반시계 방향이 된다
        #expect(try picture(group("wpg:wgp", "flipH=\"1\"", 90)) == EmbeddedPicture(source: .references(["a"]), width: 20, height: 10, quarterTurns: 3, flipsHorizontally: true))
        #expect(try picture(group("lc:lockedCanvas", "", 0)) == EmbeddedPicture(source: .references(["a"]), width: 20, height: 10))
    }

    /// 무늬로 깐 그림(`a:tile`)은 그리지 못한 것으로 센다. 아무것도 가리키지 않는 그림은 그림이 아니다.
    @Test func texturesAreCountedButEmptyReferencesAreNot() throws {
        let texture = "<w:drawing><wp:anchor><wps:wsp><wps:spPr><a:blipFill><a:blip r:embed=\"t\"/><a:tile/></a:blipFill></wps:spPr></wps:wsp></wp:anchor></w:drawing>"
        #expect(try #require(extract("<w:p>\(run(texture))</w:p>")).pictures.map(\.source) == [.unsupported])
        let empty = "<w:pict><v:shape style=\"width:10pt;height:10pt\"><v:imagedata croptop=\"-65520f\"/></v:shape></w:pict>"
        #expect(try #require(extract("<w:p>\(run(empty))</w:p>")).pictures.isEmpty)
        for linked in ["r:href=\"rId9\"", "src=\"바깥.png\""] {
            let body = "<w:pict><v:shape><v:imagedata \(linked)/></v:shape></w:pict>"
            #expect(try #require(extract("<w:p>\(run(body))</w:p>")).pictures.map(\.source) == [.unsupported])
        }
    }

    /// `pic:pic` 의 그림은 `a:tile` 이 있어도 그 그림이다. 그림 뒤에 깐 무늬는 그림이 아니다.
    @Test func tilesOfAPictureAreNotTextures() throws {
        let tiled = drawing("a", extra: "<a:srcRect/><a:tile tx=\"0\" ty=\"0\"/>")
        let backed = drawing("a", spPr: "<a:blipFill><a:blip r:embed=\"t\"/><a:tile/></a:blipFill>")
        for body in [tiled, backed] {
            #expect(try #require(extract("<w:p>\(run(body))</w:p>")).pictures == [EmbeddedPicture(source: .references(["a"]), width: 180, height: 120)])
        }
    }

    private func pic(_ id: String, _ width: Int, _ height: Int, fill: String = "", xfrm: String = "") -> String {
        "<pic:pic><pic:blipFill><a:blip r:embed=\"\(id)\"/>\(fill)</pic:blipFill><pic:spPr><a:xfrm \(xfrm)><a:ext cx=\"\(width * 12_700)\" cy=\"\(height * 12_700)\"/></a:xfrm></pic:spPr></pic:pic>"
    }

    private func group(_ width: Int, _ height: Int, xfrm: String = "", _ body: String) -> String {
        "<w:drawing><wp:inline><wp:extent cx=\"\(width * 12_700)\" cy=\"\(height * 12_700)\"/><wpg:wgp><wpg:grpSpPr><a:xfrm \(xfrm)/></wpg:grpSpPr>\(body)</wpg:wgp></wp:inline></w:drawing>"
    }

    /// 묶음 속 빈 그림(LibreOffice 는 파일을 잃은 그림을 이렇게 적는다)의 크기·회전·자르기가 앞 그림에 붙지 않는다
    @Test func emptyPicturesInAGroupLeaveTheOthersAlone() throws {
        let broken = pic("", 40, 80, fill: "<a:srcRect l=\"50000\"/>", xfrm: "rot=\"5400000\" flipH=\"1\"")
        let markup = try #require(extract("<w:p>\(run(group(200, 100, pic("a", 100, 50) + broken + pic("b", 60, 30))))</w:p>"))
        #expect(markup.pictures == [
            EmbeddedPicture(source: .references(["a"]), width: 100, height: 50), EmbeddedPicture(source: .references(["b"]), width: 60, height: 30),
        ])
    }

    /// 문서에 적힌 묶음의 크기는 돌리기 전 것이다: 90° 돌린 묶음의 그림을 줄이지 않는다
    @Test func turnedGroupsKeepTheirPictureSizes() throws {
        let turned = try #require(extract("<w:p>\(run(group(200, 100, xfrm: "rot=\"5400000\"", pic("a", 200, 100))))</w:p>"))
        #expect(turned.pictures == [EmbeddedPicture(source: .references(["a"]), width: 200, height: 100, quarterTurns: 1)])
        // 묶음 안에서 돌아간 그림은 옆으로 누운 채로 묶음에 들어가야 한다
        let inner = try #require(extract("<w:p>\(run(group(200, 100, pic("a", 200, 100, xfrm: "rot=\"5400000\""))))</w:p>"))
        #expect(inner.pictures == [EmbeddedPicture(source: .references(["a"]), width: 100, height: 50, quarterTurns: 1)])
        let old = "<w:pict><v:group style=\"width:200pt;height:100pt;rotation:90\" coordsize=\"200,100\"><v:shape style=\"width:200;height:100\"><v:imagedata r:id=\"a\"/></v:shape></v:group></w:pict>"
        #expect(try #require(extract("<w:p>\(run(old))</w:p>")).pictures == turned.pictures)
    }

    /// 묶음 안에서 갈래로 겹쳐 적은 그림도 한 번만 넣는다
    @Test func alternativesInsideAGroupAppearOnce() throws {
        func both(_ choice: String, _ fallback: String) -> String { "<mc:AlternateContent><mc:Choice>\(choice)</mc:Choice><mc:Fallback>\(fallback)</mc:Fallback></mc:AlternateContent>" }
        func sources(_ body: String) throws -> [EmbeddedPicture.Source] { try #require(extract("<w:p>\(run(group(500, 500, body)))</w:p>")).pictures.map(\.source) }
        let a = pic("a", 10, 10), b = pic("b", 10, 10), c = pic("c", 10, 10)
        #expect(try sources(a + both(b, b) + c) == ["a", "b", "c"].map { .references([$0]) })
        #expect(try sources(a + both("<w14:contentPart/>", b)) == ["a", "b"].map { .references([$0]) }, "그릴 수 있는 갈래를 쓴다")
        #expect(try sources(both(both(a, b) + b, c)) == ["a", "b"].map { .references([$0]) })
    }

    /// 표식을 놓을 수 없는 자리의 그림도 빠진 것으로 셀 수 있게 목록에는 남는다. 접두어 없는 문서도 읽는다.
    @Test func picturesOutsideRunsAreStillListed() throws {
        let markup = try #require(extract(drawing("a")))
        #expect(markup.pictures.count == 1 && marker.matches(in: text(markup)).isEmpty)

        let plain = "<document><p><r><drawing><inline/><blip embed=\"a\"/></drawing></r></p></document>"
        #expect(text(WordPictureMarkup.extract(from: Data(plain.utf8), marker: marker)).contains("<r><t>\(marker.text(0))</t><drawing>"))
    }

    @Test func commentsCDATAAndQuotedBracketsDoNotConfuseTheScanner() throws {
        let body = "<!-- <w:drawing> --><w:p w:x=\"a>b\"><![CDATA[<w:drawing>]]>\(run(drawing("rId1")))</w:p>"
        let markup = try #require(extract(body))
        #expect(markup.pictures.count == 1)
        #expect(text(markup).contains("<w:r><w:t>\(marker.text(0))</w:t><w:drawing>"))
    }

    @Test func brokenMarkupIsRefused() {
        #expect(WordPictureMarkup.extract(from: Data("<w:document><w:p>".utf8), marker: marker) == nil)
        #expect(WordPictureMarkup.extract(from: Data("<a></b>".utf8), marker: marker) == nil)
        #expect(WordPictureMarkup.extract(from: Data("<w:document attr=\"".utf8), marker: marker) == nil)
        #expect(WordPictureMarkup.extract(from: Data(), marker: marker) == nil)
    }
}

@Suite("ODT 그림 자리")
struct OpenDocumentPictureMarkupTests {
    private func image(_ href: String) -> String { "<draw:image xlink:href=\"\(href)\"/>" }
    private func frame(_ inner: String, _ attributes: String = "svg:width=\"2in\" svg:height=\"2.54cm\"") -> String {
        "<draw:frame \(attributes)>\(inner)</draw:frame>"
    }

    private func document(_ body: String, styles: String = "") -> Data {
        Data("<office:document-content><office:automatic-styles>\(styles)</office:automatic-styles><office:body><office:text>\(body)</office:text></office:body></office:document-content>".utf8)
    }

    private func extract(_ body: String, styles: String = "") -> PictureMarkup? {
        OpenDocumentPictureMarkup.extract(from: document(body, styles: styles), marker: marker)
    }

    @Test func putsTheMarkerInTheParagraphText() throws {
        let markup = try #require(extract("<text:p>앞 \(frame(image("Pictures/a.png")))뒤</text:p>"))
        #expect(text(markup).contains("앞 \(marker.text(0))<draw:frame"))
        #expect(markup.pictures == [EmbeddedPicture(source: .references(["Pictures/a.png"]), width: 144, height: 72)])
    }

    @Test func pageAnchoredFramesGetTheirOwnParagraph() throws {
        let markup = try #require(extract(frame(image("Pictures/a.png")) + "<text:p>글</text:p>"))
        #expect(text(markup).contains("<office:text><text:p>\(marker.text(0))</text:p><draw:frame"))
    }

    @Test func captionsAndLinksKeepTheirPictures() throws {
        let caption = frame("<draw:text-box><text:p>\(frame(image("Pictures/a.png")))그림 1</text:p></draw:text-box>", "svg:width=\"3in\"")
        let link = "<draw:a xlink:href=\"https://example.com\">\(frame(image("Pictures/b.png")))</draw:a>"
        let markup = try #require(extract("<text:p>\(caption)</text:p><text:p>\(link)</text:p>"))
        #expect(markup.pictures.map(\.source) == [.references(["Pictures/a.png"]), .references(["Pictures/b.png"])])
        #expect(text(markup).contains("<text:p>\(marker.text(0))<draw:frame"))
        #expect(text(markup).contains("<text:p>\(marker.text(1))<draw:a "))
    }

    /// 한 틀의 여러 `draw:image` 는 같은 그림의 다른 형식이다 (SVG + PNG)
    @Test func alternativeImagesAreOnePicture() throws {
        let markup = try #require(extract("<text:p>\(frame(image("Pictures/a.svg") + image("Pictures/a.png")))</text:p>"))
        #expect(markup.pictures.map(\.source) == [.references(["Pictures/a.svg", "Pictures/a.png"])])
    }

    @Test func readsClipAndRotation() throws {
        let styles = "<style:style style:name=\"fr1\" style:family=\"graphic\"><style:graphic-properties fo:clip=\"rect(0.5in, 0.25in, 0.125in, 1in)\" style:mirror=\"horizontal\"/></style:style>"
        let attributes = "draw:style-name=\"fr1\" svg:width=\"2in\" svg:height=\"1in\" draw:transform=\"rotate (1.5707963267949) translate (1in, 1in)\""
        let markup = try #require(extract("<text:p>\(frame(image("Pictures/a.png"), attributes))</text:p>", styles: styles))
        #expect(markup.pictures[0].crop == .points(PictureInsets(left: 72, top: 36, right: 18, bottom: 9)))
        #expect(markup.pictures[0].flipsHorizontally && !markup.pictures[0].flipsVertically)
        #expect(markup.pictures[0].quarterTurns == 3, "ODF 는 반시계, 여기서는 시계 방향으로 센다")
    }

    /// pandoc 은 너비 50% 를 상대 너비로 적고, svg:width 에는 본래 크기를 적는다
    @Test func readsRelativeWidth() throws {
        let markup = try #require(extract("<text:p>\(frame(image("Pictures/a.png"), "style:rel-width=\"50.0%\" svg:width=\"300pt\" svg:height=\"200pt\""))</text:p>"))
        #expect(markup.pictures == [EmbeddedPicture(source: .references(["Pictures/a.png"]), width: 300, height: 200, relativeWidth: 0.5)])
        #expect(markup.pictures.first?.isInTableCell == false)
        let cell = "<table:table><table:table-row><table:table-cell><text:p>\(frame(image("Pictures/a.png"), "style:rel-width=\"50%\""))</text:p></table:table-cell></table:table-row></table:table>"
        #expect(try #require(extract(cell)).pictures.first?.isInTableCell == true)
        let scaled = try #require(extract("<text:p>\(frame(image("Pictures/a.png"), "style:rel-width=\"scale\" svg:width=\"300pt\""))</text:p>"))
        #expect(scaled.pictures[0].relativeWidth == nil)
        // LibreOffice 의 캡션 달린 그림: 비율이 본문이 아니라 글상자 너비 기준이라 적힌 크기를 쓴다
        let captioned = frame("<draw:text-box><text:p>\(frame(image("Pictures/a.png"), "style:rel-width=\"100%\" svg:width=\"170pt\" svg:height=\"85pt\""))그림 1</text:p></draw:text-box>")
        #expect(try #require(extract("<text:p>\(captioned)</text:p>")).pictures == [EmbeddedPicture(source: .references(["Pictures/a.png"]), width: 170, height: 85)])
    }

    /// 각주·메모는 글도 결과에 나오지 않으니 세지 않는다. 그림으로 채운 도형은 그리지 못하므로 빠진 것으로 센다.
    @Test func countsFilledShapesButNotNotes() throws {
        let styles = "<style:style style:name=\"pic\"><style:graphic-properties draw:fill=\"bitmap\"/></style:style><style:style style:name=\"plain\"><style:graphic-properties draw:fill=\"none\" draw:fill-image-name=\"x\"/></style:style>"
        let picture = frame(image("Pictures/a.png"))
        let body = "<text:p><office:annotation><text:p>\(picture)</text:p></office:annotation><text:note><text:note-body><text:p>\(picture)</text:p></text:note-body></text:note>"
            + "<draw:custom-shape draw:style-name=\"pic\"/><draw:rect draw:style-name=\"plain\"/></text:p>"
        #expect(try #require(extract(body, styles: styles)).pictures.map(\.source) == [.unsupported])
    }

    @Test func skipsTrackedDeletionsAndDecodesEntities() throws {
        let tracked = "<text:tracked-changes><text:p>\(frame(image("Pictures/old.png")))</text:p></text:tracked-changes>"
        let markup = try #require(extract(tracked + "<text:p>\(frame(image("Pictures/a&amp;b&#49;.png")))</text:p>"))
        #expect(markup.pictures.map(\.source) == [.references(["Pictures/a&b1.png"])])
    }
}

@Suite("RTF 그림 자리")
struct RTFPictureMarkupTests {
    private let png = "89504e47"
    private var pngData: Data { Data([0x89, 0x50, 0x4E, 0x47]) }

    private func extract(_ body: String) -> PictureMarkup? {
        RTFPictureMarkup.extract(from: Data("{\\rtf1\\ansi \(body)}".utf8), marker: marker)
    }

    @Test func replacesThePictureGroupWithAMarkerGroup() throws {
        let markup = try #require(extract("앞\\b{\\pict\\pngblip\\picwgoal3600\\pichgoal2400\\picscalex50\\picscaley50 \(png)}뒤"))
        #expect(text(markup) == "{\\rtf1\\ansi 앞\\b{\\plain \(marker.text(0))}{}뒤}")
        #expect(markup.pictures == [EmbeddedPicture(source: .data(pngData), width: 90, height: 60)])
    }

    /// Word 는 새 그림(shppict)과 옛 프로그램용(nonshppict)을 나란히 적는다
    @Test func wordWritesEachPictureTwice() throws {
        let markup = try #require(extract("A{\\*\\shppict{\\pict{\\*\\blipuid 00ff}\\jpegblip\\picwgoal200\\pichgoal100 \(png)}}{\\nonshppict{\\pict\\wmetafile8 0100}}B"))
        #expect(markup.pictures == [EmbeddedPicture(source: .data(pngData), width: 10, height: 5)])
        #expect(text(markup).contains("A{\\plain \(marker.text(0))}{\\*\\shppict{}}{\\nonshppict{}}B"), "AppKit 이 버리는 묶음 바깥에 둔다")
    }

    @Test func floatingShapesUseTheShapeSize() throws {
        let shape = "{\\shp{\\*\\shpinst\\shpleft100\\shptop0\\shpright2100\\shpbottom1000{\\sp{\\sn pib}{\\sv {\\pict\\pngblip \(png)}}}}{\\shprslt{\\pict\\wmetafile8 01}}}"
        let markup = try #require(extract("A\(shape)B"))
        #expect(markup.pictures == [EmbeddedPicture(source: .data(pngData), width: 100, height: 50)])
        #expect(text(markup).contains("{\\shp{\\plain \(marker.text(0))}{\\*\\shpinst"))
    }

    /// LibreOffice 는 떠 있는 그림을 도형의 그림(pib)과 채우기(fillBlip)에 모두 적는다: 도형마다 하나만
    @Test func eachShapeHoldsOnePicture() throws {
        func property(_ name: String) -> String { "{\\sp{\\sn \(name)}{\\sv {\\pict\\pngblip \(png)}}}" }
        func shape(_ text: String = "") -> String { "{\\shp{\\*\\shpinst\\shpleft0\\shptop0\\shpright200\\shpbottom100\(property("pib"))\(property("fillBlip"))\(text)}}" }
        #expect(try #require(extract(shape() + shape())).pictures.count == 2)
        // 글상자 안의 그림은 그 도형의 그림과 따로다
        #expect(try #require(extract(shape("{\\shptxt {\\pict\\pngblip \(png)}}"))).pictures.count == 2)
    }

    private func property(_ name: String, _ value: String) -> String { "{\\sp{\\sn \(name)}{\\sv \(value)}}" }

    /// 떠 있는 그림의 자르기·회전·뒤집기는 도형 속성이다 (1/65536 단위). 그림보다 뒤에 적히기도 한다.
    @Test func shapePropertiesCropRotateAndFlip() throws {
        let pib = property("pib", "{\\pict\\pngblip\\piccropt0\\picwgoal4500\\pichgoal3000 \(png)}")
        let before = property("cropFromTop", "32768") + property("cropFromLeft", "16384") + pib + property("rotation", "5898240") + property("fFlipH", "1")
        let markup = try #require(extract("{\\shp{\\*\\shpinst\\shpleft0\\shptop0\\shpright2000\\shpbottom1000\(before)}}"))
        #expect(markup.pictures == [EmbeddedPicture(
            source: .data(pngData), width: 100, height: 50,
            crop: .fraction(PictureInsets(left: 0.25, top: 0.5, right: 0, bottom: 0)), quarterTurns: 1, flipsHorizontally: true
        )])
        // 글 속 그림은 \picprop 에 적는다
        let inline = try #require(extract("{\\pict{\\*\\picprop\(property("rotation", "-5898240"))}\\pngblip\\picwgoal200\\pichgoal100 \(png)}"))
        #expect(inline.pictures[0].quarterTurns == 3 && inline.pictures[0].width == 10)
    }

    /// 묶은 그림의 크기는 묶음 안 좌표다. 묶음의 옛 그림(shprslt)은 다시 세지 않는다.
    @Test func groupedShapesScaleTheirPictures() throws {
        func child(_ left: Int, _ right: Int) -> String {
            "{\\shp{\\*\\shpinst" + property("relLeft", "\(left)") + property("relRight", "\(right)") + property("relTop", "0") + property("relBottom", "2000")
                + property("pib", "{\\pict\\pngblip\\picwgoal4500\\pichgoal3000 \(png)}") + "}}"
        }
        let bounds = property("groupLeft", "0") + property("groupRight", "6000") + property("groupTop", "0") + property("groupBottom", "2000")
        let group = "{\\shpgrp{\\*\\shpinst\\shpleft0\\shptop0\\shpright3000\\shpbottom1000\(bounds)\(child(0, 2800))\(child(3200, 6000))}{\\shprslt{\\pict\\wmetafile8 01}}}"
        let markup = try #require(extract(group))
        #expect(markup.pictures.map(\.width) == [70, 70] && markup.pictures.map(\.height) == [50, 50])
    }

    /// 묶음 전체를 돌리거나 뒤집으면 안의 그림도 따라간다. 묶음의 속성은 그림보다 뒤에 적히기도 한다.
    @Test func groupsTurnAndFlipTheirPictures() throws {
        func child(_ extra: String = "") -> String { "{\\shp{\\*\\shpinst" + property("pib", "{\\pict\\pngblip \(png)}") + extra + "}}" }
        let quarter = property("rotation", "5898240"), mirror = property("fFlipH", "1")
        let first = try #require(extract("{\\shpgrp{\\*\\shpinst\(quarter)\(child())\(child(quarter))}}\(child())"))
        #expect(first.pictures.map(\.quarterTurns) == [1, 2, 0])
        let nested = try #require(extract("{\\shpgrp{\\*\\shpinst{\\shpgrp{\\*\\shpinst\(child(quarter))\(mirror)}}\(quarter)}}"))
        #expect(nested.pictures.map(\.quarterTurns) == [0] && nested.pictures[0].flipsHorizontally, "뒤집힌 묶음 안의 90° 는 반대로 돈다")
    }

    /// 묶음의 목적지는 첫 낱말뿐이다: 안쪽에 그림 묶음이 있는 묶음의 `\pict` 는 그림이 아니다 (겹쳐 바꾸다 죽던 것)
    @Test func pictureWordsAfterAnInnerGroupAreHarmless() throws {
        #expect(try #require(extract("hello {{\\pict}\\pict}\\par")).pictures.isEmpty)
        let markup = try #require(extract("{caption {\\pict\\pngblip \(png)}\\pict\\pngblip 00}after"))
        #expect(markup.pictures.count == 1 && text(markup).contains("caption") && text(markup).contains("after"))
        #expect(try #require(extract("{{\\*\\shppict{\\pict\\pngblip \(png)}}\\pict\\pngblip \(png)}")).pictures.count == 1)
    }

    /// 자리가 0×0 인 도형은 그림에 적힌 크기를 쓴다
    @Test func shapesWithoutAnAreaKeepThePictureSize() throws {
        let pib = property("pib", "{\\pict\\pngblip\\picwgoal4000\\pichgoal2000 \(png)}")
        let markup = try #require(extract("{\\shp{\\*\\shpinst\\shpleft0\\shptop0\\shpright0\\shpbottom0\(pib)}}"))
        #expect(markup.pictures == [EmbeddedPicture(source: .data(pngData), width: 200, height: 100)])
    }

    /// LibreOffice 는 묶은 그림의 `pib` 를 비워 두고 진짜 그림을 `fillBlip` 에 적는다. 그릴 수 없는 그림 뒤에 그릴 수 있는 것이 와도 그것을 쓴다.
    @Test func laterPicturesOfAShapeReplaceUnusableOnes() throws {
        let blip = property("fillBlip", "{\\pict\\pngblip \(png)}")
        for first in ["{\\pict\\pngblip\\picw0\\pich0 }", "{\\pict\\wmetafile8 01}"] {
            let markup = try #require(extract("{\\shp{\\*\\shpinst\\shpleft0\\shptop0\\shpright2000\\shpbottom1000\(property("pib", first))\(blip)}}"))
            #expect(markup.pictures == [EmbeddedPicture(source: .data(pngData), width: 100, height: 50)])
        }
        let unusable = try #require(extract("{\\shp{\\*\\shpinst\(property("pib", "{\\pict\\wmetafile8 01}"))}{\\shprslt{\\pict\\wmetafile8 01}}}"))
        #expect(unusable.pictures.map(\.source) == [.unsupported], "같은 그림을 두 번 세지 않는다")
        #expect(try #require(extract("{\\shp{\\*\\shpinst\(property("pib", "{\\pict\\picw0 }"))}}")).pictures.isEmpty, "빈 그림은 그림이 아니다")
    }

    /// Word 는 글상자를 `\shptxt` 와 옛 프로그램용 `\shprslt` 에 두 번 적는다
    @Test func textBoxPicturesAppearOnce() throws {
        let pict = "{\\pict\\pngblip\\picwgoal2000\\pichgoal1000 \(png)}"
        let box = "{\\shp{\\*\\shpinst\\shpleft0\\shptop0\\shpright4000\\shpbottom3000{\\shptxt \(pict)\\par}}{\\shprslt{\\*\\do{\\dptxbxtext \(pict)\\par}}}}"
        #expect(try #require(extract("\(box)\(pict)")).pictures.map(\.width) == [100, 100], "글상자 속 하나와 그 뒤의 본문 하나")
    }

    @Test func deeplyNestedGroupsDoNotOverflowTheStack() throws {
        let depth = 50_000
        let markup = extract(String(repeating: "{\\shpgrp", count: depth) + "{\\shp \(property("pib", "{\\pict\\pngblip \(png)}"))}" + String(repeating: "}", count: depth))
        #expect(markup?.pictures.count == 1)
    }

    /// RTF 는 줄바꿈을 아무 데나 넣을 수 있다
    @Test func lineBreaksInsidePropertiesAreIgnored() throws {
        let shape = "{\\shp{\\*\\shpinst" + property("rota\r\ntion", "589\n8240") + property("pib", "{\\pict\\pngblip \(png)}") + "}}"
        #expect(try #require(extract(shape)).pictures[0].quarterTurns == 1)
    }

    /// 사진 한 장(수 MB)도 금방 끝나야 한다: 16진수를 읽는 시간이 크기에 비례한다
    @Test(.timeLimit(.minutes(1))) func largePicturesAreReadInLinearTime() throws {
        let photo = String(repeating: "89504e47", count: 500_000)
        let started = ContinuousClock.now
        let markup = try #require(extract("{\\pict\\pngblip \(photo)}"))
        guard case .data(let data) = markup.pictures[0].source else { Issue.record("그림이 아니다"); return }
        #expect(data.count == 2_000_000)
        #expect(ContinuousClock.now - started < .seconds(15), "디버그 빌드 기준 넉넉한 상한")
    }

    @Test func embeddedObjectsPutTheMarkerOutside() throws {
        let markup = try #require(extract("A{\\object\\objemb{\\*\\objdata 0105}{\\result{\\pict\\pngblip \(png)}}}B"))
        #expect(text(markup).contains("A{\\plain \(marker.text(0))}{\\object"))
    }

    /// `\bin` 은 뒤따르는 바이트가 그대로 데이터다: 중괄호가 들어 있어도 묶음으로 세지 않는다
    @Test func binaryPicturesAreCutOutWhole() throws {
        var source = Data("{\\rtf1 A{\\pict\\pngblip\\bin6 ".utf8)
        source.append(contentsOf: [0x89, 0x7D, 0x7B, 0x5C, 0x00, 0xFF])
        source.append(Data("}B}".utf8))
        let markup = try #require(RTFPictureMarkup.extract(from: source, marker: marker))
        #expect(text(markup) == "{\\rtf1 A{\\plain \(marker.text(0))}{}B}")
        #expect(markup.pictures[0].source == .data(Data([0x89, 0x7D, 0x7B, 0x5C, 0x00, 0xFF])))
    }

    @Test func readsCropFromTheGoalSize() throws {
        let markup = try #require(extract("{\\pict\\pngblip\\picwgoal2000\\pichgoal1000\\piccropl500\\piccropt250 \(png)}"))
        #expect(markup.pictures[0].crop == .fraction(PictureInsets(left: 0.25, top: 0.25, right: 0, bottom: 0)))
        #expect(markup.pictures[0].width == 75 && markup.pictures[0].height == 37.5)
    }

    @Test func skipsHeadersBackgroundsAndHiddenPictures() throws {
        let pict = "{\\pict\\pngblip \(png)}"
        #expect(try #require(extract("A{\\footnote \(pict)}")).pictures.isEmpty, "각주는 글도 나오지 않는다")
        #expect(try #require(extract("{\\info{\\title T\(pict)}}A")).pictures.isEmpty, "문서 정보에 끼운 표식은 결과의 제목으로 옮겨 간다")
        let markup = try #require(extract("{\\header \(pict)}{\\*\\background{\\shp\(pict)}}{\\v \(pict)}{\\deleted \(pict)}{\\v\\v0 \(pict)}"))
        #expect(markup.pictures.count == 1)
        #expect(!text(markup).contains("pngblip"), "넣지 않는 그림도 AppKit 에 넘길 글에서는 뺀다")
    }

    @Test func oldMetafilesAreListedAsUnsupported() throws {
        let markup = try #require(extract("{\\pict\\wmetafile8\\picwgoal200\\pichgoal200 0100}{\\pict\\pngblip }"))
        #expect(markup.pictures.map(\.source) == [.unsupported], "데이터가 없는 것은 세지 않는다")
    }

    @Test func escapedBracesAndTrailingBytesAreFine() throws {
        let source = Data("{\\rtf1 \\{a\\} \\'7b{\\pict\\pngblip \(png)}}\u{0}\n}}".utf8)
        #expect(RTFPictureMarkup.extract(from: source, marker: marker)?.pictures.count == 1)
    }

    @Test func blankLinesBeforeTheDocumentAreFine() throws {
        #expect(RTFPictureMarkup.extract(from: Data("\r\n{\\rtf1 {\\pict\\pngblip \(png)}}".utf8), marker: marker)?.pictures.count == 1)
    }

    @Test func brokenRTFIsRefused() {
        #expect(RTFPictureMarkup.extract(from: Data("{\\rtf1 {\\pict\\pngblip 89".utf8), marker: marker) == nil)
        #expect(RTFPictureMarkup.extract(from: Data("{\\rtf1 {\\pict\\bin999999 a}}".utf8), marker: marker) == nil)
        #expect(RTFPictureMarkup.extract(from: Data("글".utf8), marker: marker) == nil)
    }
}

@Suite("바이트 고치기")
struct ByteEditsTests {
    /// 겹친 고치기가 들어와도 죽지 않고 앞의 것만 쓴다
    @Test func overlappingEditsAreSkipped() {
        var edits = ByteEdits()
        edits.replace(0..<6, with: "X")
        edits.replace(2..<4, with: "Y")
        edits.insert("Z", at: 8)
        #expect(edits.applied(to: Array("0123456789".utf8)) == Data("X67Z89".utf8))
    }
}
