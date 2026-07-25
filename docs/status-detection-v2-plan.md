# ステータス検知 v2 刷新計画

作成日: 2026-07-24

## 目的と結論

claude-monitor のセッション状態検知は「Stop hook + transcript の `stop_reason` パース + CPU 閾値」による間接推定で、承認待ち（WAIT）の誤検知・見逃しが起きる。本計画では検知基盤を **`claude agents --json`（公式 CLI・ポーリング）+ `Notification` hook（公式イベント・即時通知）** に置き換え、推定ではなく公式フィールドによる状態判定に刷新する。

表示層（ターミナル CLI / Swift メニューバー）は TSV インターフェースを介して core と分離されているため、変更の主戦場は `lib/claude-monitor-core.sh` と hook まわりに収まる。

## 現状の問題（2026-07-20 調査で確認済み）

1. **`stop_reason: tool_use` → WAIT は誤検知する。** `tool_use` は承認待ちに限らず全ツール呼び出しで記録される。承認不要ツールの長時間実行中に CPU が 5% を切ると WAIT 誤表示、逆に本物の承認待ち中に UI 描画で CPU が 5% を超えると BSY 誤表示になる。
2. **transcript パースは公式非推奨。** sessions.md に「エントリ形式は内部仕様でありバージョン間で変わる」と明言されている。
3. **TTY ベースの状態管理が現環境に合わない。** TTY が `??` のプロセス（`--bg-spare`、GUI 起動）を検知できない。tmux 等での TTY 解決も脆い。
4. **AskUserQuestion 等「質問されている状態」を捉える手段がない。**

