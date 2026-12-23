import AppKit
import Observation
import Testing
import ToktokCore
@testable import Toktok

/// 드래그 휠 (F-30) 의 앱 계층: 설정 매핑, 드래그 페이스트보드 읽기, 휠 모델의 쪽·칸 판정.
@Suite("DragWheel")
@MainActor
struct DragWheelTests {
    private func makeSettings() -> DragWheelSettings {
        DragWheelSettings(defaults: TestSupport.makeDefaults("wheel").defaults)
    }

    // MARK: 설정

    @Test func defaultsFollowTangerineMapping() {
        let settings = makeSettings()
        #expect(settings.isEnabled)
        #expect(settings.convertModifier == .shift)
        #expect(settings.toolModifier == .command)
        #expect(settings.actionModifier == .control)
        #expect(settings.category(for: .shift) == .convert)
        #expect(settings.category(for: .command) == .tool)
        #expect(settings.category(for: .control) == .action)
        #expect(settings.category(for: .option) == nil)
        #expect(settings.modifier(for: .convert) == .shift)
        #expect(settings.jpegQuality == DragWheelSettings.defaultJPEGQuality)
        #expect(settings.ffmpegPath == DragWheelSettings.defaultFFmpegPath)
        #expect(settings.tapHoldLimit == 0.3)
        #expect(settings.tapConfig.releaseGrace == 0.3)
    }

    // MARK: 휠 탭 홀드 한도 (C-wheel-1)

    @Test func tapHoldLimitDefaultsToRE01ReleaseGrace() {
        let settings = makeSettings()
        #expect(DragWheelSettings.defaultTapHoldLimit == 0.3)
        #expect(DragWheelSettings.defaultTapHoldLimit == TapConfig().releaseGrace)
        #expect(settings.tapHoldLimit == DragWheelSettings.defaultTapHoldLimit)
        #expect(settings.tapConfig == TapConfig(releaseGrace: 0.3))
        #expect(DragWheelSettings.tapHoldLimitRange == 0.15...0.8)
    }

    @Test func tapHoldLimitIsSavedAndReadBack() {
        let suite = TestSupport.makeDefaults("wheel")
        defer { suite.cleanup() }
        let settings = DragWheelSettings(defaults: suite.defaults)
        settings.tapHoldLimit = 0.6
        #expect(settings.tapHoldLimit == 0.6)
        #expect(settings.tapConfig.releaseGrace == 0.6)
        #expect(suite.defaults.double(forKey: "wheel.tapHoldLimit") == 0.6)
        #expect(DragWheelSettings(defaults: suite.defaults).tapHoldLimit == 0.6)
    }

    /// PDF → 이미지 해상도: 기본 300, 선택지 72/144/300/600, 저장·복원, 선택지에 없는 저장값은 기본값 (tangerine-8)
    @Test func pdfRasterDPIDefaultsAndPersists() {
        let suite = TestSupport.makeDefaults("wheel")
        defer { suite.cleanup() }
        let settings = DragWheelSettings(defaults: suite.defaults)
        #expect(settings.pdfRasterDPI == 300)
        #expect(DragWheelSettings.pdfRasterDPIChoices == [72, 144, 300, 600])
        settings.pdfRasterDPI = 600
        #expect(suite.defaults.integer(forKey: "convert.pdfRasterDPI") == 600)
        #expect(DragWheelSettings(defaults: suite.defaults).pdfRasterDPI == 600)
        suite.defaults.set(250, forKey: "convert.pdfRasterDPI")
        #expect(DragWheelSettings(defaults: suite.defaults).pdfRasterDPI == 300)
        suite.defaults.set("abc", forKey: "convert.pdfRasterDPI")
        #expect(DragWheelSettings(defaults: suite.defaults).pdfRasterDPI == 300)
        #expect(abs(PDFEngine.scale(forDPI: 300) - 300.0 / 72.0) < 1e-9)
        #expect(PDFEngine.scale(forDPI: 144) == 2)
    }

