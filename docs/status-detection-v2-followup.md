# ステータス検知 v2 フォローアップ（改善バックログ）

作成日: 2026-07-25

## 目的と結論

v2 刷新（`docs/status-detection-v2-plan.md`）のレビューで挙がった**非ブロッキング**の改善候補を記録する。いずれも動作に影響しないため v2 のスコープから除外した。着手する場合は 1 件ずつ独立の変更として扱う。

## 改善候補

1. **MenuBuilder のセッション行フォーマット** — `String(format: "%-4s", (rawValue as NSString).utf8String!)` は force unwrap + C 文字列で脆い。`%@` + `padding(toLength:)` へ置換する（`MenuBuilder.swift` addSessionsSection）
2. **HookManager の `.sortedKeys`** — settings.json 書き出しのたびに既存キー順が再整列され diff ノイズになる。キー順保持の書き出しを検討（`HookManager.swift` ensureHooksRegistered）
3. **バンドル版「Open in Terminal」が不動（既存バグ・v2 起因ではない）** — `MenuBarController.openInTerminal` は `Scripts/../bin/claude-monitor.sh` を探すが、`build.sh` は `Resources/Scripts/` 直下にコピーするため .app では未検出。Scripts/ 直下参照へ修正する
4. **isHookRegistered のループ内ファイル再読込** — 呼び出しごとに settings.json を読む。現状実害なし、リファクタ候補
5. **core の printf '%.1f' フォールバック** — BSD printf が不正入力時に出力しつつ rc=1 のため `|| printf '0.0'` で "0.00.0" になり得る（metrics は ps 由来で常に数値のため実質非到達の防御経路）。`awk` 整形へ寄せると消せる
6. **claude-stop-hook の jq に `2>/dev/null`** — 不正 stdin 時の stderr を抑止する（Claude Code 側でログ汚染しないように）

## 運用メモ

- 実データ検証で **2026-06-20 起動の background セッション 3 件が `state:"blocked"` のまま残存**しているのを確認（v2 では WAIT `blocked` として可視化される）。不要なら kill を推奨
- v2 の最終レビューで **Codex 別モデルレビューは OpenAI 認証切れ（401）のため未実施**（ユーザー判断でスキップ）。次回 `codex login` 後に本変更を含めてレビューすると盲点補完になる

## やらないこと

- Homebrew 配布・リリース作業（v2 計画から継続してスコープ外）
