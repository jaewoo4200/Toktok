import Foundation
import ToktokCore

/// 워크플로 결과 항목(kind .other)의 payload 키. WorkflowProvider 가 채우고 WorkflowActions / WorkflowEngine 이 읽는다.
enum WorkflowPayload {
    /// InstalledWorkflow.id
    static let workflowID = "wf.workflow"
    /// 결과를 낸 입력 객체의 uid (연결을 따라갈 출발점)
    static let objectUID = "wf.object"
    /// 다음 객체에 넘길 인자 (배열이면 탭으로 이음)
    static let arg = "wf.arg"
    /// 인자 배열 JSON
    static let args = "wf.args"
    /// "0" 이면 ↩ 로 실행할 수 없음 (autocomplete 만 가능)
    static let valid = "wf.valid"
    /// 세션 변수 + 항목 변수 JSON
    static let variables = "wf.vars"
    /// 수정키별 변경값 JSON: {"cmd": {"arg": [...], "subtitle": "...", "valid": true, "variables": {...}}}
    static let mods = "wf.mods"
    static let copyText = "wf.copy"
    static let largeTypeText = "wf.largetype"
    static let quickLookURL = "wf.quicklook"
    /// 스크립트 필터 항목의 uid (학습용)
    static let itemUID = "wf.uid"
    /// "1" 이면 기본 검색의 키워드 접두 안내 줄 ("remi" → remind). ↩ 로 자동완성해도 학습에 남긴다.
    static let hint = "wf.hint"
    /// "1" 이면 클립보드·선택 텍스트로 시작한 흐름의 결과 (실행할 때 디버그 로그에 원문을 남기지 않는다)
    static let sensitive = "wf.sensitive"

    /// LauncherViewModel 이 읽는 공용 키 (Tab 자동완성, ↩ 무효)
    static let autocomplete = LauncherViewModel.autocompletePayloadKey
    static let invalid = LauncherViewModel.invalidPayloadKey

    /// payload 의 JSON 문자열 → 사전
    static func decodeDictionary(_ raw: String?) -> [String: String] {
        guard let raw, let data = raw.data(using: .utf8),
              let dictionary = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [:] }
        return dictionary
    }

    static func decodeList(_ raw: String?) -> [String]? {
        guard let raw, let data = raw.data(using: .utf8),
              let list = try? JSONSerialization.jsonObject(with: data) as? [String] else { return nil }
        return list
    }

    static func encode(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// 스크립트에 넘기는 환경 변수 (alfred_* + 워크플로 변수 + 세션 변수). Alfred 5.6 문서의 이름을 그대로 쓴다.
@MainActor
enum WorkflowEnvironment {
    static let alfredVersion = "5.6.2"
    static let alfredBuild = "2296"

    static func make(
        for workflow: InstalledWorkflow,
        store: WorkflowStore,
        keyword: String? = nil,
        sessionVariables: [String: String] = [:]
    ) -> [String: String] {
        var env: [String: String] = [:]
        // 워크플로 변수와 사용자 설정이 먼저, alfred_* 가 덮어쓴다 (스크립트가 alfred_* 를 흉내 내지 못하게)
        for (key, value) in store.resolvedVariables(for: workflow) { env[key] = value }
        // 세션 변수(스크립트 출력·항목·앞 객체가 정한 값)는 실행 방식을 바꾸는 이름을 덮어쓰지 못한다 (워크플로 작성자의 plist 변수는 그대로)
        for (key, value) in sessionVariables where !isProtected(key) { env[key] = value }

        let preferences = store.alfredWorkflowsFolder?.deletingLastPathComponent() ?? store.toktokWorkflowsFolder.deletingLastPathComponent()
        env["alfred_preferences"] = preferences.path
        env["alfred_preferences_localhash"] = ""
        env["alfred_theme"] = "alfred.theme.toktok"
        env["alfred_theme_background"] = "rgba(255,255,255,0.98)"
        env["alfred_theme_selection_background"] = "rgba(0,122,255,0.35)"
        env["alfred_theme_subtext"] = "0"
        env["alfred_version"] = alfredVersion
        env["alfred_version_build"] = alfredBuild
        env["alfred_workflow_bundleid"] = workflow.workflow.bundleID
        env["alfred_workflow_cache"] = store.cacheFolder(for: workflow).path
        env["alfred_workflow_data"] = store.dataFolder(for: workflow).path
        env["alfred_workflow_name"] = workflow.name
        env["alfred_workflow_version"] = workflow.workflow.version
        env["alfred_workflow_uid"] = workflow.folder.lastPathComponent
        env["alfred_workflow_description"] = workflow.workflow.description
        // 설정 창에서 이 워크플로의 디버그 로그를 켜 두면 "1" (Alfred 는 디버거가 열려 있을 때 1)
        env["alfred_debug"] = WorkflowDebugLog.shared.isEnabled(workflow.id) ? "1" : "0"
        if let keyword { env["alfred_workflow_keyword"] = keyword }
        env["toktok_version"] = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        return env
    }

    /// 세션 변수로 정할 수 없는 환경 변수 이름: 셸·인터프리터가 시작할 때 코드를 읽거나 실행 파일을 고르는 것들
    nonisolated static let protectedNames: Set<String> = [
        "PATH", "HOME", "SHELL", "USER", "TMPDIR", "IFS", "BASH_ENV", "ENV", "ZDOTDIR", "PROMPT_COMMAND", "SHELLOPTS", "BASHOPTS",
        "PYTHONPATH", "PYTHONHOME", "PYTHONSTARTUP", "PYTHONINSPECT", "PERL5LIB", "PERL5OPT", "PERLLIB", "RUBYOPT", "RUBYLIB",
        "NODE_OPTIONS", "NODE_PATH", "PHPRC", "PHP_INI_SCAN_DIR", "OSA_LIBRARY_PATH",
    ]

    /// 보호하는 이름인지 (`DYLD_*`·`LD_*` 와 `BASH_FUNC_*` 포함)
    nonisolated static func isProtected(_ name: String) -> Bool {
        protectedNames.contains(name) || name.hasPrefix("DYLD_") || name.hasPrefix("LD_") || name.hasPrefix("BASH_FUNC_")
    }
}
