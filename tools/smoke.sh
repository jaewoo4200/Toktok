#!/bin/zsh
# 개발 훅으로 끝까지 도는 스모크 확인 (tests-11). Debug 빌드 인스턴스 하나를 대상으로 한다.
#
#   TOKTOK_PID=<Debug 톡톡의 pid> zsh tools/smoke.sh [--no-wheel]
#
# (1) 정해 둔 질의를 창 없이 검색(probe)해 첫 결과가 기대와 맞는지 본다 (앱 이름, Caffeinate, 계산식, 선택: 워크플로 키워드).
# (2) 임시 폴더에 표본 PNG 를 만들고 변환 휠을 띄워(wheel) 칸 하나를 실행(wheel.activate)한 뒤 결과 파일이 생기는지 본다.
#     휠은 커서 자리에 잠깐 보였다가 닫힌다.
# 사용자 데이터에 쓰지 않는다: 보고서·표본·변환 결과는 모두 이 스크립트가 만든 임시 폴더 안에만 생기고 끝나면 지운다.
# 실제 ↩ 실행, ⌥⌥ 더블 탭, 파일 드래그 자체는 사람 손으로 확인한다 (합성 이벤트는 권한 없는 셸에서 버려진다).
#
# 선택 환경 변수:
#   SMOKE_WORKFLOW_KEYWORD, SMOKE_WORKFLOW_TITLE: 워크플로 키워드를 probe 해 첫 결과 제목에 SMOKE_WORKFLOW_TITLE 이 드는지
#   SMOKE_KEEP=1: 끝나도 임시 폴더를 지우지 않는다 (보고서를 보려고)
set -u

ROOT=${0:A:h:h}
PID=${TOKTOK_PID:-}
if [[ -z "$PID" ]]; then
    print -u2 "TOKTOK_PID 가 필요합니다 (Debug 톡톡의 pid). 여러 인스턴스가 함께 반응하지 않게 pid 로만 보냅니다."
    exit 2
fi
COMMAND=$(ps -p "$PID" -o command= 2>/dev/null)
if [[ "$COMMAND" != *"/Toktok.app/Contents/MacOS/Toktok"* ]]; then
    print -u2 "pid $PID 는 톡톡이 아닙니다: ${COMMAND:-없음}"
    exit 2
fi
# 경로가 아니라 구성으로 거른다: 톡톡은 뜰 때 로그에 `launch: … config=<Debug|Release> … pid=<pid>` 를 남긴다.
# Release 는 개발 훅이 없어 답하지 않는다. 줄을 찾지 못하면 첫 probe 가 답하지 않을 때 바로 멈춘다.
LOG="$HOME/Library/Logs/Toktok/toktok.log"
# 1MB 를 넘으면 앞 로그는 toktok.1.log 로 밀려난다 (DebugLog.rotateIfNeeded)
CONFIG=$(grep -h "launch: .* pid=$PID " "${LOG:h}/toktok.1.log" "$LOG" 2>/dev/null | tail -1 | sed -n 's/.* config=\([A-Za-z]*\).*/\1/p')
if [[ "$CONFIG" == Release ]]; then
    print -u2 "pid $PID 는 Release 구성입니다. Release 는 개발 훅이 없어 답하지 않습니다 (Debug 빌드의 pid 를 주세요)."
    exit 2
fi
RUN_WHEEL=1
[[ "${1:-}" == "--no-wheel" ]] && RUN_WHEEL=0

# 훅이 쓸 수 있는 곳(임시 폴더) 안에 작업 폴더
WORK=$(mktemp -d "${TMPDIR:-/tmp}/toktok-smoke.XXXXXX") || exit 1
cleanup() { [[ "${SMOKE_KEEP:-0}" == 1 ]] && print "보고서: $WORK" || rm -rf "$WORK"; }
trap cleanup EXIT

export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
CTL="$WORK/toktokctl"
swiftc -O "$ROOT/tools/toktokctl.swift" -o "$CTL" 2>"$WORK/swiftc.log" || { cat "$WORK/swiftc.log"; exit 1; }
export TOKTOK_PID=$PID

FAILED=0
ANSWERED=0
pass() { print "  ok    $1"; }
fail() { print "  FAIL  $1"; FAILED=$((FAILED + 1)); }

# 파일이 생길 때까지 기다린다 (최대 $2 초)
wait_for_file() {
    local file=$1 seconds=$2 waited=0
    while [[ ! -s "$file" ]] && (( waited < seconds * 10 )); do
        sleep 0.1
        waited=$((waited + 1))
    done
    [[ -s "$file" ]]
}

