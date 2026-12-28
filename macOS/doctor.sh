#!/bin/bash
set -u

export PATH="$PATH:$HOME/.lmstudio/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin"
result=0
if [[ "$(uname -m)" != arm64 ]] || [[ "$(sw_vers -productVersion | cut -d. -f1)" -lt 26 ]]; then
  echo "Apple Silicon・macOS 26 以降が必要です。"
  result=1
fi
if ! swift --version; then
  echo "Command Line Tools をセットアップしてください。"
  result=1
fi
if ! lms --version; then
  echo "質問判定に LM Studio を使う場合は、LM Studio の CLI 設定で lms をセットアップしてください。"
fi
if ! command -v codex >/dev/null; then
  echo "Codex CLI をインストールしてください。"
  result=1
else
  status=$(env -u OPENAI_API_KEY codex login status 2>&1)
  if [[ "$status" == *"Logged in using ChatGPT"* ]]; then
    echo "Codex: ChatGPT ログイン済み"
  else
    echo "env -u OPENAI_API_KEY codex login を実行し、ChatGPT でログインしてください。"
    result=1
  fi
fi
parent=$(bash "$(dirname "$0")/applications-dir.sh")
if [[ "$parent" == /* && -d "$parent" && -w "$parent" ]]; then
  printf '配置先: %s\n' "$parent"
elif [[ -z "${MEET_DOCS_APPLICATIONS_DIR:-}" && "$parent" == "$HOME/Applications" && ! -e "$parent" && -w "$HOME" ]]; then
  printf '配置先（インストール時に作成）: %s\n' "$parent"
else
  printf '書き込めない配置先: %s\n' "$parent"
  result=1
fi
exit "$result"
