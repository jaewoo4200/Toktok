#!/bin/zsh
# 톡톡 개발용 자체 서명 코드 서명 인증서 "Toktok Dev" 를 만들어 로그인 키체인에 넣는다.
#
# 왜 필요한가: ad-hoc 서명(CODE_SIGN_IDENTITY=-)은 빌드할 때마다 cdhash 가 바뀌고, macOS 의 손쉬운 사용 권한은
# 그 cdhash 로 앱을 식별하므로 다시 빌드할 때마다 권한이 풀려 요청 창이 또 뜬다. 인증서로 서명하면 식별자가
# 인증서 기준으로 고정돼 한 번 허용한 권한이 유지된다.
#
# 사용: 터미널에서 직접 실행 (신뢰 설정 단계에서 macOS 가 로그인 암호를 묻는다)
#   zsh tools/make-dev-cert.sh
# 그 다음 Local.xcconfig 에 CODE_SIGN_STYLE = Manual, CODE_SIGN_IDENTITY = Toktok Dev 를 적고(DEVELOPMENT_TEAM 줄은 지운다) 다시 빌드한다.
set -euo pipefail

NAME="Toktok Dev"
WORK="$(mktemp -d)"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
  echo "이미 '$NAME' 인증서가 있습니다. 할 일이 없습니다."
  exit 0
fi

cat > "$WORK/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CONF

openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.conf" >/dev/null 2>&1
openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
  -out "$WORK/dev.p12" -passout pass:toktok -name "$NAME" >/dev/null 2>&1

echo "1/2 키체인에 가져오는 중…"
security import "$WORK/dev.p12" -k "$KEYCHAIN" -P toktok -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "2/2 코드 서명용으로 신뢰 설정 중… (macOS 가 로그인 암호를 물을 수 있습니다)"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

rm -rf "$WORK"
echo
security find-identity -v -p codesigning | grep "$NAME" && echo "완료. 이제 Local.xcconfig 에 CODE_SIGN_STYLE = Manual 과 CODE_SIGN_IDENTITY = $NAME 을 적고 xcodegen generate 후 다시 빌드하세요."
echo "첫 빌드에서 codesign 이 키 접근을 물으면 '항상 허용'을 누르세요."