# probe <질의> <첫 결과 제목에 들어 있어야 할 글자(대소문자 무시)>
probe() {
    local query=$1 expected=$2
    local report="$WORK/probe-$RANDOM.txt"
    "$CTL" probe "$query" "$report"
    if ! wait_for_file "$report" 8; then
        if (( ANSWERED == 0 )); then
            # 한 번도 답하지 않은 인스턴스: 개발 훅이 없다 (Release 이거나 TOKTOK_DEV_HOOKS=0). 나머지는 돌려 봐야 같다
            print -u2 "pid $PID 가 개발 훅에 답하지 않습니다 (구성: ${CONFIG:-알 수 없음}). Release 이거나 TOKTOK_DEV_HOOKS=0 인 인스턴스입니다."
            exit 2
        fi
        fail "probe '$query': 보고서가 오지 않음"
        return
    fi
    ANSWERED=1
    if grep -q '^busy:' "$report"; then
        fail "probe '$query': 런처 패널이 열려 있음 (닫고 다시)"
        return
    fi
    local first
    first=$(awk -F'\t' 'NF >= 3 { print $3; exit }' "$report")
    if [[ "${first:l}" == *"${expected:l}"* ]]; then
        pass "probe '$query' → $first"
    else
        fail "probe '$query' → '${first:-결과 없음}' (기대: '$expected' 포함)"
    fi
}

print "톡톡 pid $PID 스모크 확인"
print "(1) 검색"
probe "Safari" "Safari"
probe "caf" "잠자기 방지"
probe "1+2*3" "7"
if [[ -n "${SMOKE_WORKFLOW_KEYWORD:-}" && -n "${SMOKE_WORKFLOW_TITLE:-}" ]]; then
    probe "$SMOKE_WORKFLOW_KEYWORD" "$SMOKE_WORKFLOW_TITLE"
fi

if (( RUN_WHEEL )); then
    print "(2) 변환 휠"
    SAMPLES="$WORK/samples"
    mkdir -p "$SAMPLES"
    # 표본 PNG 하나 (sips 로 시스템 아이콘을 PNG 로 변환: 외부 도구 없이)
    ICON=/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericDocumentIcon.icns
    if ! sips -s format png -Z 256 "$ICON" --out "$SAMPLES/smoke.png" >/dev/null 2>&1; then
        fail "표본 PNG 를 만들지 못함"
    else
        "$CTL" wheel convert "$SAMPLES/smoke.png"
        sleep 1
        # 칸 목록 (번호 \t id \t 제목 \t 쓸 수 없는 이유). 변환 대상이 많으면 "이미지로 변환 ▸" 같은 묶음 칸(convert.group.*)이 먼저 나온다:
        # JPEG 칸이 없으면 묶음 칸을 한 번 열고 다시 본다. 고를 칸은 바로 변환하는 칸(convert.to.*) 가운데 JPEG, 없으면 첫 칸.
        SLOT="" TITLE=""
        for level in 1 2; do
            SNAP="$WORK/wheel-$level.png"
            "$CTL" wheel.snapshot "$SNAP"
            if ! wait_for_file "$SNAP.txt" 5; then
                fail "휠 칸 목록이 오지 않음"
                break
            fi
            if ! grep -q '^visible=true' "$SNAP.txt"; then
                fail "휠이 보이지 않음 ($(head -2 "$SNAP.txt" | tr '\n' ' '))"
                break
            fi
            SLOT=$(awk -F'\t' 'NF >= 3 && $4 == "" && $2 ~ /^convert\.to\./ && tolower($2) ~ /jpe?g/ { print $1; exit }' "$SNAP.txt")
            [[ -z "$SLOT" ]] && SLOT=$(awk -F'\t' 'NF >= 3 && $4 == "" && $2 ~ /^convert\.to\./ { print $1; exit }' "$SNAP.txt")
            if [[ -n "$SLOT" ]]; then
                TITLE=$(awk -F'\t' -v slot="$SLOT" '$1 == slot { print $3; exit }' "$SNAP.txt")
                break
            fi
            GROUP=$(awk -F'\t' 'NF >= 3 && $2 ~ /^convert\.group\.image/ { print $1; exit }' "$SNAP.txt")
            [[ -z "$GROUP" ]] && GROUP=$(awk -F'\t' 'NF >= 3 && $2 ~ /^convert\.group\./ { print $1; exit }' "$SNAP.txt")
            [[ -z "$GROUP" ]] && break
            "$CTL" wheel.activate "$GROUP"
            sleep 0.5
        done
        if [[ -z "$SLOT" ]]; then
            (( FAILED > 0 )) || fail "바로 변환하는 칸(convert.to.*)을 찾지 못함"
        else
            BEFORE=$(ls "$SAMPLES" | wc -l)
            "$CTL" wheel.activate "$SLOT"
            waited=0
            while (( $(ls "$SAMPLES" | wc -l) <= BEFORE )) && (( waited < 200 )); do
                sleep 0.1
                waited=$((waited + 1))
            done
            CREATED=$(ls "$SAMPLES" | grep -v '^smoke.png$' | head -1)
            if [[ -n "$CREATED" ]]; then
                pass "휠 칸 $SLOT ($TITLE) → $CREATED"
            else
                fail "휠 칸 $SLOT ($TITLE) 실행 뒤 20초 안에 결과 파일이 생기지 않음"
            fi
        fi
        "$CTL" wheel.hide
    fi
fi

if (( FAILED > 0 )); then
    print "실패 $FAILED 건"
    exit 1
fi
print "모두 통과"
