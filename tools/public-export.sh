#!/bin/zsh
# 공개 저장소로 내보낼 파일 트리를 만든다 (DECISIONS D-12).
# git 이 추적하는 파일만 담고(Local.xcconfig·build 등은 원래 빠진다), 비공개 저장소용 작업 문서는 뺀다.
# 대상 폴더에 파일을 풀기만 한다: git 저장소로 만들거나 어디에 올리지는 않는다.
#
# 사용: zsh tools/public-export.sh <빈 대상 폴더> [리비전, 기본 HEAD]
#
# 공개본에 들어가면 안 되는 낱말(실명 등)은 저장소 루트의 Local.public-deny.txt 에 한 줄에 하나씩 적어 둔다.
# 이 파일은 git 이 추적하지 않는다. 없으면 그 검사는 건너뛰고 건너뛰었다고 알린다.
set -euo pipefail
cd "${0:a:h}/.."

DEST="${1:?사용: zsh tools/public-export.sh <빈 대상 폴더> [리비전]}"
REVISION="${2:-HEAD}"

# 공개본에서 빼는 파일·폴더: 비공개 저장소에서만 쓰는 작업 문서, 에이전트 작업 규칙, 명세 문서
PRIVATE_ONLY=(
  docs/public-prep-report.md
  docs/backlog-2026-10-28.md
  CLAUDE.md
  toktok-spec
)

if [[ -e "$DEST" && -n "$(ls -A "$DEST" 2>/dev/null)" ]]; then
  echo "대상 폴더가 비어 있지 않습니다: $DEST" >&2
  exit 1
fi
mkdir -p "$DEST"
DEST="${DEST:a}"

git archive --format=tar "$REVISION" | tar -x -C "$DEST"
for file in $PRIVATE_ONLY; do
  rm -rf -- "${DEST:?}/$file"
done

# 공개하면 안 되는 것이 남았는지 확인한다. 하나라도 걸리면 실패로 끝낸다.
failed=0
skipped=()
report() {
  echo "✗ $1" >&2
  shift
  print -l -- "$@" | sed 's/^/    /' >&2
  failed=1
}
# files_containing <grep 옵션…> : 대상 폴더에서 맞는 파일 목록을 hits 에 담는다
files_containing() {
  hits=("${(@f)$(grep -rIl "$@" "$DEST" 2>/dev/null || true)}")
  [[ -n "${hits[1]:-}" ]]
}

# 1) 서명 팀 ID: 이 체크아웃의 Local.xcconfig 값, 그리고 값이 적힌 DEVELOPMENT_TEAM 줄
team=$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Local.xcconfig 2>/dev/null | head -1 || true)
if [[ -n "$team" && "$team" != "YOUR_TEAM_ID" ]]; then
  files_containing -- "$team" && report "서명 팀 ID 가 들어 있는 파일" $hits
else
  skipped+=("서명 팀 ID 값 검사 (Local.xcconfig 에 값이 없음)")
fi
files_containing -E -- 'DEVELOPMENT_TEAM *[=:] *"?[A-Z0-9]{10}\b' && report "DEVELOPMENT_TEAM 에 값이 적힌 파일" $hits

# 2) 이 Mac 의 홈 폴더 경로
files_containing -- "$HOME/" && report "홈 폴더 경로가 들어 있는 파일" $hits

# 3) 뺀 문서를 가리키는 글 (공개본에서 끊어진 링크가 된다). 이 스크립트 자신은 목록을 들고 있으므로 뺀다.
for file in $PRIVATE_ONLY; do
  files_containing --exclude="${0:t}" -- "$file" && report "공개본에 없는 $file 을 가리키는 파일" $hits
done

# 4) 금지 낱말 (Local.public-deny.txt, 한 줄에 하나. 빈 줄과 # 로 시작하는 줄은 건너뛴다)
if [[ -f Local.public-deny.txt ]]; then
  while IFS= read -r word; do
    [[ -z "$word" || "$word" == \#* ]] && continue
    # 낱말 자체는 출력하지 않는다
    files_containing -F -- "$word" && report "금지 낱말(${#word}자)이 들어 있는 파일" $hits
  done < Local.public-deny.txt
else
  skipped+=("금지 낱말 검사 (Local.public-deny.txt 없음)")
fi

count=$(find "$DEST" -type f | wc -l | tr -d ' ')
for item in $skipped; do
  echo "! 건너뜀: $item" >&2
done
if (( failed )); then
  echo "내보내기는 끝났지만 위 항목 때문에 공개하면 안 됩니다: $DEST (파일 $count 개)" >&2
  exit 1
fi
echo "내보냄: $DEST (파일 $count 개, 리비전 $(git rev-parse --short "$REVISION"))"
echo "뺀 파일: $PRIVATE_ONLY"
