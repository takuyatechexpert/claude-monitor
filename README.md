# Claude Code Monitor

> **Note**
> This is an unofficial community tool and is not affiliated with or endorsed by Anthropic.

Claude Code のセッションをリアルタイムに監視する macOS メニューバーアプリ。

clawdちゃん（Claude のピクセルアート）がメニューバーに常駐し、複数セッションの状態（処理中 / 承認待ち / 完了 / アイドル）をひと目で確認できます。

## Features

- **メニューバー常駐**: clawdちゃんアイコンがセッション状態をリアルタイム表示（5秒間隔）
- **ドロップダウンメニュー**: クリックで各セッションの詳細を確認
- **承認待ち検知**: ツール承認待ち（WAIT）をオレンジ色で緊急表示
- **自動セットアップ**: 初回起動時に Stop / PermissionRequest hook を自動登録
- **ターミナル表示**: ピクセルアート付きの詳細ビュー（watch mode）も利用可能

## Requirements

- macOS 13.0 (Ventura) 以降
- Claude Code CLI v2.1.x 以降（`claude agents --json` に対応したバージョン）
- `jq` (`brew install jq`)

## Install

### Homebrew（推奨）

```bash
brew tap <user>/claude-monitor
brew install --cask claude-monitor
```

### 手動ビルド

```bash
git clone <repo-url> ~/projects/claude-monitor
cd ~/projects/claude-monitor
./scripts/build.sh

# アプリを起動
open build/ClaudeMonitor.app

# Applications に配置する場合
cp -r build/ClaudeMonitor.app /Applications/
```

### ターミナル CLI のみ（メニューバーアプリなし）

```bash
cd ~/projects/claude-monitor
./install.sh
```

install.sh が行うこと:
1. `~/.claude/settings.json` に Stop / PermissionRequest hook を登録（既存 hook は保持）
2. シェル rc に PATH を追加
3. 状態ディレクトリ (`$TMPDIR/claude-monitor-state/`) を作成

## メニューバー表示

### clawdちゃんアイコン

メニューバーに clawdちゃんが常駐し、セッションの状態をリアルタイムで表示します。

### ステータス表示

対応が必要なものから優先順に表示されます:

| 表示 | 意味 | 優先度 |
|------|------|--------|
| ⚡N | WAIT: ツール承認待ち（即対応が必要） | 最優先 |
| ✓N | DONE: タスク完了 | 中 |
| 💤N | idle: アイドル状態 | 低 |

- WAIT がある場合、テキスト全体がオレンジ色になり緊急度を示します
- RUN（実行中）のみの場合はセッション数を表示します
- セッションがない場合は clawdちゃんアイコンのみ表示します

### 表示例

| 状態 | メニューバー |
|------|-------------|
| セッションなし | `[clawd]` |
| WAIT 2件 | `[clawd] ⚡2` (オレンジ) |
| WAIT 1 + DONE 2 | `[clawd] ⚡1 ✓2` (オレンジ) |
| DONE 3件 | `[clawd] ✓3` |
| idle 2件 | `[clawd] 💤2` |
| 全て実行中 | `[clawd] 3` |

### ドロップダウンメニュー

clawdちゃんアイコンをクリックすると詳細を表示:

- **Summary**: セッション数、CPU%、メモリ%、各ステータスの内訳
- **Sessions**: セッションごとの状態・セッション名・プロジェクト名・CPU使用率（WAIT の場合は待機理由 detail を `⚡` 付きで表示）
- **Actions**: リフレッシュ、ターミナルで開く
- **Settings**: 更新間隔（Interval）の表示。Stop / PermissionRequest hook は初回起動時に自動登録される

## ターミナル表示

```bash
# watch mode（1秒間隔、デフォルト。引数なしで起動）
claude-monitor.sh

# 1回だけ表示
claude-monitor.sh --once

# watch mode（5秒間隔）
claude-monitor.sh -w 5
```

## Status

セッション状態は `claude agents --json` の `status` / `state` を SSOT に判定します。

| Badge  | 意味 | 検知条件（agents） |
|--------|------|--------------------|
| `RUN`  | 応答生成中 | `status: busy` または `generating` |
| `WAIT` | ツール承認待ち（ユーザー入力待ち） | `status: waiting` または `state: blocked` |
| `DONE` | タスク完了（経過時間表示） | `status: idle` かつ Stop hook の記録あり |
| `idle` | アイドル（未完了 or 新規セッション） | `status: idle` かつ記録なし |

## Configuration

状態ディレクトリは環境変数で変更可能:

```bash
export CLAUDE_MONITOR_STATE_DIR="$TMPDIR/my-custom-state"
```

## Uninstall

### メニューバーアプリ

```bash
brew uninstall --cask claude-monitor
```

または `/Applications/ClaudeMonitor.app` を削除。

### ターミナル CLI

```bash
cd ~/projects/claude-monitor
./uninstall.sh
```

## How it works

検知は `claude agents --json` のポーリングを主軸とし、hook は補助的にタイムスタンプを記録します。

```
claude agents --json（5秒間隔でポーリング）
  → status: busy / generating            → RUN（応答生成中）
  → status: waiting / state: blocked      → WAIT（ツール承認待ち）
  → status: idle + Stop hook の記録あり    → DONE（完了 + 経過時間）
  → status: idle + 記録なし                → idle

hook（sessionId をキーに $TMPDIR/claude-monitor-state/ へ記録）
  → Stop 発火              → stop-<session_id>（完了時刻）
  → PermissionRequest 発火 → perm-<session_id>（承認待ち開始時刻 + ツール名）
```

WAIT の解除は agents ポーリング結果で常に上書きされるため、hook 側に削除処理は不要です。

## Project Structure

```
claude-monitor/
├── ClaudeMonitor/                  # Swift メニューバーアプリ
│   ├── Package.swift
│   ├── Sources/
│   │   ├── ClaudeMonitor/
│   │   │   └── main.swift
│   │   └── ClaudeMonitorLib/
│   │       ├── AppDelegate.swift
│   │       ├── SessionModel.swift
│   │       ├── ShellRunner.swift
│   │       ├── MenuBarController.swift
│   │       ├── MenuBuilder.swift
│   │       └── HookManager.swift
│   ├── Resources/
│   │   └── clawd.png              # clawdちゃんアイコン
│   └── Tests/
│       └── ClaudeMonitorTests/
├── bin/                            # ターミナル CLI
│   ├── claude-monitor.sh
│   ├── claude-stop-hook.sh
│   ├── claude-permission-hook.sh
│   └── claude-monitor-window.sh
├── lib/
│   └── claude-monitor-core.sh     # 共通データ収集ライブラリ
├── scripts/
│   └── build.sh                   # .app ビルドスクリプト
├── tests/
│   └── test-core.sh
├── install.sh                     # ターミナル CLI インストーラー
└── uninstall.sh
```

## Build

```bash
# ビルドのみ
./scripts/build.sh

# ビルド + zip パッケージング（リリース用）
VERSION=1.0.0 ./scripts/build.sh --zip
```
