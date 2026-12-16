#!/bin/bash
set -euo pipefail

app=$1
target=$2
name="Meet Docs Local Signing"
keychain="$HOME/Library/Keychains/login.keychain-db"
identifier="com.yusukematsumoto.meetdocs"

# Only the first migration from an ad-hoc build may change the signing identity.
previous=false
if [[ -e "$target" ]]; then
  signature=$(/usr/bin/codesign -dv --verbose=2 "$target" 2>&1) || {
    echo "既存アプリの署名を確認できません。" >&2
    exit 1
  }
  if ! grep -qx 'Signature=adhoc' <<< "$signature"; then
    previous=true
  fi
fi

fingerprint() {
  /usr/bin/security find-certificate -a -Z -c "$name" "$keychain" |
    awk '/^SHA-1 hash:/ { print $3 }'
}

create_identity() (
  umask 077
  work=$(mktemp -d "${TMPDIR:-/tmp}/meet-docs-sign.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  cat > "$work/openssl.cnf" <<CONFIG
[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = $name
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONFIG
  /usr/bin/openssl req -newkey rsa:3072 -nodes -x509 -sha256 -days 3650 \
    -config "$work/openssl.cnf" -keyout "$work/key.pem" -out "$work/cert.pem"
  cat "$work/cert.pem" "$work/key.pem" > "$work/identity.pem"
  /usr/bin/security import "$work/identity.pem" -f pemseq -k "$keychain" -x -T /usr/bin/codesign
)

identity=$(fingerprint)
if [[ -z "$identity" && "$previous" == false ]]; then
  echo "Meet Docs 専用の署名証明書をログインキーチェーンに作成します。"
  create_identity
  identity=$(fingerprint)
fi
if [[ ! "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
  echo "ログインキーチェーンに「$name」が1件だけ存在するか確認してください。" >&2
  exit 1
fi

requirement="identifier \"$identifier\" and certificate leaf = H\"$identity\""
if [[ "$previous" == true ]]; then
  /usr/bin/codesign --verify --strict -R="$requirement" "$target" || {
    echo "既存アプリと署名が一致しません。元の証明書と秘密鍵を確認してください。" >&2
    exit 1
  }
fi
/usr/bin/codesign --force --sign "$identity" --keychain "$keychain" --timestamp=none \
  -r="designated => $requirement" "$app"
/usr/bin/codesign --verify --strict -R="$requirement" "$app"
