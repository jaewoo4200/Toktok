import AppKit
import SwiftUI
import ToktokCore
import UniformTypeIdentifiers

/// 설정 창의 "Alfred 워크플로" 섹션 내용. `Section("Alfred 워크플로") { WorkflowSettingsView(store:) }` 안에 들어가므로
/// 자체 Form/Section 없이 행(row)들만 돌려준다.
///
/// 행 순서: Alfred 폴더 상태 → 워크플로 목록(켜기, 아이콘, 키워드, 출처, 경고) + 설치 → 선택한 워크플로 상세(핫키 켜기/끄기와 충돌 표시 포함) →
/// 워크플로 설정(userconfigurationconfig) 폼 → 핫키 전체 스위치 → 스크립트 제한 시간 → 안내 문구.
struct WorkflowSettingsView: View {
    @Bindable var store: WorkflowStore
    /// 핫키 등록 상태·충돌 (등록은 AppDelegate 가 start 한 공용 인스턴스가 한다)
    let hotkeys: WorkflowHotkeyController

    /// 목록에서 고른 워크플로 ID. 다시 읽은 뒤 사라졌을 수 있으므로 쓸 때마다 `selectedWorkflow` 로 찾는다.
    @State private var selection: InstalledWorkflow.ID?

    init(store: WorkflowStore, hotkeys: WorkflowHotkeyController = .shared) {
        _store = Bindable(wrappedValue: store)
        self.hotkeys = hotkeys
    }

