import Cocoa

/// NSStatusItem を管理し、Timer で SessionCollector を呼び出すコントローラー
class MenuBarController: NSObject, MenuBuilderDelegate {
    let statusItem: NSStatusItem
    let collector: SessionCollector
    let menuBuilder: MenuBuilder
    let soundNotifier: SoundNotifier
    /// openInTerminal 用のスクリプトディレクトリ（AppDelegate から注入）
    var scriptsDirectory: URL?
    private var timer: Timer?
    private var currentData: MonitorData?

    init(collector: SessionCollector, menuBuilder: MenuBuilder, soundNotifier: SoundNotifier) {
        self.collector = collector
        self.menuBuilder = menuBuilder
        self.soundNotifier = soundNotifier
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        setupIcon()
    }

    // MARK: - Lifecycle

    /// Timer 開始（5秒間隔）+ 初回即時更新
    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    /// Timer 停止
    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Refresh

    /// 即時データ更新
    func refresh() {
        Task {
            do {
                let data = try await collector.collectData()
                await MainActor.run {
                    self.currentData = data
                    self.updateStatusBar(with: data.summary)
                    // DEBUG: セッション状態をログ出力
                    for s in data.sessions {
                        print("  [\(s.tty)] \(s.status.rawValue) cpu=\(s.cpu) elapsed=\(s.elapsed.map(String.init) ?? "nil") project=\(s.project)")
                    }
                    let result = self.soundNotifier.processSessionUpdate(data.sessions)
                    if result != .none && result != .initializing {
                        print("  🔊 SoundNotifier: \(result)")
                    }
                }
            } catch {
                await MainActor.run {
                    self.currentData = nil
                    self.updateStatusBarError()
                }
                print("Claude Monitor: data collection failed — \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Status Display

    /// Summary からメニューバー表示テキストを組み立て
    /// WAIT > DONE > idle の優先順
    func buildStatusDisplay(from summary: Summary) -> StatusDisplay {
        // セッションなし → テキストなし
        guard summary.total > 0 else {
            return StatusDisplay(text: nil, color: nil)
        }

        var parts: [String] = []

        if summary.wait > 0 {
            parts.append("⚡\(summary.wait)")
        }
        if summary.done > 0 {
            parts.append("✓\(summary.done)")
        }
        if summary.idle > 0 {
            parts.append("💤\(summary.idle)")
        }

        // 全て RUN/BSY の場合はセッション数を表示
        if parts.isEmpty {
            parts.append("\(summary.total)")
        }

        let text = parts.joined(separator: " ")
        let color: NSColor? = summary.wait > 0 ? .orange : nil

        return StatusDisplay(text: text, color: color)
    }

    // MARK: - MenuBuilderDelegate

    func menuBuilderDidRequestRefresh() {
        refresh()
    }

    func menuBuilderDidRequestOpenTerminal() {
        openInTerminal()
    }

    func menuBuilderDidRequestQuit() {
        NSApp.terminate(nil)
    }

    func menuBuilderDidToggleSound() {
        soundNotifier.isEnabled.toggle()
    }

    // MARK: - Private

    private func setupIcon() {
        guard let button = statusItem.button else { return }

        // Resources/clawd.png を Bundle から読み込む
        if let iconPath = Bundle.main.path(forResource: "clawd", ofType: "png"),
           let image = NSImage(contentsOfFile: iconPath) {
            image.size = NSSize(width: 22, height: 14)
            image.isTemplate = false  // カラー画像として表示
            button.image = image
            button.imagePosition = .imageLeft
        }

        statusItem.menu = nil
        button.action = #selector(statusItemClicked(_:))
        button.target = self
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let menu = menuBuilder.buildMenu(
            data: currentData,
            soundEnabled: soundNotifier.isEnabled
        )
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        // メニュー閉じた後にリセット（次回クリックで再構築するため）
        statusItem.menu = nil
    }

    private func updateStatusBar(with summary: Summary) {
        guard let button = statusItem.button else { return }
        let display = buildStatusDisplay(from: summary)

        if let text = display.text {
            let attrs: [NSAttributedString.Key: Any]
            if let color = display.color {
                attrs = [.foregroundColor: color]
            } else {
                attrs = [:]
            }
            button.attributedTitle = NSAttributedString(string: " \(text)", attributes: attrs)
        } else {
            button.title = ""
        }

    }

    private func updateStatusBarError() {
        guard let button = statusItem.button else { return }
        button.attributedTitle = NSAttributedString(
            string: " ?",
            attributes: [.foregroundColor: NSColor.gray]
        )
    }

    private func openInTerminal() {
        // Terminal.app で claude-monitor.sh --watch を起動
        // open -a Terminal は --args を引数として渡せないため、一時ランチャースクリプトを生成する
        guard let scriptsDir = scriptsDirectory else {
            print("Claude Monitor: scriptsDirectory is nil, cannot open Terminal")
            return
        }
        let binDir = scriptsDir.deletingLastPathComponent().appendingPathComponent("bin")
        let monitorScript = binDir.appendingPathComponent("claude-monitor.sh").path

        // 一時ランチャースクリプトを生成
        let tmpDir = FileManager.default.temporaryDirectory
        let launcher = tmpDir.appendingPathComponent("claude-monitor-launcher-\(UUID().uuidString).sh")
        let script = """
            #!/bin/zsh
            rm -f "\(launcher.path)"
            exec "\(monitorScript)" --watch
            """

        do {
            try script.write(to: launcher, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: launcher.path
            )

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", "Terminal", launcher.path]
            try process.run()
        } catch {
            print("Claude Monitor: Failed to open Terminal — \(error.localizedDescription)")
        }
    }
}