    @Test func tapHoldLimitIsClampedWhenSetAndWhenRead() {
        let suite = TestSupport.makeDefaults("wheel")
        defer { suite.cleanup() }
        let settings = DragWheelSettings(defaults: suite.defaults)
        settings.tapHoldLimit = 5
        #expect(settings.tapHoldLimit == 0.8)
        #expect(suite.defaults.double(forKey: "wheel.tapHoldLimit") == 0.8)
        settings.tapHoldLimit = 0.01
        #expect(settings.tapHoldLimit == 0.15)
        settings.tapHoldLimit = -1
        #expect(settings.tapHoldLimit == 0.15)
        settings.tapHoldLimit = .nan
        #expect(settings.tapHoldLimit == 0.3)
        settings.tapHoldLimit = .infinity
        #expect(settings.tapHoldLimit == 0.3)
        // 범위 밖으로 저장된 값(손으로 고친 plist 등)도 읽을 때 맞춘다
        suite.defaults.set(3.0, forKey: "wheel.tapHoldLimit")
        #expect(DragWheelSettings(defaults: suite.defaults).tapHoldLimit == 0.8)
        suite.defaults.set(0.0, forKey: "wheel.tapHoldLimit")
        #expect(DragWheelSettings(defaults: suite.defaults).tapHoldLimit == 0.15)
        suite.defaults.set("abc", forKey: "wheel.tapHoldLimit")
        #expect(DragWheelSettings(defaults: suite.defaults).tapHoldLimit == 0.3)
    }

    @Test func tapHoldLimitChangeIsObservable() {
        let settings = makeSettings()
        var changed = false
        withObservationTracking {
            _ = settings.tapHoldLimit
        } onChange: {
            changed = true
        }
        settings.tapHoldLimit = 0.5
        #expect(changed)
    }

    @Test func wheelSectionSaysWhenAnotherInstanceOwnsGlobalInput() {
        // 맡은 인스턴스에서는 줄이 없다
        #expect(DragWheelSettingsSection.ownershipNotice(nil) == nil)
        let notice = DragWheelSettingsSection.ownershipNotice("다른 톡톡 인스턴스(pid 7)가 전역 입력·클립보드 기록을 맡고 있음 — 그쪽이 끝나면 이어받음")
        #expect(notice?.hasPrefix("다른 톡톡 인스턴스(pid 7)") == true)
        #expect(notice?.hasSuffix("이 인스턴스에서는 휠이 뜨지 않습니다.") == true)
    }

    @Test func tapHoldHintShowsCurrentLimit() {
        #expect(DragWheelSettingsSection.tapHoldHint(seconds: 0.3) == "드래그 중 수정키를 눌렀다 뗄 때(0.3초 안) 뜹니다. 더 오래 누르면 뜨지 않습니다.")
        #expect(DragWheelSettingsSection.tapHoldHint(seconds: 0.6).contains("(0.6초 안)"))
        // 슬라이더는 0.05 단위로 맞춘 값(0.35000000000000003 등)을 넣는다
        #expect(DragWheelSettingsSection.secondsText(0.05 * 7) == "0.35")
        #expect(DragWheelSettingsSection.secondsText(0.05 * 6) == "0.3")
        #expect(DragWheelSettingsSection.secondsText(0.8) == "0.8")
        #expect(DragWheelSettingsSection.secondsText(0.15) == "0.15")
    }

    @Test(arguments: ["홀드", "홀드 한도", "탭 홀드"])
    func holdLimitWordsFindDragWheelSection(query: String) {
        // "탭 홀드" 는 검색어가 아니라 요약 글("탭 홀드 한도")로 찾는다 (설정 창 사이드바)
        let first = SettingsSearch.results(for: query).first
        #expect(first?.page == .dragWheel, "\(query)")
        #expect(first?.section == .dragWheel, "\(query)")
    }

    @Test func doubleTapWordStillFindsTriggerFirst() {
        // 휠 홀드 한도 검색어를 넣어도 "탭" 은 런처 호출(더블 탭) 쪽이 먼저다
        #expect(SettingsSearch.results(for: "탭").first?.section == .trigger)
        #expect(SettingsSearch.results(for: "더블 탭").first?.section == .trigger)
    }

    @Test func duplicateModifierPrefersConvertThenTool() {
        let settings = makeSettings()
        settings.toolModifier = .shift
        #expect(settings.category(for: .shift) == .convert)
        #expect(settings.wheelModifiers == [.shift, .control])
        settings.convertModifier = .option
        #expect(settings.category(for: .shift) == .tool)
    }

    @Test func ffmpegAvailabilityFollowsPath() {
        let settings = makeSettings()
        settings.ffmpegPath = "/nonexistent/ffmpeg"
        #expect(settings.ffmpegURL == nil)
        #expect(settings.toolAvailability == .builtinOnly)
        settings.ffmpegPath = "/bin/ls"
        #expect(settings.ffmpegURL?.path == "/bin/ls")
        #expect(settings.toolAvailability.ffmpeg)
    }

