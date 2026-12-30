#!/bin/zsh
# 톡톡 변환·도구가 쓰는 외부 오픈소스 도구를 Homebrew 로 설치한다 (SPEC F-31).
#
# 없어도 톡톡은 동작한다: 이미지(JPG/PNG/HEIC/TIFF/AVIF/BMP), PDF, MOV/MP4·M4A/WAV/AIFF/FLAC, DOCX/RTF/HTML/TXT/Markdown/EPUB,
# CSV/TSV/XLSX, SRT/VTT, ZIP/TAR/TAR.GZ/RAR/7z 는 macOS 내장 기능과 톡톡 내장 변환기로 된다.
# 이 도구들은 그 밖의 형식을 켠다 (설정 > 드래그 휠 > 변환 도구 표에서 상태를 볼 수 있다):
#   ffmpeg       MKV·WebM·AVI·WMV, MP3·OGG·Opus·WMA, GIF, 영상·오디오 도구 (트림·나누기·음량 …)
#   webp         WebP 저장 (cwebp)
#   pandoc       Markdown·DOCX·EPUB·ODT 고품질 변환
#   imagemagick  WebP·AVIF 저장 대체
#   libreoffice  PPT·PPTX·XLS·ODS → PDF, PDF → DOCX·PPTX(레이아웃 근사), iWork 가져오기 (약 1GB)
#   unar         bsdtar 가 못 푸는 RAR·7z 풀기
# 한글 문서(HWP·HWPX)용 rhwp 는 Homebrew 에 없다: README 의 "한글 문서" 를 보고 직접 받는다.
# Pages·Numbers·Keynote 는 App Store 에서 설치한다 (있으면 .pages/.numbers/.key 를 직접 읽고 쓴다).
#
# 사용: 터미널에서 직접 실행 (톡톡이 대신 실행하지 않는다)
#   zsh tools/install-converters.sh            # 전부
#   zsh tools/install-converters.sh ffmpeg webp # 고른 것만
#   zsh tools/install-converters.sh --dry-run   # 설치하지 않고 할 일만 보여 준다
set -euo pipefail

typeset -A FORMULA_DESCRIPTION=(
  ffmpeg      "영상·오디오 (MKV/WebM/AVI/WMV, MP3/OGG/Opus/WMA, GIF)"
  webp        "WebP 저장 (cwebp)"
  pandoc      "문서 (Markdown/DOCX/EPUB/ODT)"
  imagemagick "이미지 대체 (WebP/AVIF)"
  unar        "RAR·7z 풀기"
)
typeset -A CASK_DESCRIPTION=(
  libreoffice "오피스 (PPT/PPTX/XLS/ODS → PDF, PDF → DOCX/PPTX)"
)
ALL=(ffmpeg webp pandoc imagemagick unar libreoffice)

DRY_RUN=0
REQUESTED=()
for arg in "$@"; do
  case "$arg" in
    --dry-run|-n) DRY_RUN=1 ;;
    -h|--help)
      sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) REQUESTED+=("$arg") ;;
  esac
done
(( ${#REQUESTED} )) || REQUESTED=("${ALL[@]}")

if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew 가 없습니다. https://brew.sh 의 안내대로 먼저 설치하세요." >&2
  exit 1
fi

run() {
  echo "+ $*"
  (( DRY_RUN )) || "$@"
}

for name in "${REQUESTED[@]}"; do
  if [[ -n "${FORMULA_DESCRIPTION[$name]:-}" ]]; then
    if brew list --formula "$name" >/dev/null 2>&1; then
      echo "✓ $name — 이미 설치됨 (${FORMULA_DESCRIPTION[$name]})"
    else
      echo "→ $name — ${FORMULA_DESCRIPTION[$name]}"
      run brew install "$name"
    fi
  elif [[ -n "${CASK_DESCRIPTION[$name]:-}" ]]; then
    if brew list --cask "$name" >/dev/null 2>&1 || [[ -d "/Applications/LibreOffice.app" ]]; then
      echo "✓ $name — 이미 설치됨 (${CASK_DESCRIPTION[$name]})"
    else
      echo "→ $name — ${CASK_DESCRIPTION[$name]}"
      run brew install --cask "$name"
    fi
  else
    echo "모르는 이름: $name (가능: ${ALL[*]})" >&2
    exit 2
  fi
done

echo
echo "끝. 톡톡 설정 > 드래그 휠 > 변환 도구 에서 '다시 확인' 을 누르면 바로 반영된다."
