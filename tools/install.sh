#!/bin/zsh
# 톡톡을 Release 구성으로 빌드해 /Applications/Toktok.app 에 설치하고 다시 실행한다.
#
#   zsh tools/install.sh                     빌드 → 실행 중인 톡톡 종료 → 교체 → 실행
#   zsh tools/install.sh --bump              빌드 번호(CURRENT_PROJECT_VERSION) +1 후 설치
#   zsh tools/install.sh --version 0.3.0     표시 버전(MARKETING_VERSION) 지정 후 설치 (보통 --bump 와 같이)
#   zsh tools/install.sh --no-launch         설치만 하고 실행하지 않음
#   zsh tools/install.sh --dest ~/Applications   다른 폴더에 설치
#
# 설정(UserDefaults com.jaewoolee.toktok), 학습·통계·클립보드 기록(~/Library/Application Support/Toktok), 로그(~/Library/Logs/Toktok)는
# 앱 밖에 있으므로 교체해도 그대로 남는다. 서명은 Apple Development 인증서(팀 ID 는 Local.xcconfig 의 DEVELOPMENT_TEAM)라 Debug 빌드와
# 같은 앱으로 식별되고, 손쉬운 사용 등 권한도 이어진다 (README "처음 실행할 때" 참고).
# --bump/--version 은 project.yml 을 고친다 (커밋은 직접).

set -euo pipefail

ROOT=${0:A:h:h}
cd "$ROOT"
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

BUNDLE_ID=com.jaewoolee.toktok
LOCAL_XCCONFIG=$ROOT/Local.xcconfig
DEST_DIR=/Applications
LAUNCH=1
BUMP=0
NEW_VERSION=""
LOG_FILE=$HOME/Library/Logs/Toktok/toktok.log
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

step() { print -P "%F{cyan}==>%f $*"; }
note() { print "    $*"; }
fail() { print -u2 -P "%F{red}톡톡 설치 실패:%f $*"; exit 1; }

while (( $# > 0 )); do
    case $1 in
        --bump) BUMP=1 ;;
        --version) shift; NEW_VERSION=${1:-} ;;
        --version=*) NEW_VERSION=${1#--version=} ;;
        --no-launch) LAUNCH=0 ;;
        --dest) shift; DEST_DIR=${1:-} ;;
        --dest=*) DEST_DIR=${1#--dest=} ;;
        -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) fail "모르는 옵션: $1 (--help 참고)" ;;
    esac
    shift
done
[[ -n $DEST_DIR && -d $DEST_DIR ]] || fail "설치 폴더가 없습니다: $DEST_DIR"
DEST_DIR=${DEST_DIR:A}
DEST=$DEST_DIR/Toktok.app

# MARK: 1. 버전

if [[ -n $NEW_VERSION ]]; then
    [[ $NEW_VERSION =~ '^[0-9]+\.[0-9]+(\.[0-9]+)?$' ]] || fail "버전 형식은 X.Y 또는 X.Y.Z: $NEW_VERSION"
    sed -i '' -E "s/^( *MARKETING_VERSION: ).*/\1\"$NEW_VERSION\"/" project.yml
fi
if (( BUMP )); then
    current=$(sed -n -E 's/^ *CURRENT_PROJECT_VERSION: "?([0-9]+)"?.*/\1/p' project.yml | head -1)
    [[ -n $current ]] || fail "project.yml 에서 CURRENT_PROJECT_VERSION 을 찾지 못했습니다"
    sed -i '' -E "s/^( *CURRENT_PROJECT_VERSION: ).*/\1\"$((current + 1))\"/" project.yml
fi
marketing=$(sed -n -E 's/^ *MARKETING_VERSION: "?([0-9.]+)"?.*/\1/p' project.yml | head -1)
build=$(sed -n -E 's/^ *CURRENT_PROJECT_VERSION: "?([0-9]+)"?.*/\1/p' project.yml | head -1)
step "톡톡 $marketing ($build) Release 빌드"

# MARK: 2. 빌드

command -v xcodegen >/dev/null || fail "xcodegen 이 없습니다 (brew install xcodegen)"
[[ -f $LOCAL_XCCONFIG ]] || fail "Local.xcconfig 이 없습니다. cp Local.xcconfig.example Local.xcconfig 후 DEVELOPMENT_TEAM 을 채우세요 (README '요구 사항')"
TEAM_ID=$(sed -n -E 's/^[[:space:]]*DEVELOPMENT_TEAM[[:space:]]*=[[:space:]]*([A-Z0-9]+).*/\1/p' "$LOCAL_XCCONFIG" | head -1)
[[ -n $TEAM_ID ]] || fail "Local.xcconfig 에 DEVELOPMENT_TEAM 이 없습니다 (Local.xcconfig.example 참고)"
xcodegen generate --quiet
mkdir -p build
BUILD_LOG=build/install-release.log
if ! xcodebuild -project Toktok.xcodeproj -scheme Toktok -configuration Release -derivedDataPath build \
        -allowProvisioningUpdates build >"$BUILD_LOG" 2>&1; then
    grep -E "error:|BUILD FAILED" "$BUILD_LOG" | tail -20 >&2 || true
    fail "빌드 실패 (전체 로그: $ROOT/$BUILD_LOG)"
fi
APP=build/Build/Products/Release/Toktok.app
[[ -d $APP ]] || fail "빌드 결과가 없습니다: $APP"

# MARK: 3. 서명 확인 — ad-hoc 이거나 다른 인증서면 권한이 이어지지 않는다

