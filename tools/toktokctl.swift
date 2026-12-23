// 개발용 제어 스크립트. 사용: swift tools/toktokctl.swift show | hide | query "텍스트" | snapshot /abs/path.png | probe "텍스트" /abs/report.txt
//   probe --diag "텍스트" /abs/report.txt [--why /abs/파일]: 파일 검색 단계별 진단 (몇 개가 어떤 이유로 빠졌는지, 그 파일은 어디서 빠졌는지)
//   key cmd+y down shift-tab esc wait:500 ...: 열린 런처 패널에 키 입력 (검증용). pagedown|pageup|home|end|right|left|cmd|opt|ctrl|none 도 됨
//   window settings|settings.<섹션>|stats|onboarding /abs/path.png: 설정·통계·시작 안내 창을 열어 스냅샷
//   wheel convert|tool|action /abs/파일...: 드래그 없이 그 파일들의 휠을 커서 자리에 클릭 메뉴로 띄운다 (DragWheelController)
//   wheel.activate <칸 번호>: 보이는 휠의 그 칸을 고른 것처럼 실행. wheel.snapshot /abs/path.png: 휠 PNG + 옆 .txt 에 칸 목록. wheel.hide: 닫기
//   끝까지 도는 확인은 tools/smoke.sh (Debug 인스턴스의 TOKTOK_PID 를 준다)
// 손쉬운 사용 권한 없이도 실행 중인 톡톡의 패널을 열고 닫을 수 있다 (AppDelegate.installDeveloperHooks).
// Debug 빌드의 톡톡만 받는다 (DeveloperHooks: 릴리스 빌드는 훅을 등록하지 않고, Debug 에서도 TOKTOK_DEV_HOOKS=0 이면 끈다).
// 결과 파일 경로는 임시 폴더(/tmp, $TMPDIR, /private/var/folders) 안만 받는다. 밖이면 톡톡이 쓰지 않고 로그만 남긴다.
// 톡톡이 여러 개 떠 있으면(여러 워크트리) `TOKTOK_PID=<pid>` 환경 변수로 하나만 지정한다. 없으면 모든 인스턴스가 반응한다.
import Foundation

let args = CommandLine.arguments.dropFirst()
guard let command = args.first else {
    print("usage: toktokctl show | hide | query <text> | snapshot <png path> | probe [--diag] <text> <report path> [--why <abs path>] | key <spec>... | window <name> <png path> | wheel <convert|tool|action> <file>... | wheel.activate <slot> | wheel.snapshot <png path> | wheel.hide")
    exit(2)
}
let center = DistributedNotificationCenter.default()
let targetPID = ProcessInfo.processInfo.environment["TOKTOK_PID"].flatMap { Int32($0) }
let prefix = "com.jaewoolee.toktok." + (targetPID.map { "\($0)." } ?? "")
switch command {
case "show", "hide", "wheel.hide":
    center.postNotificationName(Notification.Name(prefix + command), object: nil, userInfo: nil, deliverImmediately: true)
case "probe" where args.dropFirst().first == "--diag":
    // probe --diag <query> <report path> [--why <abs path>]: SpotlightDiagnostics 가 보고서를 쓴다
    var rest = Array(args.dropFirst(2))
    var why: String?
    if let flag = rest.firstIndex(of: "--why"), flag + 1 < rest.count {
        why = rest[flag + 1]
        rest.removeSubrange(flag...(flag + 1))
    }
    guard rest.count >= 2 else { print("usage: probe --diag <query> <report path> [--why <abs path>]"); exit(2) }
    var request: [String: String] = ["query": rest.dropLast().joined(separator: " "), "report": rest.last!]
    request["why"] = why
    let json = String(data: try! JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
    center.postNotificationName(Notification.Name(prefix + "diagnose"), object: json, userInfo: nil, deliverImmediately: true)
case "probe":
    // probe <query> <report path>: 창 없이 검색만 실행하고 결과를 파일로 쓴다
    guard args.count >= 3 else { print("usage: probe <query> <report path>"); exit(2) }
    let parts = Array(args.dropFirst())
    let payload = parts.dropLast().joined(separator: " ") + "|" + parts.last!
    center.postNotificationName(Notification.Name(prefix + "probe"), object: payload, userInfo: nil, deliverImmediately: true)
case "key":
    // key cmd+y down shift-tab esc wait:500 ...: 런처 패널에 키 입력을 넣는다 (손쉬운 사용 권한 불필요)
    guard args.count >= 2 else { print("usage: key <spec>..."); exit(2) }
    center.postNotificationName(Notification.Name(prefix + "key"), object: args.dropFirst().joined(separator: " "), userInfo: nil, deliverImmediately: true)
case "query", "snapshot", "window":
    guard args.count >= 2 else { print("missing argument"); exit(2) }
    // window <target> <png path> 는 "target|path" 로 합친다
    let payload = command == "window" && args.count >= 3
        ? args.dropFirst().first! + "|" + args.dropFirst(2).joined(separator: " ")
        : args.dropFirst().joined(separator: " ")
    center.postNotificationName(Notification.Name(prefix + command), object: payload, userInfo: nil, deliverImmediately: true)
case "wheel":
    // wheel <분류> <파일>...: "분류|/경로1|/경로2" (~ 는 톡톡이 펼친다)
    let parts = Array(args.dropFirst())
    guard parts.count >= 2, ["convert", "tool", "action"].contains(parts[0]) else { print("usage: wheel <convert|tool|action> <file>..."); exit(2) }
    center.postNotificationName(Notification.Name(prefix + "wheel"), object: parts.joined(separator: "|"), userInfo: nil, deliverImmediately: true)
case "wheel.activate", "wheel.snapshot":
    guard args.count >= 2 else { print("usage: \(command) <\(command == "wheel.activate" ? "slot" : "png path")>"); exit(2) }
    center.postNotificationName(Notification.Name(prefix + command), object: args.dropFirst().joined(separator: " "), userInfo: nil, deliverImmediately: true)
default:
    print("unknown command \(command)"); exit(2)
}
