import Cocoa

public class AppDelegate: NSObject, NSApplicationDelegate {
    var menuBarController: MenuBarController!

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        print("Claude Monitor started")

        // 1. スクリプトパスを解決
        let scriptsDir = Self.resolveScriptsDirectory()

        // 2. サービス層を初期化（Stop hook 不要 — transcript 直接参照で WAIT/DONE 判定）
        let shellRunner = ShellRunner(scriptsDirectory: scriptsDir)
        let menuBuilder = MenuBuilder()

        // 3. UI コントローラーを初期化・開始
        menuBarController = MenuBarController(
            shellRunner: shellRunner,
            menuBuilder: menuBuilder
        )
        menuBuilder.delegate = menuBarController
        menuBarController.start()
    }

    // MARK: - Scripts Directory Resolution

    /// スクリプトパスの解決
    /// .app バンドル内: Bundle.main.resourceURL/Scripts/
    /// 開発時: 環境変数 CLAUDE_MONITOR_DEV_SCRIPTS または プロセスの cwd から推測
    static func resolveScriptsDirectory() -> URL {
        // 1. .app バンドル内の Scripts ディレクトリ
        if let resourceURL = Bundle.main.resourceURL {
            let scriptsURL = resourceURL.appendingPathComponent("Scripts")
            if FileManager.default.fileExists(atPath: scriptsURL.path) {
                return scriptsURL
            }
        }

        // 2. 環境変数での指定（開発時）
        if let devScripts = ProcessInfo.processInfo.environment["CLAUDE_MONITOR_DEV_SCRIPTS"] {
            return URL(fileURLWithPath: devScripts)
        }

        // 3. cwd ベースの推測（開発時フォールバック）
        // Package.swift の親ディレクトリ → claude-monitor/lib/
        let cwd = FileManager.default.currentDirectoryPath
        let cwdURL = URL(fileURLWithPath: cwd)

        // ClaudeMonitor/ 内から実行されている場合 → 親の lib/
        let parentLib = cwdURL.deletingLastPathComponent().appendingPathComponent("lib")
        if FileManager.default.fileExists(atPath: parentLib.path) {
            return parentLib
        }

        // claude-monitor/ ルートから実行されている場合
        let directLib = cwdURL.appendingPathComponent("lib")
        if FileManager.default.fileExists(atPath: directLib.path) {
            return directLib
        }

        // フォールバック: cwd をそのまま返す
        print("Claude Monitor: Warning — could not resolve scripts directory, using cwd")
        return cwdURL
    }
}
