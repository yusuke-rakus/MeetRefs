# Meet Docs

Google Meet のタブで再生された日本語の質問を検出し、Codex CLI で公開 Web を検索します。Chrome のサイドパネルに短い回答、出典のページ名、リンクを表示します。

## 初回の準備

Apple Silicon Mac、Chrome 116 以降、[mise](https://mise.jdx.dev/)、[LM Studio](https://lmstudio.ai/) を使います。LM Studio を一度開き、ターミナルで `lms --version` が通ることを確認してください。コマンドが見つからないときは LM Studio の CLI 設定で `lms` を PATH に追加し、ターミナルを開き直します。

### Codex CLI

インストール済みなら最初のコマンドを、ChatGPT でログイン済みなら 2 行目も省略できます。

```sh
brew install --cask codex
env -u OPENAI_API_KEY codex login
env -u OPENAI_API_KEY codex login status
```

ブラウザで ChatGPT にログインし、最後のコマンドで `Logged in using ChatGPT` と表示されれば準備完了です。検索にはインターネット接続が必要で、Codex の利用枠を消費します。

### このリポジトリで実行

```sh
mise trust
mise install
mise run setup
mise run doctor
```

[mise.toml](mise.toml) で Python、uv、Node.js、pnpm のバージョンを固定しています。セットアップは uv と pnpm で依存関係を同期し、次のモデルを準備します。初回は数 GB のダウンロードが発生する場合があります。

| 用途 | 実行場所 | 初回の準備 |
| --- | --- | --- |
| 文字起こし | Mac の MLX / Metal | `.local/qwen3-asr/` にモデルがなければ Hugging Face から `mlx-community/Qwen3-ASR-0.6B-8bit` を取得 |
| 質問判定と検索語の抽出 | LM Studio | 登録済みの `qwen/qwen3-4b-2507` を優先。未登録なら `.local/qwen3-4b/Qwen3-4B-Instruct-2507-Q4_K_M.gguf` をリンクで登録し、ファイルもなければ `lms get` で取得 |

`doctor` は依存関係、Metal、モデルの配置、ChatGPT のログインを確認します。サーバー停止中の表示は正常です。実際の Web 検索は行いません。

## 会議で使う

1. リポジトリ直下で **`mise run start`** を実行します。LM Studio のモデルとローカルサーバーを準備し、拡張をビルドして FastAPI を起動します。`Uvicorn running on http://127.0.0.1:8765` が出るまで待ち、ターミナルを開いたままにします。
2. 初回は Chrome の `chrome://extensions` で「デベロッパー モード」を有効にし、「パッケージ化されていない拡張機能を読み込む」でこのリポジトリの **`dist/`** を選びます。拡張の更新時やペアリングキーの再生成後は同じ画面で再読み込みします。
3. 参加者の同意を得て Google Meet の会議タブを開き、拡張アイコンをクリックします。「プロジェクトなし」のまま「会議を開始」を押せます。任意で選べる Codex プロジェクトは表示用で、検索には使いません。
4. 「会議音声を確認中」と表示されたら、別の参加者に「東京スカイツリーの高さは何メートルですか？」などと質問してもらいます。取得対象はタブで再生される音声です。自分のマイク入力は直接取得しません。回答の出典をクリックすると新しいタブで開きます。
5. パネルの「停止」またはパネルを閉じる操作で音声取得を終了します。API は起動したターミナルの Ctrl+C、または別のターミナルから同じリポジトリで `mise run stop` を実行して終了します。起動前から動いていた LM Studio やモデルはそのまま残します。

### 検索とデータの扱い

- 音声を 24 kHz のモノラル PCM に変換してこの Mac の API に送り、発話ごとに文字起こしと質問判定を行います。アプリは音声や文字起こしをファイルに保存しません。LM Studio 側のログ設定は別途確認してください。
- 発言から抽出した 2〜32 文字の検索語を Codex CLI に渡します。質問の判定には誤りがあり、検索語に機密情報が含まれる可能性があります。外部送信が許可された会議でのみ使用してください。
- 検索中の別の発話と、60 秒以内の同じ検索語はスキップします。検索は最長 45 秒です。今回の検索結果に含まれる HTTPS の出典を確認できた場合だけカードを表示します。回答の内容はリンク先でも確認してください。
- `.local/pair` と `dist/` には拡張と API の接続に使うキーが含まれます。共有しないでください。

## 困ったとき

- **起動できない** — `mise run doctor` を実行します。依存関係やモデルが足りなければ `mise run setup` を再実行します。LM Studio は `127.0.0.1:1234`、FastAPI は `127.0.0.1:8765` を使います。LM Studio の API 認証を有効にしている場合は環境変数 `MEET_LM_STUDIO_TOKEN` を設定します。
- **モデルの場所を変えたい** — セットアップ前に `MEET_ASR_MODEL_PATH` に準備済みの MLX モデルのディレクトリ、`MEET_LM_STUDIO_MODEL` に `lms ls` にあるモデルキーを設定します。起動時も同じ環境変数を使います。質問判定には JSON Schema 出力に対応するモデルが必要です。
- **回答が出ない** — 会議タブで相手の声が再生されているか確認します。短い質問の後に少し間を空けてください。「検索失敗・音声取得中」が出た場合はネットワーク、Codex のログインと利用枠、LM Studio の稼働状況を確認します。音声取得は続きます。

開発時は `mise run build` で拡張のみをビルドし、`mise run check` で依存関係、静的検査、テスト、ビルドを確認できます。
