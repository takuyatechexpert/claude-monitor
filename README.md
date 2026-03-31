# Claude Code Monitor

> **Note**
> This is an unofficial community tool and is not affiliated with or endorsed by Anthropic.

Claude Code のセッションをリアルタイムに監視する macOS メニューバーアプリ。

clawdちゃん（Claude のピクセルアート）がメニューバーに常駐し、複数セッションの状態（処理中 / 承認待ち / 完了 / アイドル）をひと目で確認できます。

## Features

- **メニューバー常駐**: clawdちゃんアイコンがセッション状態をリアルタイム表示（5秒間隔）
- **ドロップダウンメニュー**: クリックで各セッションの詳細を確認
- **承認待ち検知**: ツール承認待ち（WAIT）をオレンジ色で緊急表示
- **自動セットアップ**: 初回起動時に Stop hook を自動登録
- **ターミナル表示**: ピクセルアート付きの詳細ビュー（watch mode）も利用可能

## Requirements

- macOS 13.0 (Ventura) 以降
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
1. `~/.claude/settings.json` に Stop hook を登録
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
- RUN/BSY（実行中）のみの場合はセッション数を表示します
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
- **Sessions**: セッションごとの状態・プロジェクト名・CPU使用率
- **Actions**: リフレッシュ、ターミナルで開く
- **Settings**: Launch at Login、Stop Hook 状態

## ターミナル表示

```bash
# 1回表示
claude-monitor.sh

# watch mode（2秒間隔、デフォルト）
claude-monitor.sh --watch
claude-monitor.sh -w

# watch mode（5秒間隔）
claude-monitor.sh -w 5
```

## Status

| Badge  | 意味 |
|--------|------|
| `RUN`  | プロセスが Running 状態 |
| `BSY`  | CPU 5% 以上で処理中 |
| `WAIT` | ツール承認待ち（ユーザー入力待ち） |
| `DONE` | タスク完了（経過時間表示） |
| `idle` | アイドル（未完了 or 新規セッション） |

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

```
Claude Code の応答が停止
  → Stop hook 発火
  → $TMPDIR/claude-monitor-state/<tty> にタイムスタンプ + transcript パスを記録
  → monitor が transcript の stop_reason を確認
    → tool_use  → WAIT（ツール承認待ち）
    → end_turn  → DONE（タスク完了）+ 経過時間を表示
```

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
