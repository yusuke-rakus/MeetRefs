# Meet Docs

Google Meet の会話で確認の発言を検知すると、Slack・Google Drive と公開 Web を自動で検索し、根拠と出典リンクをサイドパネルに1枚表示する Chrome 拡張です。入力欄、読み上げ、Bot 参加、Slack への投稿はありません。

## デモを起動する

macOS と Chrome 116 以上を想定しています。プロジェクトのルートで、次のどちらかの方法で起動します。デモの再生には API キーや Meet への参加は不要です。

### Docker で起動する

Docker Desktop を起動して実行します。ホストへの Node.js、pnpm、Python のインストールは不要です。

```sh
docker compose up --build --wait
```

初回はイメージと依存パッケージを取得します。`extension` がホストの `dist/` に拡張をビルドして正常終了し、`api` が `healthy` になると準備完了です。[Chrome でデモを試す](#chrome-でデモを試す)に進んでください。

- 起動状態は `docker compose ps -a`、ログは `docker compose logs` で確認できます。
- 停止は `docker compose down` です。`dist/` と `.local/pair` は残ります。
- 変更がなければ次回は `docker compose up --wait` で起動できます。ソース変更後は再度 `--build` を付け、Chrome で拡張を再読み込みしてください。

### Docker を使わずに起動する

通常版 Node.js 24.22.2、pnpm 11.25.0、Python 3.12 を使用します。

```sh
pnpm install --frozen-lockfile
pnpm build
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.lock
.venv/bin/python -m api.server
```

停止は Ctrl+C です。2回目以降は API の起動だけで使えます。拡張の変更後は `pnpm build` を実行し、Chrome で拡張を再読み込みしてください。

### Chrome でデモを試す

1. Chrome で `chrome://extensions` を開き、デベロッパーモードを有効にします。
2. 「パッケージ化されていない拡張機能を読み込む」で、このプロジェクトの `dist/` を選びます。Meet Docs をツールバーに固定します。
3. 拡張アイコンを1回押すと、サイドパネルが開き約10秒のデモが始まります。パネルを直接開いた場合は「デモを開始」を押します。
4. 「切替って金曜だっけ？」で **切替は火曜で確定。金曜は旧案。** が1枚表示されます。「切替の決定メモ」は拡張内の架空資料です。同じ質問と「通知方法も決まった？」では新しいカードは出ません。
5. 最後に「星空フェスの開催日はいつだっけ？」で、カードが架空の開催案内に切り替わります。デモの検索は架空の資料を使います。「もう一度」で再生できます。

接続エラーのときは API の起動、ポート 8765 の競合、同じフォルダでビルドした拡張かを確認してください。通常の Web ページや Vite 開発サーバーからの接続は拒否します。

## 実音声を有効にする場合

**外部送信が発生します。** 会議参加者の同意と組織の利用条件を確認してください。各サービスの利用料金やデータ取り扱い条件が適用されます。[送信先と処理の流れ](#送信先と処理の流れ)も確認してください。

実音声モードは Apple Silicon Mac 上で直接起動します。文字起こしと質問判定は Mac で処理し、公開 Web 検索と社内検索は **ChatGPT でログイン済みの Codex CLI** を使います。社内検索には Slack・Google Drive の両コネクタが必要です。OpenAI Platform の API キーは不要です。Docker で試す場合はデモを起動してください。

### Mac で文字起こしと質問判定を行う

Apple Silicon Mac で[デモのローカル手順](#docker-を使わずに起動する)の依存関係を用意し、起動済みの API を停止します。

1. LM Studio で [Qwen3 4B Instruct 2507](https://lmstudio.ai/models/qwen/qwen3-4b-2507) をダウンロードして読み込みます。Developer タブからローカルサーバーを起動します。Meet Docs の接続先は `http://127.0.0.1:1234` です。
2. プロジェクトのルートで次を実行します。初回に [Qwen3-ASR 0.6B の MLX 版](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit)を `.local/qwen3-asr` にダウンロードします。

   ```sh
   .venv/bin/python -m pip install -c requirements.lock -r requirements-local.txt
   .venv/bin/hf download mlx-community/Qwen3-ASR-0.6B-8bit --local-dir .local/qwen3-asr
   env -u OPENAI_API_KEY codex login status
   pnpm build:live
   .venv/bin/python -m api.server --live-local
   ```

3. `chrome://extensions` で拡張を再読み込みし、[Meet で使う](#meet-で使う)の手順に進みます。Codex のログインとコネクタの準備は[接続の確認](#接続の確認)を参照してください。

別のローカルモデルを使う場合は、API 起動時に LM Studio のモデル ID を `MEET_LM_STUDIO_MODEL`（既定 `qwen/qwen3-4b-2507`）、Qwen3-ASR のモデルフォルダを `MEET_ASR_MODEL_PATH`（既定 `.local/qwen3-asr`）で指定できます。LM Studio で API 認証を有効にしている場合は `MEET_LM_STUDIO_TOKEN` を設定します。サーバーに接続できない、または指定モデルが読み込まれていない場合は、パネルに「未接続」と表示します。

公開 Web 検索には、所属ワークスペースで Codex の Web 検索が利用できる必要があります。

デモへ戻すには API を終了し、`pnpm build`、拡張の再読み込み、`.venv/bin/python -m api.server` の順に実行します。

### 接続の確認

実音声開始時に [接続処理](api/connectors.py) が ChatGPT のログイン状態を確認し、 `codex app-server` を標準入出力で起動し、`mcpServerStatus/list` でツールの一覧を取得します。ここでは会話も検索語も送りません。Slack・Google Drive の両方に対応する検索ツールが見つからない場合や、接続確認が時間内に完了しない場合は、文字起こし開始前に「未接続」と表示します。

- CLI は現在の `CODEX_HOME`（既定は `~/.codex`）の認証を参照します。ログインが必要な場合は `env -u OPENAI_API_KEY codex login` を実行してください。
- プロジェクト一覧は、同じ `CODEX_HOME` の [Codex App Server](https://learn.chatgpt.com/docs/app-server) から実験的な `project/list` と `project/read` で取得・照合します。Codex CLI 0.177.1 で確認済みです。取得に失敗した場合はパネルで再読み込みするか、「プロジェクトなし」で開始できます。
- ChatGPT のコネクタは `codex_apps` から公開されたツール名とコネクタ ID を使います。既存の CLI 設定で `slack`、`google_drive` または `google-drive` という名前の MCP サーバーを使う場合も、許可した検索・閲覧ツールに限定します。API の環境変数を引き継いで認証する独自サーバーは対象外です。
- 「未接続」なら、API と同じ環境の CLI でログイン先、両方の接続状態、読み取り権限、ツール名を確認してください。デスクトップアプリだけで利用できるツールは使えません。接続や設定を直したら会議で開始し直します。

### Meet で使う

- `https://meet.google.com/abc-defg-hij` 形式の会議タブを開いて拡張アイコンを押します。サイドパネルで Codex のローカルプロジェクトを選び、「会議を開始」を押します。「プロジェクトなし」でも開始できます。
- 音声の取り込みは「会議を開始」を押した後に始まります。開始したタブの再生音だけを取り込み、スピーカーにも戻します。自分のマイクや画面映像は取得しません。タブ内の会議以外の再生音も対象です。
- 選択したプロジェクト名は会議中のパネルに表示され、名前とフォルダパスはこの Mac 内で扱います。会議中に検索する資料の出典は Slack、Google Drive、公開 Web です。
- 検索対象と判定した発言から抽出した確認語は、公開 Web 検索にも送信します。**確認語に社名や案件名などが含まれる場合、その語も外部検索に送信されます。**
- 「停止」、パネルやタブを閉じる、ページ遷移・再読み込みで終了します。別の会議を開始すると前の取り込みを終了します。
- 設定不足や CLI・検索ツールが使えない場合は「未接続」、検索のタイムアウトなどは「検索失敗」と表示します。認証失敗などが最初の検索で判明する場合があります。根拠がない場合、表示中のカードはそのままです。実音声モードでデモ資料を補うことはありません。

## 送信先と処理の流れ

1. **文字起こしと質問判定** — 拡張が Meet タブの音声をローカルの FastAPI に渡します。[Qwen3-ASR](api/local_audio.py) が文字起こしし、同じ Mac の [LM Studio](api/lm_studio.py) が発言区間ごとに質問を判定して、発言に含まれる検索語を抽出します。
2. **社内検索** — [FastAPI](api/live.py) が [Codex CLI](api/codex.py) の `codex exec --ephemeral --sandbox read-only --json --output-schema … -` を起動します。標準入力は固定の指示と `{"topic":"切替"}` だけです。音声・発言全文・API キーは CLI に渡しません。Codex が両方のコネクタを検索して原文を選びます。検索結果や資料本文は Codex のモデルに渡ることがあります。シェル、フック、外部プラグインの実行、CLI の Web 検索を無効にし、コネクタの操作を許可リストで絞ります。
3. **根拠の照合** — Python は JSONL の両サービスの検索成功とターン完了を確認し、最終回答を [3項目の JSON](api/schema.json) として検証します。`summary` は主題を含む決定文の原文1行（100字以内）、`source` は出典名（80字以内）、`url` は原文リンクです。3項目すべてが空文字なら根拠なしです。ツール結果の同じ1件で本文・出典名・URL を照合できたカードだけを返します。
4. **公開 Web 検索** — 社内検索と並行して、[公開検索専用の Codex CLI](api/web.py) を起動します。渡す会議由来のデータは確認語だけです。この実行では組み込みの Web 検索を有効にし、アプリと MCP サーバーを無効にします。
5. **表示** — 社内の決定文を優先し、社内検索が正常に完了して根拠がない場合にだけ公開 Web の要約を表示します。出典 URL は、その実行の Web 検索ツールが返した URL と照合します。Web ページ本文との逐語照合は行いません。

## 処理と制限

- [パネル](src/panel.tsx) は状態とカードを表示します。[Service Worker](src/worker.ts) がタブを監視し、[offscreen document](src/offscreen.ts) と [AudioWorklet](public/pcm.js) が 24 kHz モノラル PCM16 を100ミリ秒単位で渡します。
- [ローカル API](api/server.py) のホスト側の公開先は `127.0.0.1:8765` のみです。[Docker Compose](compose.yaml) ではコンテナ内でのみ `--container` を使い、`0.0.0.0:8765` で待ち受けます。WebSocket の `/demo`、`/projects`、`/live` で Host と固定した拡張 Origin を照合し、最初のフレームでビルド時に生成したペアリング値を確認します。プロジェクトを選択した場合は `/live` の最初のフレームで ID も渡し、API が登録内容を照合します。`.local/pair` と値を含む `dist/` は共有しないでください。同じ端末でこれらを読めるプロセスからのなりすましは防げません。SwiftUI 化する際は認証と音声入力を置き換え、状態・カードの契約を再利用できます。
- 実音声は無音約0.6秒または15秒で区切ります。ローカル文字起こしが追いつかない場合は待機中の音声を最新の発言に差し替えます。質問判定は確定した発言区間ごとに行います。聞き間違いや、主題が別の発言にある質問は見逃すことがあります。[検索の制御](api/engine.py)は同時1件、間隔4秒、同じ主題は60秒抑制、20秒で打ち切ります。検索中に確定した次の発言は対象外です。
- 社内のリンクは Slack の投稿、Google ドキュメントの `/edit`、Google Drive ファイルの `/file/d/…/view` に限定します。ツール結果のクエリとフラグメントは比較前に除きます。照合対象は CLI が返した構造化データまたは JSON 形式のテキストです。Python は原本を再取得しません。結果の省略、自由文だけの出力、出典と本文が別の項目に分かれている場合など、照合できない候補は表示しません。決定の新しさや他の資料との矛盾は Codex が判断します。
- アプリは音声・文字起こしのファイル保存やログ出力を行いません。ローカルモードで発言テキストを受け取る LM Studio のログ設定は LM Studio で管理します。API のアクセスログは無効です。DB、ベクトル検索、文字起こし履歴はありません。

## 検証

```sh
pnpm check
.venv/bin/ruff check api tests
.venv/bin/ruff format --check api tests
.venv/bin/python -m pytest -q
```

`pnpm check` は書式、ESLint、型、Vitest、デモビルドを実行します。Python のテストは架空の発言・資料・音声フレームを使います。[模擬 CLI](tests/test_codex.py) で主題の受け渡し、照合、異常終了、タイムアウトを検証します。[結合テスト](tests/test_codex_local.py) は一時ホームに架空の認証情報を用意し、実際の CLI をループバック上の模擬モデル・模擬コネクタに接続します。CLI 未インストール時はこの結合テストだけをスキップします。実際の Slack・Drive の認証やレスポンス形式はテスト対象外です。

公式仕様は [Chrome のタブ音声取得](https://developer.chrome.com/docs/extensions/how-to/web-platform/screen-capture)、[Codex の Web 検索](https://learn.chatgpt.com/docs/web-search)、[Codex 非対話実行](https://developers.openai.com/codex/noninteractive)、[CLI の認証](https://developers.openai.com/codex/auth)、[ツールの設定](https://developers.openai.com/codex/config-reference)、[App Server](https://developers.openai.com/codex/app-server) を参照してください。