codesign --verify --strict "$APP" 2>/dev/null || fail "서명 검증 실패: $APP"
signing=$(codesign -dv --verbose=2 "$APP" 2>&1)
identifier=$(print -r -- "$signing" | sed -n 's/^Identifier=//p')
authority=$(print -r -- "$signing" | sed -n 's/^Authority=\(Apple Development.*\)/\1/p' | head -1)
team=$(print -r -- "$signing" | sed -n 's/^TeamIdentifier=//p')
[[ $identifier == "$BUNDLE_ID" ]] || fail "번들 ID 가 $BUNDLE_ID 가 아닙니다: $identifier"
[[ -n $authority && $team == "$TEAM_ID" ]] || fail "Apple Development 인증서(팀 $TEAM_ID)로 서명되지 않았습니다 (Authority=${authority:-없음}, Team=${team:-없음})"
# 개발용 분산 알림 훅(#if DEBUG)이 Release 에 들어가지 않았는지
if grep -q -a -e "com.jaewoolee.toktok.diagnose" -e "com.jaewoolee.toktok.wheel.activate" "$APP/Contents/MacOS/Toktok"; then
    fail "Release 바이너리에 개발용 훅이 들어 있습니다 (#if DEBUG 확인)"
fi
note "서명: $authority (팀 $team)"

# MARK: 4. 실행 중인 톡톡 종료 (어느 위치의 빌드든 같은 번들 ID 면 모두)

running_pids() { pgrep -f '/Toktok\.app/Contents/MacOS/Toktok( |$)' || true; }
pids=($(running_pids))
if (( ${#pids} > 0 )); then
    step "실행 중인 톡톡 종료 (pid ${pids[*]})"
    # ⌘Q 와 같은 정상 종료(quit Apple Event): 저장 예약 중인 학습 기록·통계를 쓰고 끝난다
    osascript -l JavaScript -e "
        ObjC.import('AppKit');
        var apps = \$.NSRunningApplication.runningApplicationsWithBundleIdentifier('$BUNDLE_ID');
        for (var i = 0; i < apps.count; i++) { apps.objectAtIndex(i).terminate; }
        apps.count;" >/dev/null 2>&1 || true
    for _ in {1..50}; do
        (( ${#$(running_pids)} == 0 )) && break
        sleep 0.2
    done
    pids=($(running_pids))
    if (( ${#pids} > 0 )); then
        # 새 빌드는 SIGTERM 도 정상 종료로 처리한다
        note "응답 없음 → SIGTERM (pid ${pids[*]})"
        kill -TERM ${pids[@]} 2>/dev/null || true
        sleep 2
        pids=($(running_pids))
        (( ${#pids} == 0 )) || { note "강제 종료 (pid ${pids[*]})"; kill -KILL ${pids[@]} 2>/dev/null || true; sleep 0.5; }
    fi
fi

# MARK: 5. 교체

step "설치: $DEST"
STAGE=$DEST_DIR/.Toktok.app.installing
rm -rf "$STAGE"
ditto "$APP" "$STAGE" || fail "$DEST_DIR 에 쓸 수 없습니다"
rm -rf "$DEST"
mv "$STAGE" "$DEST"
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

if (( ! LAUNCH )); then
    note "실행은 건너뜀 (open \"$DEST\")"
    exit 0
fi

# MARK: 6. 실행과 권한 확인

step "실행"
open "$DEST"
new_pid=""
for _ in {1..50}; do
    new_pid=$(pgrep -f "^$DEST/Contents/MacOS/Toktok" | head -1 || true)
    [[ -n $new_pid ]] && break
    sleep 0.2
done
[[ -n $new_pid ]] || fail "실행되지 않았습니다. 로그: $LOG_FILE"

# 앱이 시작하며 남기는 "launch: … pid=<pid> ax=… folders=… contacts=… fda=…" 줄을 기다린다
launch_line=""
for _ in {1..50}; do
    launch_line=$(grep -a "launch: .* pid=$new_pid " "$LOG_FILE" 2>/dev/null | tail -1 || true)
    [[ -n $launch_line ]] && break
    sleep 0.2
done
note "pid $new_pid · $DEST"
if [[ -z $launch_line ]]; then
    note "권한 상태 줄을 로그에서 찾지 못했습니다 ($LOG_FILE)"
    exit 0
fi

state_of() { print -r -- "$launch_line" | sed -n -E "s/.* $1=([A-Za-z]+).*/\1/p"; }
describe() {
    case $1 in
        granted) print "허용됨" ;;
        partial) print "일부만 허용" ;;
        denied) print "꺼져 있음" ;;
        notRequested) print "아직 요청 안 함" ;;
        *) print "확인 못 함" ;;
    esac
}
ax=$(state_of ax); folders=$(state_of folders); contacts=$(state_of contacts); fda=$(state_of fda)
step "권한"
note "손쉬운 사용     $(describe $ax)"
note "파일 및 폴더    $(describe $folders)"
note "연락처          $(describe $contacts)"
note "전체 디스크 접근 $(describe $fda) (선택: Safari 북마크)"
if [[ $ax != granted ]]; then
    print -P "    %F{yellow}손쉬운 사용이 꺼져 있습니다.%f 시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용 에서 톡톡을 켜세요."
    note "목록에 이전 톡톡이 남아 있으면 − 로 지우고 다시 켭니다. 메뉴 막대 톡톡 > 시작 안내… 에서 한눈에 볼 수 있습니다."
fi
note "로그: $LOG_FILE"
