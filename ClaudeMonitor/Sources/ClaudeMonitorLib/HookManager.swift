import Foundation

/// Claude Code の hook 登録（Stop / PermissionRequest）と LaunchAgent 管理を行うサービス
class HookManager {
    /// hook スクリプトの配置ディレクトリ（.app では Scripts/、開発時は lib/）
    let scriptsDirectory: URL

    private let settingsPath: String
    private let launchAgentPath: String
    private let launchAgentLabel = "com.claude-monitor.app"

    /// 登録対象の hook 定義（イベント名 ↔ スクリプトファイル名）
    private static let hookDefinitions: [(event: String, scriptName: String)] = [
        ("Stop", "claude-stop-hook.sh"),
        ("PermissionRequest", "claude-permission-hook.sh")
    ]

    init(scriptsDirectory: URL) {
        self.scriptsDirectory = scriptsDirectory
        // テスト時は CLAUDE_MONITOR_SETTINGS で一時ファイルに差し替え可能（実 settings.json を汚さない）
        if let override = ProcessInfo.processInfo.environment["CLAUDE_MONITOR_SETTINGS"], !override.isEmpty {
            self.settingsPath = override
        } else {
            self.settingsPath = NSHomeDirectory() + "/.claude/settings.json"
        }
        self.launchAgentPath = NSHomeDirectory() + "/Library/LaunchAgents/com.claude-monitor.app.plist"
    }

    // MARK: - Hook Registration

    /// hook スクリプトの絶対パスを解決
    private func hookScriptPath(for scriptName: String) -> URL {
        scriptsDirectory.appendingPathComponent(scriptName)
    }

    /// 指定イベントの hook が settings.json に登録済みか確認。
    /// 判定はコマンド文字列に scriptName を含むかで行う。
    func isHookRegistered(event: String, scriptName: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: settingsPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any],
              let eventArray = hooks[event] as? [[String: Any]] else {
            return false
        }

        return eventArray.contains { entry in
            guard let innerHooks = entry["hooks"] as? [[String: Any]] else { return false }
            return innerHooks.contains { hook in
                guard let command = hook["command"] as? String else { return false }
                return command.contains(scriptName)
            }
        }
    }

    /// Stop / PermissionRequest の 2 hook をべき等に登録する。
    /// - hook スクリプトが存在しないイベントは登録を skip（開発時に lib/ の死にパスを実 settings.json へ登録する事故を防ぐ）
    /// - hook ごとに個別判定（Stop 登録済みでも PermissionRequest 未登録なら追記）
    /// - scriptName を含む既存エントリのコマンドが期待パスと異なる（v1 の死にパス等の stale）場合は、
    ///   該当 inner hook のみを期待エントリで置換し自己修復する（無関係な兄弟・他エントリは一切触らない）
    /// - 既存 settings.json の他エントリは保持（additive merge）
    func ensureHooksRegistered() throws {
        let fm = FileManager.default

        // settings.json を読み込む。
        // - ファイルが存在しない → 空辞書から新規作成
        // - ファイルは存在するがパース不能 → throw して中断（[:] 書き戻しでユーザーの既存設定を全消去しないため）
        var json: [String: Any]
        if let data = fm.contents(atPath: settingsPath) {
            guard let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw HookManagerError.settingsUnparsable(settingsPath)
            }
            json = parsed
        } else {
            json = [:]
        }

        var hooks = json["hooks"] as? [String: Any] ?? [:]
        var didChange = false

        for definition in Self.hookDefinitions {
            let scriptURL = hookScriptPath(for: definition.scriptName)

            // hook スクリプトが存在しなければ skip（死にパス登録防止）
            guard fm.fileExists(atPath: scriptURL.path) else { continue }

            let expectedCommand = scriptURL.path
            let newHookEntry: [String: Any] = [
                "type": "command",
                "command": expectedCommand,
                "timeout": 5
            ]

            var eventArray = hooks[definition.event] as? [[String: Any]] ?? []

            // scriptName を含む既存 inner hook を探す。
            // - 期待パスと完全一致 → 何もしない
            // - stale（不一致）→ 該当 inner hook のみを期待エントリで置換（兄弟 hook は保持）
            // - 見つからない → 新規エントリを追記
            var handled = false
            search: for (entryIdx, entry) in eventArray.enumerated() {
                guard var innerHooks = entry["hooks"] as? [[String: Any]] else { continue }
                for (hookIdx, hook) in innerHooks.enumerated() {
                    guard let command = hook["command"] as? String,
                          command.contains(definition.scriptName) else { continue }
                    handled = true
                    if command == expectedCommand {
                        break search  // 既に正しく登録済み
                    }
                    // stale パス → 該当 inner hook のみ差し替え（自己修復）
                    innerHooks[hookIdx] = newHookEntry
                    var updatedEntry = entry
                    updatedEntry["hooks"] = innerHooks
                    eventArray[entryIdx] = updatedEntry
                    hooks[definition.event] = eventArray
                    didChange = true
                    break search
                }
            }

            if !handled {
                eventArray.append(["hooks": [newHookEntry]])
                hooks[definition.event] = eventArray
                didChange = true
            }
        }

        guard didChange else { return }

        json["hooks"] = hooks

        // ディレクトリが存在しなければ作成
        let settingsDir = (settingsPath as NSString).deletingLastPathComponent
        if !fm.fileExists(atPath: settingsDir) {
            try fm.createDirectory(atPath: settingsDir, withIntermediateDirectories: true)
        }

        // 書き出し（pretty print で可読性を維持）
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: settingsPath))
    }

    // MARK: - Launch at Login

    /// LaunchAgent plist の有無で判定
    func isLaunchAtLoginEnabled() -> Bool {
        return FileManager.default.fileExists(atPath: launchAgentPath)
    }

    /// LaunchAgent plist の生成/削除
    func setLaunchAtLogin(_ enabled: Bool) throws {
        let fm = FileManager.default

        if enabled {
            // アプリのパスを取得
            guard let appPath = resolveAppPath() else {
                throw HookManagerError.appPathNotFound
            }

            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [appPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]

            // LaunchAgents ディレクトリが存在しなければ作成
            let launchAgentDir = (launchAgentPath as NSString).deletingLastPathComponent
            if !fm.fileExists(atPath: launchAgentDir) {
                try fm.createDirectory(atPath: launchAgentDir, withIntermediateDirectories: true)
            }

            let data = try PropertyListSerialization.data(
                fromPropertyList: plist,
                format: .xml,
                options: 0
            )
            try data.write(to: URL(fileURLWithPath: launchAgentPath))
        } else {
            // plist を削除
            if fm.fileExists(atPath: launchAgentPath) {
                try fm.removeItem(atPath: launchAgentPath)
            }
        }
    }

    // MARK: - Private

    /// アプリバンドルのパスを解決
    /// .app バンドル内で実行されている場合: Bundle.main.bundlePath
    /// それ以外: 実行バイナリのパス
    private func resolveAppPath() -> String? {
        let bundle = Bundle.main
        if bundle.bundlePath.hasSuffix(".app") {
            return bundle.bundlePath
        }
        // 開発時: バイナリのパスを返す
        return bundle.executablePath
    }
}

/// HookManager のエラー型
enum HookManagerError: Error, LocalizedError {
    case appPathNotFound
    case settingsUnparsable(String)

    var errorDescription: String? {
        switch self {
        case .appPathNotFound:
            return "Could not resolve application path for LaunchAgent"
        case .settingsUnparsable(let path):
            return "Existing settings.json could not be parsed; aborting to avoid overwriting user settings: \(path)"
        }
    }
}