    /// 미디어 도구(ffmpegURL)와 변환 백엔드·설정 표(FFmpegBackend → ToolLocator)가 같은 ffmpeg 를 본다
    @Test func ffmpegURLMatchesBackendLocator() throws {
        let settings = makeSettings()
        let backend = FFmpegBackend(settings: settings)
        for path in ["", "/bin/ls ", " /bin/ls", "/nonexistent/ffmpeg", "/bin/ls", "/bin"] {
            settings.ffmpegPath = path
            #expect(settings.ffmpegURL == backend.executable, "\(path)")
        }
        settings.ffmpegPath = "/bin/ls "
        #expect(settings.ffmpegURL?.path == "/bin/ls")
        settings.ffmpegPath = "/bin"
        #expect(settings.ffmpegURL == nil, "폴더는 실행 파일이 아니다")
        // 비워 두면 기본 위치에서 찾는다 (예전에는 늘 "ffmpeg 필요")
        settings.ffmpegPath = ""
        let found = ToolLocator.executable(named: ["ffmpeg"], override: "")
        #expect(settings.ffmpegURL == found)
        #expect(settings.toolAvailability.ffmpeg == (found != nil))
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let mkv = dir.appending(path: "clip.mkv")
        try Data().write(to: mkv)
        let reason = VideoGIFTool(settings: settings).blockingReason(for: [mkv], descriptors: FileDescriptor.descriptors(for: [mkv]))
        #expect(reason == (found == nil ? MediaToolEngine.ffmpegRequired : nil))
    }

    // MARK: 드래그 페이스트보드

    @Test func readsFileURLsFromPasteboardInOrderWithoutDuplicates() throws {
        let dir = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = dir.appending(path: "a.png")
        let b = dir.appending(path: "b.png")
        try Data().write(to: a)
        try Data().write(to: b)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.jaewoolee.toktok.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([b as NSURL, a as NSURL, b as NSURL, NSString(string: "텍스트")])
        let urls = DragMonitor.fileURLs(in: pasteboard)
        #expect(urls.map(\.lastPathComponent) == ["b.png", "a.png"])
    }