詳細な根拠・実測データは[付録](#付録-調査結果詳細)を参照。

## 刷新方針

### 状態収集の SSOT: `claude agents --json`

`ps aux` + `lsof` + transcript パース + sessions/*.json フォールバックの機構を丸ごと廃止し、`claude agents --json` の 1 コマンドに置き換える。

取得できるフィールド（v2.1.211 実測 + 公式 agent-view.md）:

| フィールド | 値 | 用途 |
|---|---|---|
| `pid` / `sessionId` / `cwd` / `kind` / `startedAt` | — | セッション識別・プロジェクト表示 |
| `status` | `busy` / `idle` / `generating` / `waiting` | 実行中・アイドル判定 |
| `state`（オプショナル） | `working` / `blocked` / `done` / `failed` / `stopped` | 入力待ちブロック判定 |
| `waitingFor`（オプショナル） | `"permission prompt"` / `"input needed"` / `"dialog open"` 等 | **WAIT の直接判定** |

**注意: `state` / `waitingFor` は状況により欠落する**（実測で interactive セッションのキー一覧に `state` がないケースを確認）。jq では `// empty` で存在チェック必須。

### 状態判定マトリクス（v2）

| 新ステータス | 判定条件 | 旧判定との違い |
|---|---|---|
| `WAIT` | `status == "waiting"`（Phase 0 実測で permission dialog / AskUserQuestion とも `waiting` になることを確認）、または PermissionRequest hook の記録が有効。`state == "blocked"` は background 用補助条件 | stop_reason 推定を廃止 |
| `RUN` | `status` が `busy` / `generating`（interactive の実測は `busy`） | ps の R フラグ + CPU 5% 閾値を廃止 |
| `DONE` | `status == "idle"` かつ Stop hook 記録が存在（経過時間は Stop hook の epoch から算出） | 判定自体は同じ、キーを TTY → sessionId に変更 |
| `idle` | `status == "idle"` かつ Stop hook 記録なし | 同上 |

`waitingFor` の実値（`"permission prompt"` / `"input needed"` 等）は WAIT の詳細テキストとして表示層に渡す。

`BSY` は `RUN` に統合する（CPU 閾値による区別は誤検知の温床であり、ユーザー視点で区別の価値がない）。CPU/MEM は表示用メトリクスとしてのみ `ps -o pid,%cpu,%mem` で補完する。

### 即時 WAIT 検知: `PermissionRequest` hook（新規。Phase 0 の実測により Notification から変更）

5 秒ポーリングのラグを埋めるため、`PermissionRequest` hook で state ファイルに即時記録する。Phase 0 実測で `Notification`（`permission_prompt`）はダイアログ表示から約 6 秒遅れて発火する（放置通知が本来の用途）のに対し、`PermissionRequest` は表示と同時に発火することを確認した。ペイロードの `session_id` / `cwd` をキーに使い、`tool_name` / `tool_input` は表示用に記録する。TTY 解決は行わない。AskUserQuestion も `tool_name: "AskUserQuestion"` で同 hook が発火する。

なお hook はダイアログの「表示」しか教えてくれない（解除イベントはない）ため、hook 記録の有効期限は短く取り、agents ポーリング結果（解除は同一秒で反映されることを実測済み）で常に上書きする。

### Stop hook は継続、キーを sessionId に変更

Stop hook が「response 完了時のみ発火・承認待ちでは発火しない」ことは公式明記されており、DONE 判定として引き続き正しい。ただし state ファイルのキーを TTY から `session_id` に変え、脆い PPID → TTY 解決コードを削除する。transcript_path の記録は不要になる。

## フェーズ分割

### Phase 0: 挙動検証（実装前に必須）— 完了（2026-07-24 実測）

tmux 上にテストセッション（claude v2.1.218）を作り、承認待ち・AskUserQuestion・拒否・回答の各状態で `claude agents --json` と hook 発火を実測した。

- [x] 承認待ち（permission dialog 表示中）: `status: "waiting"` + `waitingFor: "permission prompt"` が付く（`state` は interactive では常に欠落）
- [x] AskUserQuestion 中: `status: "waiting"` + `waitingFor: "input needed"`
- [x] hook ペイロード採取済み（下記「Phase 0 実測結果」参照）。**`PermissionRequest` はダイアログ表示とほぼ同時に発火、`Notification`（`permission_prompt`）は約 6 秒遅れて発火**
- [x] WAIT 解除: ダイアログ操作（拒否）と同一秒で `waitingFor` が消える。解除遅延は実質ゼロ
- [x] レイテンシ: `claude agents --json` は 0.16〜0.19 秒。5 秒ポーリングに余裕で耐える
- [ ] ExitPlanMode / MCP elicitation 中の値は未測定（`status == "waiting"` が全ダイアログ系を包含すると判明したため優先度低。前者は実装後の実機確認で兼ねる）

#### Phase 0 実測結果と設計への反映

1. **WAIT 判定は `status == "waiting"` のみで完結する。** permission dialog も AskUserQuestion も同じ `waiting` になる。`waitingFor`（`"permission prompt"` / `"input needed"`）は WAIT の詳細表示用テキストとして使う。判定マトリクスの「`state == "blocked"`」条件は interactive では観測されないため background 用の補助条件に格下げ
2. **即時検知 hook の主役は `PermissionRequest` に変更。** `Notification`（`permission_prompt`）はダイアログ表示から約 6 秒遅れて発火する（放置時の通知が本来の用途のため）。`PermissionRequest` は表示と同時に発火し、`session_id` / `cwd` / `tool_name` / `tool_input` を含むため記録キー・表示情報as両方に使える。AskUserQuestion でも `tool_name: "AskUserQuestion"` で発火する
3. **フォルダ信頼ダイアログ中のセッションは `agents --json` に載らない。** 起動直後の未信頼状態は検知対象外（許容する）
4. **生成中は `status: "busy"`**（`generating` は観測されず。busy/waiting/idle の 3 値が interactive の実測値）
5. hook 実ペイロード例（採取済み）:
   - `PermissionRequest`: `{session_id, transcript_path, cwd, prompt_id, permission_mode, tool_name, tool_input, hook_event_name}`
   - `Notification`: `{session_id, transcript_path, cwd, prompt_id, hook_event_name, message: "Claude needs your permission", notification_type: "permission_prompt"}`
   - `Stop` / `UserPromptSubmit`: `session_id` を含む（sessionId キー化の前提が成立）
6. **`Notification`（`idle_prompt`）は Stop のちょうど 60 秒後に発火**することを実測。DONE/idle 判定は Stop hook + agents の `idle` で完結するため、idle_prompt は採用しない

### Phase 1: 検知コアの刷新（`lib/claude-monitor-core.sh`）

- [ ] `cm_collect_sessions` を `claude agents --json` + jq ベースに書き換え（TSV スキーマ v2: `session_key\tstatus\tcpu\tmem\tproject\tstarted\telapsed`）
- [ ] `cm_check_stop_reason` / `cm_resolve_transcript` / `cm_get_last_activity_epoch` を削除（transcript 依存の全廃）
- [ ] `cm_compute_summary` から BSY を除去し RUN に統合
- [ ] `tests/test-core.sh` を新ロジックに合わせ全面改修（`claude agents --json` はフィクスチャ JSON でモック）

### Phase 2: hook の刷新（`bin/` + Swift `HookManager`）

- [ ] `claude-stop-hook.sh`: TTY 解決を削除し、`session_id` キーで記録
- [ ] `claude-permission-hook.sh` 新規作成（PermissionRequest 用）: `session_id` キーで `tool_name` 付き WAIT を即時記録、`UserPromptSubmit` 発火または agents ポーリングで解除
- [ ] `HookManager.swift`: Notification hook の自動登録を追加、既存 Stop hook 登録を更新
- [ ] `install.sh` / `uninstall.sh`: 2 hook 構成に追随

### Phase 3: 表示層の追随（CLI + Swift）

- [ ] `bin/claude-monitor.sh`: TSV v2 スキーマに追随（TTY 列 → セッション表示名）、BSY 表示の除去
- [ ] `SessionModel.swift` / `MenuBuilder.swift` / `MenuBarController.swift`: 同様に追随
- [ ] `README.md`: Status 表・How it works・Requirements（`claude` CLI v2.1.x 以降）を更新

規模は 10 タスク超・シェルと Swift の横断変更のため、実装は `orchestra-of-agents` で進める（`rules/implementation-flow.md` 準拠）。

## 受け入れ基準

- `bash tests/test-core.sh` が全パスする（フィクスチャで WAIT / RUN / DONE / idle の 4 状態 + `state`・`waitingFor` 欠落ケースを網羅）
- 実機確認: 承認待ちセッションを作り、メニューバーに ⚡（オレンジ）が 5 秒以内（Notification hook 有効時は即時）に表示される
- 実機確認: 承認不要の長時間ツール実行中に WAIT と誤表示されない（現行の既知バグの再現テスト）
- `./scripts/build.sh` が成功し、`swift test`（ClaudeMonitor/Tests）が全パスする

## やらないこと

- **transcript JSONL パースの温存・改良** — 公式非推奨のため全廃する。DONE の経過時間は Stop hook の記録時刻で代替する
- **`~/.claude/sessions/<PID>.json` の利用** — Claude Code 本体がリアルタイム更新するネイティブファイルだが undocumented のため、公式窓口である `claude agents --json` を優先する
- **旧 Claude Code（`claude agents` 非対応版）との後方互換** — Requirements を引き上げて対応しない
- **Homebrew 配布・リリース作業** — 本計画のスコープ外

## リスク

| リスク | 対応 |
|---|---|
| ~~`waitingFor` が interactive セッションの承認待ちで付かない可能性~~ | **解消済み**: Phase 0 実測で `status: "waiting"` + `waitingFor: "permission prompt"` が付くことを確認 |
| `claude agents --json` の出力形式変更 | 公式ドキュメント記載のインターフェースであり transcript より安定。jq で `// empty` の防御的パースを徹底する |
| ~~hook の解除タイミング（承認後に WAIT 表示が残る）~~ | **解消済み**: agents 側の `waitingFor` はダイアログ操作と同一秒で消えることを実測。hook 記録は agents ポーリング結果で常に上書きする |
| ユーザー既存の hooks 設定との共存（settings.json に多数の hook が登録済み） | HookManager は既存エントリを保持したまま追記する現行方式を維持し、テストで担保する |

## 付録: 調査結果詳細

2026-07-20 の調査記録。出典と実測データ。

### 実測（この Mac / claude v2.1.211）

- `claude agents --json` は background だけでなく **interactive セッションも全件返す**ことを確認（11 セッション: `busy` 3, `idle` 7, `shell` 1 相当）
- interactive エントリのキー実測: `cwd, kind, pid, sessionId, startedAt, status`（`state`/`waitingFor` は欠落し得る）。background エントリでは `state: "blocked"` を確認
- 現行方式の誤検知の実証: 稼働中セッションの transcript 最終 assistant メッセージが `stop_reason: "tool_use"`（承認待ちではないのに WAIT 判定条件に合致）
- `~/.claude/sessions/<PID>.json` は Claude Code 本体が `status`（`busy`/`idle`/`shell`）を `updatedAt` 付きでリアルタイム更新している（undocumented）
- 現環境では Stop hook の登録パスが `/Applications/ClaudeMonitor.app` 前提で空振りしており、state ディレクトリ自体が未作成だった

### 公式ドキュメント（code.claude.com/docs）

- **hooks.md / hooks-guide.md**: `Notification` hook の `notification_type` は `permission_prompt` / `idle_prompt` / `auth_success` / `elicitation_dialog` / `elicitation_complete` / `elicitation_response` / `agent_needs_input` (v2.1.198+) / `agent_completed` (v2.1.198+)。`PermissionRequest` hook は permission dialog 表示時に `tool_name` / `tool_input` / `permission_mode` 付きで発火。Stop hook は「response 完了時に発火・承認待ちや user interrupt では発火しない。API エラーは StopFailure」と明記
- **agent-view.md**: `claude agents --json` のスキーマ。`state: working|blocked|done|failed|stopped`、`status: generating|waiting`、`waitingFor: "permission prompt"|"input needed"|"sandbox request"|"worker request"|"dialog open"`
- **sessions.md**: transcript JSONL は「内部形式でバージョン間で変わる。直接パースは任意のリリースで壊れ得る」と明記
- **statusline.md**: statusline 入力 JSON に状態フィールドはなく、本用途には不向き