    var body: some View {
        Group {
            // 설정 검색·show(section:) 으로 스크롤할 자리. 행만 돌려주는 뷰라 Group 이 아니라 첫 행(VStack 하나)에 붙인다.
            folderStatusRow
                .id(SettingsSection.workflows)
            workflowListRow
            if let selected = selectedWorkflow {
                WorkflowDetailRow(store: store, workflow: selected, hotkeys: hotkeys) {
                    selection = nil
                }
                if !selected.workflow.userConfiguration.isEmpty {
                    configurationHeader(for: selected)
                    ForEach(Array(selected.workflow.userConfiguration.enumerated()), id: \.offset) { index, item in
                        WorkflowConfigurationRow(store: store, workflow: selected, item: item)
                            // 다른 워크플로로 바꾸면 입력란 상태를 새로 만든다
                            .id("\(selected.id)#\(index)")
                    }
                }
            }
            hotkeysRow
            timeoutRow
            Text("새로 발견된 워크플로는 꺼져 있습니다. 켠 워크플로의 키워드와 핫키만 동작합니다. 캐시/데이터 폴더: ~/Library/Caches/Toktok/Workflow Data, ~/Library/Application Support/Toktok/Workflow Data")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedWorkflow: InstalledWorkflow? {
        guard let selection else { return nil }
        return store.workflows.first { $0.id == selection }
    }

    // MARK: - 1. Alfred 폴더 상태

    private var folderStatusRow: some View {
        let folder = store.alfredWorkflowsFolder
        let exists = folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let isManual = store.alfredPreferencesPath != nil
        return VStack(alignment: .leading, spacing: 6) {
            if let folder {
                Label {
                    HStack(spacing: 6) {
                        Text((folder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        if isManual {
                            Text("직접 지정")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: exists ? "folder" : "questionmark.folder")
                }
                .foregroundStyle(exists ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.secondary)
                .help(exists ? folder.path : "\(folder.path) — 현재 없는 폴더입니다")
            } else {
                Label("Alfred 환경설정 폴더를 찾지 못했습니다", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button("폴더 지정…", action: chooseAlfredFolder)
                        .help("Alfred.alfredpreferences 또는 그 안의 workflows 폴더를 고릅니다")
                    Button("자동 감지") {
                        store.alfredPreferencesPath = nil
                    }
                    .help("Alfred 설정(prefs.json)과 기본 위치에서 폴더를 찾습니다")
                    .disabled(!isManual)
                    Spacer()
                    Button {
                        store.reload()
                    } label: {
                        Label("다시 읽기", systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            if !store.unreadableFolders.isEmpty {
                Label("info.plist 를 읽지 못한 폴더 \(store.unreadableFolders.count)개", systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .help(store.unreadableFolders.joined(separator: "\n"))
            }
            if let error = store.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    /// NSOpenPanel 로 Alfred 환경설정 폴더를 고른다. `.alfredpreferences` 자체나 그 안의 `workflows` 를 받고,
    /// 저장은 항상 `.alfredpreferences` 경로로 한다.
    private func chooseAlfredFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        // .alfredpreferences 가 패키지로 보일 때도 고르거나 안으로 들어갈 수 있게 한다
        panel.treatsFilePackagesAsDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.message = "Alfred 환경설정 폴더(.alfredpreferences)나 그 안의 workflows 폴더를 고르세요"
        if let current = store.alfredWorkflowsFolder?.deletingLastPathComponent().deletingLastPathComponent(),
           FileManager.default.fileExists(atPath: current.path) {
            panel.directoryURL = current
        } else {
            let alfredSupport = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Alfred", isDirectory: true)
            if FileManager.default.fileExists(atPath: alfredSupport.path) {
                panel.directoryURL = alfredSupport
            }
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let preferences = Self.preferencesFolder(for: url) else {
            WorkflowAlerts.show(
                "Alfred 환경설정 폴더가 아닙니다",
                informative: "\((url.path as NSString).abbreviatingWithTildeInPath) 에서 workflows 폴더를 찾지 못했습니다."
            )
            return
        }
        store.alfredPreferencesPath = (preferences.path as NSString).abbreviatingWithTildeInPath
    }

    /// 고른 폴더 → `.alfredpreferences` 폴더. `workflows` 를 골랐으면 그 부모, 아니면 그 폴더 자신(확장자가 맞거나 workflows 가 있을 때).
    private static func preferencesFolder(for url: URL) -> URL? {
        let folder = url.standardizedFileURL
        if folder.lastPathComponent == "workflows" {
            return folder.deletingLastPathComponent()
        }
        if folder.pathExtension.lowercased() == "alfredpreferences" {
            return folder
        }
        if FileManager.default.fileExists(atPath: folder.appendingPathComponent("workflows").path) {
            return folder
        }
        return nil
    }

    // MARK: - 2. 목록과 설치

    private var workflowListRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            List(selection: $selection) {
                ForEach(store.workflows) { workflow in
                    WorkflowListRow(store: store, workflow: workflow, hotkeys: hotkeys)
                }
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds()
            .frame(height: 220)
            .overlay {
                if store.workflows.isEmpty {
                    Text("워크플로가 없습니다")
                        .foregroundStyle(.secondary)
                }
            }
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button(action: installWorkflows) {
                        Label("설치…", systemImage: "square.and.arrow.down")
                    }
                    .help(".alfredworkflow 파일을 톡톡 폴더에 설치합니다")
                    Spacer()
                    Text("\(store.enabledWorkflows.count) / \(store.workflows.count) 켜짐")
                        .font(.footnote)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 2)
    }

    /// `.alfredworkflow` 를 골라 설치한다. 여러 개를 고를 수 있고, 마지막으로 설치한 것을 선택한다.
    private func installWorkflows() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [UTType(filenameExtension: "alfredworkflow"), UTType.zip].compactMap { $0 }
        panel.prompt = "설치"
        panel.message = "설치할 .alfredworkflow 파일을 고르세요"
        guard panel.runModal() == .OK else { return }
        var failures: [String] = []
        var lastInstalled: InstalledWorkflow.ID?
        for url in panel.urls {
            do {
                lastInstalled = try store.install(archive: url).id
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if let lastInstalled {
            selection = lastInstalled
        }
        if !failures.isEmpty {
            WorkflowAlerts.show("워크플로를 설치하지 못했습니다", informative: failures.joined(separator: "\n"))
        }
    }

    // MARK: - 4. 워크플로 설정 머리줄

    private func configurationHeader(for workflow: InstalledWorkflow) -> some View {
        HStack {
            Text("워크플로 설정")
                .font(.headline)
            Spacer()
            Button("기본값으로") {
                store.resetVariables(for: workflow)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(store.overrides(for: workflow).isEmpty)
            .help("이 워크플로에서 바꾼 설정 값을 모두 지웁니다")
        }
    }

    // MARK: - 5. 핫키 전체 스위치

    private var hotkeysRow: some View {
        // 관련 앱 규칙으로 지금은 빠져 있어도 그 앱이 앞에 오면 등록되는 것은 등록된 것으로 센다
        let registered = hotkeys.plan.entries.filter(\.isArmed).count
        let conflicts = hotkeys.plan.conflicts.count + hotkeys.registrationFailures.count
        return Toggle(isOn: $store.hotkeysEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("워크플로 핫키를 전역 단축키로 등록")
                    if store.hotkeysEnabled, registered > 0 {
                        Text("\(registered)개 등록됨")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if store.hotkeysEnabled, conflicts > 0 {
                        Text("⚠︎ 충돌 \(conflicts)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .help("같은 조합이 둘 이상이거나 macOS·앱 단축키와 겹칩니다. 워크플로를 골라 개별 핫키를 끌 수 있습니다")
                    }
                }
                // 같은 번들 ID 의 톡톡이 먼저 떠 있으면 핫키는 그쪽이 등록한다 (InstanceOwnership)
                if let ownership = InstanceOwnership.shared.statusText {
                    Label(ownership, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                Text("켠 워크플로의 Hotkey 트리거(⌥⌘K 등)를 눌러 체인을 실행합니다. 같은 조합이 둘이면 먼저 켠 쪽만(관련 앱으로 나눈 것은 앞 앱에 맞는 쪽), macOS 단축키와 겹치면 시스템이 먼저 가로챌 수 있습니다. 다른 앱(Alfred 등)이 같은 조합을 쓰는지는 알 수 없습니다. \"선택 텍스트\" 인자는 손쉬운 사용 권한이 필요합니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - 6. 제한 시간

    private var timeoutRow: some View {
        LabeledContent("스크립트 제한 시간") {
            HStack(spacing: 8) {
                Text(String(format: "%.0f s", store.scriptTimeout))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Stepper("스크립트 제한 시간", value: $store.scriptTimeout, in: 3...60, step: 1)
                    .labelsHidden()
            }
        }
    }
}

// MARK: - 목록 한 줄

/// 켜기 체크박스, 아이콘, 이름과 키워드, 미지원·핫키 상태, 출처 표식.
private struct WorkflowListRow: View {
    let store: WorkflowStore
    let workflow: InstalledWorkflow
    let hotkeys: WorkflowHotkeyController

    var body: some View {
        let keywords = WorkflowSummary.keywords(of: workflow, store: store)
        let unsupported = workflow.workflow.unsupportedObjectTypes
        let hotkeyCount = workflow.workflow.hotkeyTriggers.count
        let hotkeyEntries = hotkeys.plan.entries(workflowID: workflow.id)
        let registeredHotkeys = hotkeyEntries.filter(\.isArmed).count
        let hotkeyConflicts = hotkeyEntries.filter { $0.hasConflict || hotkeys.registrationFailures[$0.id] != nil }.count
        let disabledInAlfred = workflow.workflow.isDisabled
        HStack(spacing: 8) {
            Toggle("켜기", isOn: enabledBinding)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(disabledInAlfred)
                .help(disabledInAlfred ? "Alfred 에서 꺼 둔 워크플로라 켤 수 없습니다" : "켜면 이 워크플로의 키워드가 검색창에서 동작합니다")
            WorkflowIconView(path: workflow.iconPath, size: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(workflow.name)
                    .lineLimit(1)
                if !keywords.isEmpty {
                    Text(keywords.joined(separator: ", "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 6)
            if !unsupported.isEmpty {
                Text("⚠︎ 미지원 \(unsupported.count)")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("미지원 객체: \(unsupported.joined(separator: ", "))")
            }
            if hotkeyCount > 0 {
                Text(hotkeyConflicts > 0 ? "⚠︎ 핫키 \(registeredHotkeys)/\(hotkeyCount)" : "핫키 \(registeredHotkeys)/\(hotkeyCount)")
                    .font(.caption)
                    .foregroundStyle(hotkeyConflicts > 0 ? Color.orange : Color.secondary)
                    .help(
                        store.isEnabled(workflow)
                            ? (hotkeyConflicts > 0 ? "핫키 \(hotkeyConflicts)개가 다른 핫키나 macOS·앱 단축키와 겹칩니다. 골라서 끌 수 있습니다" : "등록된 핫키 / 전체 핫키")
                            : "워크플로를 켜면 핫키가 등록됩니다"
                    )
            }
            SourceBadge(source: workflow.source)
        }
        .padding(.vertical, 1)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { store.isEnabled(workflow) },
            set: { store.setEnabled($0, for: workflow) }
        )
    }
}

/// "Alfred" / "톡톡" 출처 표식 (런처 배지와 같은 캡슐)
private struct SourceBadge: View {
    let source: InstalledWorkflow.Source

    var body: some View {
        Text(source == .alfred ? "Alfred" : "톡톡")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(.fill.tertiary, in: .capsule)
            .help(source == .alfred ? "Alfred 환경설정 폴더에서 읽음 (파일은 건드리지 않습니다)" : "톡톡 폴더에 설치함")
    }
}

/// 워크플로 icon.png. 없거나 읽지 못하면 SF Symbol 로 대신한다. 파일은 행이 나타날 때 한 번 읽는다.
private struct WorkflowIconView: View {
    let path: String?
    let size: CGFloat

    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "shippingbox")
                    .font(.system(size: size * 0.7))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: path) {
            image = path.flatMap { NSImage(contentsOfFile: $0) }
        }
    }
}

// MARK: - 상세

/// 선택한 워크플로의 이름·버전·만든 이·설명·폴더, Finder 보기와 (톡톡 설치분) 삭제, 핫키 목록(켜기/끄기, 상태, 충돌), 미지원 객체 안내.
private struct WorkflowDetailRow: View {
    let store: WorkflowStore
    let workflow: InstalledWorkflow
    let hotkeys: WorkflowHotkeyController
    let onRemoved: () -> Void

    var body: some View {
        let info = workflow.workflow
        let unsupported = info.unsupportedObjectTypes
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                WorkflowIconView(path: workflow.iconPath, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(workflow.name)
                            .font(.headline)
                        SourceBadge(source: workflow.source)
                    }
                    let meta = WorkflowSummary.metaLine(of: info)
                    if !meta.isEmpty {
                        Text(meta)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if !info.description.isEmpty {
                Text(info.description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text((workflow.folder.path as NSString).abbreviatingWithTildeInPath)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(workflow.folder.path)
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([workflow.folder])
                    } label: {
                        Label("Finder에서 보기", systemImage: "folder")
                    }
                    if workflow.source == .toktok {
                        Button(role: .destructive, action: confirmUninstall) {
                            Label("삭제…", systemImage: "trash")
                        }
                        .help("워크플로 폴더를 휴지통으로 옮깁니다")
                    }
                    Spacer()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            if info.isDisabled {
                Label("Alfred 에서 꺼 둔 워크플로라 켤 수 없습니다", systemImage: "nosign")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            WorkflowHotkeyRows(store: store, workflow: workflow, hotkeys: hotkeys)
            WorkflowDebugControls(workflow: workflow)
            if !unsupported.isEmpty {
                Label {
                    Text("미지원 객체: \(unsupported.joined(separator: ", "))")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.footnote)
                .foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    /// 삭제 확인 → 휴지통. 실패하면 알린다.
    private func confirmUninstall() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(workflow.name)” 워크플로를 삭제할까요?"
        alert.informativeText = "워크플로 폴더를 휴지통으로 옮깁니다. 캐시·데이터 폴더는 남겨 둡니다."
        let deleteButton = alert.addButton(withTitle: "삭제")
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: "취소")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try store.uninstall(workflow)
            onRemoved()
        } catch {
            WorkflowAlerts.show("워크플로를 삭제하지 못했습니다", informative: error.localizedDescription)
        }
    }
}

// MARK: - 디버그 로그 (workflows-22)

/// 디버그 로그 켜기와 로그 창 열기
private struct WorkflowDebugControls: View {
    let workflow: InstalledWorkflow
    private let log = WorkflowDebugLog.shared

    var body: some View {
        HStack(spacing: 8) {
            Toggle("디버그 로그", isOn: Binding(
                get: { log.isEnabled(workflow.id) },
                set: { log.setEnabled($0, for: workflow.id) }
            ))
            .toggleStyle(.checkbox)
            .help("켜 둔 동안 이 워크플로의 객체별 입력·출력, stdout/stderr, 변수를 기록하고 스크립트의 alfred_debug 가 1 입니다 (앱을 다시 켜면 꺼짐)")
            Button("로그 보기…") {
                WorkflowDebugWindowController.shared.show(workflowID: workflow.id, name: workflow.name)
            }
            .controlSize(.small)
            Spacer()
        }
        .font(.footnote)
    }
}

// MARK: - 핫키 목록

/// 워크플로의 핫키 트리거마다 한 줄: 켜기 체크박스, 조합, 인자 종류, 등록 상태와 충돌 경고.
private struct WorkflowHotkeyRows: View {
    let store: WorkflowStore
    let workflow: InstalledWorkflow
    let hotkeys: WorkflowHotkeyController

    private var triggers: [(uid: String, trigger: AlfredHotkeyTrigger)] {
        workflow.workflow.hotkeyTriggers.compactMap { object in
            guard case .hotkey(let trigger) = object.config else { return nil }
            return (object.uid, trigger)
        }
    }

    var body: some View {
        let triggers = self.triggers
        if !triggers.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Label("핫키", systemImage: "keyboard")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                ForEach(triggers, id: \.uid) { entry in
                    row(uid: entry.uid, trigger: entry.trigger)
                }
                if !store.isEnabled(workflow) {
                    Text("워크플로를 켜면 핫키가 등록됩니다")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else if !store.hotkeysEnabled {
                    Text("워크플로 핫키 등록이 꺼져 있습니다 (아래 스위치)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(uid: String, trigger: AlfredHotkeyTrigger) -> some View {
        let id = HotkeyCandidate.id(workflowID: workflow.id, objectUID: uid)
        let entry = hotkeys.plan.entry(id: id)
        let combo = store.effectiveHotkeyCombo(id: id, trigger: trigger)
        return HStack(spacing: 8) {
            Toggle("핫키 켜기", isOn: Binding(
                get: { store.isHotkeyEnabled(id: id) },
                set: { store.setHotkeyEnabled($0, id: id) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(combo == nil)
            .help(combo != nil ? "끄면 이 핫키만 등록하지 않습니다" : "키가 없는 핫키 (오른쪽 칸을 눌러 조합을 정하세요)")
            // 키 조합 지정·변경 (workflows-9): 톡톡 설정에만 저장하고 info.plist 는 고치지 않는다. 녹화하는 동안 핫키 등록을 잠시 푼다.
            HotkeyRecorderField(
                hotkey: Binding(
                    get: { store.effectiveHotkeyCombo(id: id, trigger: trigger) },
                    set: { store.setHotkeyOverride($0, id: id, trigger: trigger) }
                ),
                defaultHotkey: trigger.combo
            ) { recording in
                // 녹화하는 동안 톡톡의 모든 전역 핫키(런처·클립보드·스니펫·Music·워크플로)를 잠시 푼다
                ToktokHotkeys.setRecording(recording)
            }
            .help(trigger.isConfigured ? "Alfred 에서 정한 조합: \(trigger.displayString)" : "Alfred 에서 키를 정하지 않은 핫키")
            Text(Self.argumentDescription(trigger))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            status(entry, id: id)
                .font(.caption)
        }
        .safeAreaInset(edge: .bottom, spacing: 2) {
            // 실제로 등록되는 핫키일 때만 (워크플로 켜짐·전체 스위치·이 핫키 체크)
            if let combo, store.isEnabled(workflow), store.hotkeysEnabled, store.isHotkeyEnabled(id: id),
               let warning = Self.toktokHotkeyConflict(combo) {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 다른 톡톡 핫키(런처 호출·클립보드 뷰어·스니펫 뷰어·Music)와 같은 조합이면 경고. 워크플로 핫키가 이겨 그 핫키가 등록되지 않는다.
    static func toktokHotkeyConflict(_ combo: HotkeyCombo) -> String? {
        // Music 핫키는 워크플로 핫키에 양보하지 않는다: 톡톡 안에서 먼저 등록한 쪽만 받는다
        let music = ToktokHotkeys.musicCombos(settings: .shared)
        if let other = music.first(where: { $0.combo == combo }) {
            return "⚠︎ \(other.name)와 같은 조합 — 톡톡 안에서는 먼저 등록한 쪽만 동작합니다"
        }
        // 런처 호출·클립보드 뷰어·스니펫 뷰어 핫키는 등록되는 워크플로 핫키에 양보한다
        let musicNames = Set(music.map(\.name))
        var others = ToktokHotkeys.activeCombos(excluding: .launcher).filter { !musicNames.contains($0.name) }
        if let launcher = SettingsStore.shared.launcherHotkey { others.append((ToktokHotkeyKind.launcher.name, launcher)) }
        guard let other = others.first(where: { $0.combo == combo }) else { return nil }
        return "⚠︎ \(other.name)와 같은 조합 — 이 워크플로 핫키가 먼저라 \(other.name)는 등록되지 않습니다"
    }

    @ViewBuilder
    private func status(_ entry: HotkeyPlanEntry?, id: String) -> some View {
        if let failure = hotkeys.registrationFailures[id] {
            Text("⚠︎ 등록 실패: \(failure)").foregroundStyle(.orange)
        } else if let entry {
            switch entry.status {
            case .registered:
                if let conflict = entry.systemConflict {
                    Text("⚠︎ \(conflict.kind == .system ? "macOS" : "앱") 단축키 ‘\(conflict.name)’ 과 겹침").foregroundStyle(.orange)
                        .help(conflict.kind == .system ? "시스템이 먼저 가로채 핫키가 오지 않을 수 있습니다" : "이 핫키가 그 앱의 단축키를 가로챕니다")
                } else if !entry.overlappingWith.isEmpty {
                    Text("⚠︎ ‘\(entry.overlappingWith.joined(separator: ", "))’ 와 같은 조합 (이쪽이 동작)").foregroundStyle(.orange)
                } else if entry.isSplitByApp {
                    Text("등록됨 · ‘\(entry.sharedWith.joined(separator: ", "))’ 와 앱별로 나뉨").foregroundStyle(.green)
                        .help("같은 조합을 관련 앱 규칙으로 나눠 씁니다. 앞 앱에 맞는 쪽이 등록됩니다")
                } else {
                    Text("등록됨").foregroundStyle(.green)
                }
            case .inactiveInFrontmostApp:
                let gate = Self.appGateDescription(entry.candidate.trigger)
                if !entry.overlappingWith.isEmpty {
                    Text("⚠︎ \(gate) · ‘\(entry.overlappingWith.joined(separator: ", "))’ 와 같은 조합").foregroundStyle(.orange)
                        .help("겹치는 앱에서는 먼저 온 쪽만 동작합니다")
                } else if entry.isSplitByApp {
                    Text("\(gate) · ‘\(entry.sharedWith.joined(separator: ", "))’ 와 앱별로 나뉨").foregroundStyle(.secondary)
                } else {
                    Text(gate).foregroundStyle(.secondary)
                }
            case .duplicate(_, let name):
                Text("⚠︎ ‘\(name)’ 와 같은 조합 (그쪽만 동작)").foregroundStyle(.orange)
            case .disabled:
                Text("꺼짐").foregroundStyle(.secondary)
            case .unconfigured:
                Text("").foregroundStyle(.secondary)
            case .unsupported(let reason):
                Text("⚠︎ \(reason)").foregroundStyle(.orange)
            }
        } else {
            Text("").foregroundStyle(.secondary)
        }
    }

    /// 관련 앱 규칙 때문에 지금은 등록하지 않은 핫키의 설명 (`.inactiveInFrontmostApp`)
    private static func appGateDescription(_ trigger: AlfredHotkeyTrigger) -> String {
        switch trigger.relatedAppsMode {
        case 1: trigger.relatedApps.isEmpty ? "지정한 앱이 없어 어디서도 동작하지 않음" : "지정한 앱이 앞에 있을 때만 등록"
        case 2: "지정한 앱이 앞에 없을 때만 등록"
        default: "지금 앞 앱에서는 등록하지 않음"
        }
    }

    private static func argumentDescription(_ trigger: AlfredHotkeyTrigger) -> String {
        var parts: [String] = []
        switch trigger.argumentKind {
        case .none: parts.append("인자 없음")
        case .selection: parts.append("선택 텍스트")
        case .clipboard: parts.append("클립보드")
        case .findPasteboard: parts.append("찾기 보드")
        case .text: parts.append("텍스트 “\(trigger.argumentText)”")
        }
        if trigger.relatedAppsMode == 1 { parts.append("지정 앱에서만") }
        if trigger.relatedAppsMode == 2 { parts.append("지정 앱 밖에서만") }
        if trigger.opensLauncher { parts.append("런처 열기") } else if !trigger.passesThroughToWorkflow { parts.append("모르는 동작 (실행 안 함)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 워크플로 설정 한 항목

/// `userconfigurationconfig` 항목 하나를 종류에 맞는 입력란으로 보여준다.
/// 현재 값 = 사용자가 바꾼 값 ?? 기본값. 기본값과 같아지면 덮어쓰기를 지운다.
private struct WorkflowConfigurationRow: View {
    let store: WorkflowStore
    let workflow: InstalledWorkflow
    let item: AlfredUserConfigurationItem

    var body: some View {
        // body 에서 직접 읽어 관찰 대상으로 등록한다
        let current = store.overrides(for: workflow)[item.variable] ?? item.defaultValue
        VStack(alignment: .leading, spacing: 4) {
            control(current: current)
            if !item.description.isEmpty {
                Text(item.description)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 1)
    }

    private var title: String {
        let name = item.label.isEmpty ? item.variable : item.label
        return item.isRequired ? "\(name) *" : name
    }

    @ViewBuilder
    private func control(current: String) -> some View {
        switch item.kind {
        case .textField, .unknown:
            TextField(title, text: value)
                .help(item.variable)
        case .textArea:
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                TextEditor(text: value)
                    .font(.body)
                    .frame(height: 60)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(.background.secondary, in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
            }
            .help(item.variable)
        case .checkbox:
            Toggle(title, isOn: checkboxBinding)
                .help(item.variable)
        case .popupButton:
            Picker(title, selection: value) {
                // 지금 값이 선택지에 없으면 그대로 보여 준다 (Picker 가 빈칸이 되지 않게)
                if !item.options.contains(where: { $0.value == current }) {
                    Text(current.isEmpty ? "(선택 안 함)" : current).tag(current)
                }
                ForEach(Array(item.options.enumerated()), id: \.offset) { _, option in
                    Text(option.label.isEmpty ? option.value : option.label).tag(option.value)
                }
            }
            .help(item.variable)
        case .slider:
            LabeledContent(title) {
                HStack(spacing: 10) {
                    Slider(value: sliderBinding, in: sliderRange)
                    Text(sliderText(sliderBinding.wrappedValue))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 40, alignment: .trailing)
                }
            }
            .help(item.variable)
        case .filePicker:
            LabeledContent(title) {
                HStack(spacing: 6) {
                    TextField(title, text: value, prompt: Text("경로"))
                        .labelsHidden()
                    Button("선택…", action: choosePath)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                }
            }
            .help(item.variable)
        }
    }

    // MARK: 값 바인딩

    private var value: Binding<String> {
        Binding(
            get: { store.overrides(for: workflow)[item.variable] ?? item.defaultValue },
            set: { write($0) }
        )
    }

    private func write(_ newValue: String) {
        store.setVariable(item.variable, value: newValue == item.defaultValue ? nil : newValue, for: workflow)
    }

    private var checkboxBinding: Binding<Bool> {
        Binding(
            get: { Self.isTruthy(value.wrappedValue) },
            set: { write($0 ? "1" : "0") }
        )
    }

    private static func isTruthy(_ text: String) -> Bool {
        ["1", "true", "yes", "on"].contains(text.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// 범위가 없으면 0…100. 위아래가 같거나 뒤집혀 있으면 1 만큼 넓힌다.
    private var sliderRange: ClosedRange<Double> {
        let lower = item.minValue ?? 0
        let upper = item.maxValue ?? 100
        return upper > lower ? lower...upper : lower...(lower + 1)
    }

    /// 범위 양 끝이 정수면 정수로 맞춘다
    private var sliderIsIntegral: Bool {
        sliderRange.lowerBound.rounded() == sliderRange.lowerBound && sliderRange.upperBound.rounded() == sliderRange.upperBound
    }

    private var sliderBinding: Binding<Double> {
        let range = sliderRange
        return Binding(
            get: {
                let number = Double(value.wrappedValue.trimmingCharacters(in: .whitespaces)) ?? range.lowerBound
                return min(max(number, range.lowerBound), range.upperBound)
            },
            set: { write(sliderText($0)) }
        )
    }

    private func sliderText(_ number: Double) -> String {
        sliderIsIntegral ? String(Int(number.rounded())) : String(format: "%.2f", number)
    }

    /// 파일이나 폴더를 골라 전체 경로로 기록한다 (스크립트가 `~` 를 펼치지 않으므로 줄이지 않는다).
    private func choosePath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "선택"
        panel.message = title
        let current = (value.wrappedValue as NSString).expandingTildeInPath
        if !current.isEmpty, FileManager.default.fileExists(atPath: current) {
            panel.directoryURL = URL(fileURLWithPath: current).deletingLastPathComponent()
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(url.path)
    }
}

// MARK: - 도우미

/// 목록과 상세가 함께 쓰는 요약 문자열
@MainActor
private enum WorkflowSummary {
    /// 키워드 (`{var:…}` 치환 뒤, 대소문자 무시 중복 제거, 등장 순)
    static func keywords(of workflow: InstalledWorkflow, store: WorkflowStore) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for binding in store.keywordBindings(of: workflow) where seen.insert(binding.keyword.lowercased()).inserted {
            result.append(binding.keyword)
        }
        return result
    }

    /// "버전 1.2 · 만든 이 X"
    static func metaLine(of workflow: AlfredWorkflow) -> String {
        var parts: [String] = []
        if !workflow.version.isEmpty { parts.append("버전 \(workflow.version)") }
        if !workflow.createdBy.isEmpty { parts.append("만든 이 \(workflow.createdBy)") }
        return parts.joined(separator: " · ")
    }
}

/// 간단한 경고 창
@MainActor
private enum WorkflowAlerts {
    static func show(_ message: String, informative: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = informative
        alert.addButton(withTitle: "확인")
        alert.runModal()
    }
}