    @Test func ignoresPasteboardWithoutFileURLs() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.jaewoolee.toktok.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("https://example.com", forType: .string)
        pasteboard.writeObjects([URL(string: "https://example.com")! as NSURL])
        #expect(DragMonitor.fileURLs(in: pasteboard).isEmpty)
    }

    // MARK: 드래그 감시의 모니터 설치

    @Test func isolatedDragMonitorStartsWithoutEventMonitors() {
        let monitor = DragMonitor(installsEventMonitors: false)
        monitor.start()
        #expect(monitor.isRunning)
        #expect(monitor.monitorCount == 0)
        monitor.stop()
        #expect(!monitor.isRunning)
    }

    @Test func defaultDragMonitorInstallsAndRemovesEventMonitors() {
        // 동기 테스트라 모니터가 걸려 있는 동안 실제 마우스 이벤트는 처리되지 않는다
        let monitor = DragMonitor()
        #expect(monitor.installsEventMonitors)
        monitor.start()
        #expect(monitor.monitorCount >= 1)   // 로컬은 언제나, 전역은 권한에 따라
        monitor.stop()
        #expect(monitor.monitorCount == 0)
    }

    // MARK: 휠 모델

    private func items(_ count: Int) -> [WheelItem] {
        (0..<count).map { WheelItem(action: FakeFileAction(id: "fake.\($0)", title: "항목 \($0)"), files: [URL(fileURLWithPath: "/tmp/a.png")]) }
    }

    @Test func emptyWheelShowsMinimumDisc() {
        let model = WheelModel()
        model.configure(category: .convert, modifierSymbol: "⇧", files: [URL(fileURLWithPath: "/tmp/a.png")], items: [])
        #expect(model.isEmpty)
        #expect(model.discRadius == WheelModel.minimumDiscRadius)
        #expect(model.slot(atViewPoint: CGPoint(x: 100, y: 100), in: CGRect(x: 0, y: 0, width: 200, height: 200)) == nil)
        #expect(model.fileSummary == "a.png")
    }

    @Test func singleRingSlotsAndHitTest() {
        let model = WheelModel()
        let files = [URL(fileURLWithPath: "/tmp/a.png"), URL(fileURLWithPath: "/tmp/b.png"), URL(fileURLWithPath: "/tmp/c.png")]
        model.configure(category: .action, modifierSymbol: "⌃", files: files, items: items(4))
        #expect(model.layout.ringCounts == [4])
        #expect(model.slotItems.map(\.id) == ["fake.0", "fake.1", "fake.2", "fake.3"])
        #expect(!model.paging.hasMore)
        #expect(model.fileSummary == "a.png 외 2개")
        let side = model.panelSide
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        let r = CGFloat(WheelModel.geometry.holeRadius + WheelModel.geometry.ringThickness / 2)
        #expect(model.slot(atViewPoint: CGPoint(x: side / 2, y: side / 2 + r), in: bounds) == 0) // 12시
        #expect(model.slot(atViewPoint: CGPoint(x: side / 2 + r, y: side / 2), in: bounds) == 1) // 3시
        #expect(model.slot(atViewPoint: CGPoint(x: side / 2, y: side / 2), in: bounds) == nil)   // 구멍
        #expect(model.isOutside(viewPoint: CGPoint(x: 0, y: 0), in: bounds))
        #expect(!model.isOutside(viewPoint: CGPoint(x: side / 2 + r, y: side / 2), in: bounds))
    }

    @Test func twoRingsForSevenOrMore() {
        let model = WheelModel()
        model.configure(category: .tool, modifierSymbol: "⌘", files: [URL(fileURLWithPath: "/tmp/a.pdf")], items: items(9))
        #expect(model.layout.ringCounts == [5, 4])
        #expect(model.discRadius == WheelModel.geometry.outerRadius(ringCount: 2))
        #expect(model.item(atSlot: 8)?.id == "fake.8")
        #expect(model.item(atSlot: 9) == nil)
    }

    @Test func pagesBeyondEighteenWithMoreSlot() {
        let model = WheelModel()
        model.configure(category: .convert, modifierSymbol: "⇧", files: [URL(fileURLWithPath: "/tmp/a.png")], items: items(20))
        #expect(model.paging.pageCount == 2)
        #expect(model.slotItems.count == 18)
        #expect(model.item(atSlot: 17)?.isMore == true)
        #expect(model.item(atSlot: 16)?.id == "fake.16")
        model.nextPage()
        #expect(model.page == 1)
        #expect(model.slotItems.map(\.id) == ["fake.17", "fake.18", "fake.19", WheelItem.more.id])
        #expect(model.hoveredSlot == nil)
        model.nextPage()
        #expect(model.page == 0)
    }

    @Test func configureResetsPageAndBumpsPresentation() {
        let model = WheelModel()
        model.configure(category: .convert, modifierSymbol: "⇧", files: [], items: items(20))
        model.nextPage()
        let before = model.presentation
        model.configure(category: .tool, modifierSymbol: "⌘", files: [], items: items(3))
        #expect(model.page == 0)
        #expect(model.presentation == before + 1)
        #expect(model.categoryTitle == "도구")
    }

    @Test func groupSlotOpensChildrenWithBackSlotAndReturns() {
        let model = WheelModel()
        let file = URL(fileURLWithPath: "/tmp/photo.png")
        let group = FileActionGroup(
            id: "group", title: "이미지로 변환", symbol: "photo", category: .convert,
            members: [FakeFileAction(id: "a", title: "JPG"), FakeFileAction(id: "b", title: "PNG")]
        )
        let first = [WheelItem(action: group, files: [file])] + items(2)
        model.configure(category: .convert, modifierSymbol: "⇧", files: [file], items: first)
        #expect(model.slotItems.first?.isGroup == true)
        #expect(!model.isInGroup)
        #expect(model.centerTitle == "변환")

        model.enterGroup(model.slotItems[0])
        #expect(model.isInGroup)
        #expect(model.centerTitle == "이미지로 변환")
        #expect(model.slotItems.map(\.id) == ["wheel.back", "a", "b"])
        #expect(model.slotItems[0].isBack && !model.slotItems[0].isMore)

        model.goBack()
        #expect(!model.isInGroup)
        #expect(model.slotItems.map(\.id) == first.map(\.id))
        // 다시 띄우면 첫 단부터
        model.enterGroup(model.slotItems[0])
        model.configure(category: .convert, modifierSymbol: "⇧", files: [file], items: first)
        #expect(!model.isInGroup)
    }
}

/// 제목·기호만 있는 가짜 파일 액션
@MainActor
private final class FakeFileAction: FileAction {
    let id: String
    let title: String
    let symbol = "circle"
    let category: ActionCategory = .convert

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    func canHandle(_ urls: [URL]) -> Bool { !urls.isEmpty }
    func perform(_ urls: [URL]) async throws -> [URL] { [] }
}
