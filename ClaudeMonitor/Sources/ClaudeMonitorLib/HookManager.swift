import Foundation

/// Claude Code の Stop hook 登録と LaunchAgent 管理を行うサービス
class HookManager {
    let hookScriptPath: URL

    private let settingsPath: String
    private let launchAgentPath: String
    private let launchAgentLabel = "com.claude-monitor.app"

    init(hookScriptPath: URL) {
        self.hookScriptPath = hookScriptPath
        self.settingsPath = NSHomeDirectory() + "/.claude/settings.json"
        self.launchAgentPath = NSHomeDirectory() + "/Library/LaunchAgents/com.claude-monitor.app.plist"
    }

    // MARK: - Stop Hook

    /// Stop hook が settings.json に登録済みか確認
    func isHookRegistered() -> Bool {
        guard let data = FileManager.default.contents(atPath: settingsPath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hooks = json["hooks"] as? [String: Any],
              let stopArray = hooks["Stop"] as? [[String: Any]] else {
            return false
        }

        let hookPath = hookScriptPath.path
        return stopArray.contains { entry in
            guard let innerHooks = entry["hooks"] as? [[String: Any]] else { return false }
            return innerHooks.contains { hook in
                guard let command = hook["command"] as? String else { return false }
                return command.contains("claude-stop-hook.sh") || command.contains(hookPath)
            }
        }
    }

    /// べき等な hook 登録
    /// - 未登録: hooks.Stop 配列に追加
    /// - 登録済みだがパスが異なる: パスを更新
    /// - 既に正しく登録済み: 何もしない
    func ensureHookRegistered() throws {
        let hookPath = hookScriptPath.path
        let fm = FileManager.default

        // settings.json を読み込み（存在しなければ空辞書）
        var json: [String: Any]
        if let data = fm.contents(atPath: settingsPath),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            json = parsed
        } else {
            json = [:]
        }

        var hooks = json["hooks"] as? [String: Any] ?? [:]
        var stopArray = hooks["Stop"] as? [[String: Any]] ?? []

        let hookCommand = hookPath
        let newHookEntry: [String: Any] = [
            "type": "command",
            "command": hookCommand,
            "timeout": 5000
        ]

        // 既存エントリを検索
        var found = false
        for (i, entry) in stopArray.enumerated() {
            guard var innerHooks = entry["hooks"] as? [[String: Any]] else { continue }
            for (j, hook) in innerHooks.enumerated() {
                guard let command = hook["command"] as? String else { continue }
                if command.contains("claude-stop-hook.sh") {
                    if command == hookCommand {
                        // 既に正しく登録済み
                        return
                    }
                    // パスが異なる → 更新
                    innerHooks[j] = newHookEntry
                    var updatedEntry = entry
                    updatedEntry["hooks"] = innerHooks
                    stopArray[i] = updatedEntry
                    found = true
                    break
                }
            }
            if found { break }
        }

        if !found {
            // 新規追加
            let stopEntry: [String: Any] = [
                "hooks": [newHookEntry]
            ]
            stopArray.append(stopEntry)
        }

        hooks["Stop"] = stopArray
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

    var errorDescription: String? {
        switch self {
        case .appPathNotFound:
            return "Could not resolve application path for LaunchAgent"
        }
    }
}
