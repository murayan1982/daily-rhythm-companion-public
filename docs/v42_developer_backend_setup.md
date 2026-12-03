# DRC 4.2.0-beta.4 の HTTPS Backend をセットアップする

[署名済み APK と SHA-256](https://github.com/murayan1982/daily-rhythm-companion-public/releases/tag/DRC_v4.2.0-beta.4)を取得します。この手順では、自前の HTTPS Backend でミナのアドバイス・会話・読み上げを試します。Backend の構築手順は beta.2、beta.3、beta.4 で共通です。表情連動に対応していない旧 Backend や、表情タグのない応答では、通常の表情を表示します。

## 1. PostgreSQL を初期化する

[公開 APK と同じタグのソース](https://github.com/murayan1982/daily-rhythm-companion-public/tree/DRC_v4.2.0-beta.4)（`06174e7`）と、専用の PostgreSQL DB を用意します。運営者のシェルで `backend` を開き、`DRC_PUBLIC_ADVICE_POSTGRES_DSN` にそのシェルから接続できる DSN を設定します。Render の外から操作する場合は External URL を使います。

Windows PowerShell では、リポジトリ直下から `Set-Location .\backend` で移動します。`No module named scripts.public_advice_invite` が出たら、`Get-Location` で作業場所が `backend` か確認してください。

```powershell
python -m pip install -r requirements.txt -r requirements-public-chat-voice.txt
```

初期化前に、CLI と同じ PowerShell で `DRC_PUBLIC_ADVICE_POSTGRES_DSN` を使って接続先を照合します。下の `expected_db` は検証用の例です。自分が初期化する DB 名に置き換えてください。

```powershell
@'
import os
import psycopg

expected_db = "drc_beta2_setup_check"
dsn = os.environ.get("DRC_PUBLIC_ADVICE_POSTGRES_DSN")
if not dsn:
    raise SystemExit("DRC_PUBLIC_ADVICE_POSTGRES_DSN is required.")

try:
    with psycopg.connect(dsn) as connection:
        connection.read_only = True
        (actual_db,) = connection.execute("SELECT current_database()").fetchone()
except psycopg.Error:
    raise SystemExit("Could not verify the database connection.") from None

print(actual_db)
if actual_db != expected_db:
    raise SystemExit("Database name does not match.")
'@ | python -
```

表示された DB 名が意図した名前と完全に一致した場合だけ、同じシェルで次のコマンドを順に実行します。途中で失敗した場合は、その時点で止めてください。

```bash
python -m scripts.public_advice_invite init-db
python -m scripts.public_advice_invite set-monthly-budget 512
python -m scripts.public_advice_invite resume
```

`512` は UTC 当月の初回アドバイス1回分の予約額の例です。会話と読み上げには別の試行枠があり、各プロバイダーの料金が適用されます。

## 2. Render で Web Service を起動する

公開タグと同じコミットからデプロイします。DB と Web Service は同じリージョンに配置し、API キーと DSN は Web Service の環境変数に設定します。

| 項目 | 設定 |
| --- | --- |
| Root Directory | `backend` |
| Build Command | `python -m pip install -r requirements.txt -r requirements-public-chat-voice.txt && bash scripts/prepare_gemini_tokenizer.sh` |
| Start Command | `python -m uvicorn app.public_main:app --host 0.0.0.0 --port "$PORT" --workers 1 --no-access-log` |
| Health Check Path | `/health` |

| 環境変数 | 設定 |
| --- | --- |
| `DRC_PUBLIC_ADVICE_GEMINI_ENABLED` | `1` |
| `DRC_PUBLIC_ADVICE_GEMINI_POSTGRES_DSN` | 手順1で初期化した DB の Internal URL |
| `DRC_PUBLIC_ADVICE_GEMINI_API_KEY` | Gemini の API キー |
| `DRC_PUBLIC_ADVICE_GEMINI_DAILY_PER_USER` | `1`。会話・音声の起動条件です |
| `DRC_PUBLIC_ADVICE_GEMINI_DAILY_TOTAL` | `1` |
| `DRC_GEMINI_TOKENIZER_DIR` | `.gemini-tokenizer` |
| `DRC_PUBLIC_BETA_CHAT_VOICE_ENABLED` | `1` |
| `DRC_PUBLIC_BETA_PARTICIPANT_ID` | `drc-demo` |
| `DRC_PUBLIC_BETA_ELEVENLABS_API_KEY` | ElevenLabs の API キー |
| `DRC_PUBLIC_BETA_MINA_ELEVENLABS_VOICE_ID` | ミナの音色 ID |

会話セッションは単一ワーカーのメモリに保持され、再起動で失効します。

## 3. 招待を発行して APK を接続する

デプロイが Live になったら、手順1と同じ DB を指定したシェルで、Backend の参加者 ID 宛てに招待を発行します。新しい PowerShell を使う場合は、リポジトリ直下から `Set-Location .\backend` で移動し、`DRC_PUBLIC_ADVICE_POSTGRES_DSN` を再設定してください。招待を発行する前に、手順1と同じ `SELECT current_database()` で接続先が意図した DB 名と完全に一致することを確認します。

```bash
python -m scripts.public_advice_invite issue drc-demo --ttl-hours 1
```

1. Render が Web Service に表示する公開 HTTPS URL をコピーし、アプリの歯車から「HTTPS 接続設定」を開いて貼り付けます。URL に `/health` は付けません。
2. 「接続確認」を押します。アプリが `GET /health` の応答を確認する操作で、招待トークンは不要です。睡眠付き生成に対応する Backend は HTTP 200 と `X-DRC-Sleep-Advice: 1` ヘッダーを返します。
3. 招待トークンを入力して「保存」を押します。招待認証は生成時に行われます。アプリを再起動した場合はトークンを再入力します。
4. 睡眠時間を使う場合は、「接続確認」のあとに「保存」を押してホームに戻り、「睡眠を読み込む」を押します。実睡眠時間が表示されたら、初期値がオフの「睡眠時間をアドバイスに使う」をオンにします。
5. 気分とミナを選び、「アドバイス生成」を押します。スイッチがオンで実睡眠時間を取得済みの場合に限り、初回生成に実睡眠時間の合計（分）が含まれます。旧 Backend では、気分とキャラクターで通常どおり生成できます。生成後は初回の読み上げ、会話、返信の読み上げを試せます。

生成に失敗した場合は、招待の期限、発行した DB、参加者 ID を照合します。HTTP 429 の場合は UTC 日次枠と当月の予約枠を確認します。HTTP 503 の場合は Backend の起動ログで Gemini・会話・音声の初期化結果を確認します。

## 検証済みの範囲

- **beta.1（vc14）** は A301OP で、アドバイス生成、初回の読み上げ・途中停止・聞き直し、会話2往復、返信の読み上げまで通しで確認しました。
- **beta.2（vc15）** は A301OP で、接続エラーと無効な招待（HTTP 401）に対応する案内、および端末内アドバイスへの切り替えを確認しました。HTTP 429・503 の案内は今回の実機確認の対象外です。

- **beta.3（vc16）** は A301OP で、Gemini によるアドバイス生成と通常表情を確認しました。この応答のタグ有無は未確認です。固定応答では寄り添い・通常の表情を確認し、会話と音声はボタン表示まで確認しました。

- **beta.4（vc17）** は A301OP で、睡眠時間付きのオンライン生成と、ミナの寄り添い表情 😌 を確認しました。会話・読み上げはボタン表示まで確認しました。

2026-12-01 JST に、新規検証用 DB の初期化、Render の Web Service の起動、短期招待の発行、A301OP の beta.2 APK からの HTTPS 接続確認まで完了しました。この新規 Backend での招待認証、アドバイス生成、会話、読み上げは今回の検証範囲外です。

[実機検証記録と運営手順](https://github.com/murayan1982/daily-rhythm-companion-public/blob/DRC_v4.2.0-beta.4/backend/PUBLIC_ADVICE_INVITE_TEST.md) · [通信とデータの取り扱い](https://github.com/murayan1982/daily-rhythm-companion-public/blob/DRC_v4.2.0-beta.4/README.md#drc-420-beta3-の通信と端末内のデータ)
