import Cocoa

// MARK: - MenuBuilderDelegate

/// MenuBuilder からのアクションコールバック
protocol MenuBuilderDelegate: AnyObject {
    func menuBuilderDidRequestRefresh()
    func menuBuilderDidRequestOpenTerminal()
    func menuBuilderDidRequestQuit()
    func menuBuilderDidToggleSound()
}

// MARK: - MenuBuilder

/// MonitorData からドロップダウンメニューを構築する
class MenuBuilder: NSObject {
    weak var delegate: MenuBuilderDelegate?

    private let monoFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private let headerFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .medium)

    override init() {
        super.init()
    }

    /// MonitorData からメニューを構築
    /// data が nil の場合は「読み込み中」表示
    func buildMenu(
        data: MonitorData?,
        soundEnabled: Bool = true
    ) -> NSMenu {
        let menu = NSMenu()

        // データ未取得時
        guard let data = data else {
            let item = NSMenuItem(title: "Loading...", action: nil, keyEquivalent: "")
            item.attributedTitle = styledString("Loading...", font: monoFont, color: .secondaryLabelColor)
            menu.addItem(item)
            menu.addItem(.separator())
            addActionsSection(to: menu)
            addSettingsSection(to: menu, soundEnabled: soundEnabled)
            addFooterSection(to: menu)
            return menu
        }

        // セッションなし
        if data.sessions.isEmpty {
            let item = NSMenuItem(title: "No active sessions", action: nil, keyEquivalent: "")
            item.attributedTitle = styledString("No active sessions", font: monoFont, color: .secondaryLabelColor)
            menu.addItem(item)
            menu.addItem(.separator())
            addActionsSection(to: menu)
            addSettingsSection(to: menu, soundEnabled: soundEnabled)
            addFooterSection(to: menu)
            return menu
        }

        // Summary セクション
        addSummarySection(to: menu, summary: data.summary)
        menu.addItem(.separator())

        // Sessions セクション
        addSessionsSection(to: menu, sessions: data.sessions)
        menu.addItem(.separator())

        // Actions セクション
        addActionsSection(to: menu)

        // Settings セクション
        addSettingsSection(to: menu, soundEnabled: soundEnabled)

        // Footer
        addFooterSection(to: menu)

        return menu
    }

    // MARK: - Summary Section

    private func addSummarySection(to menu: NSMenu, summary: Summary) {
        let header = NSMenuItem(title: "Summary", action: nil, keyEquivalent: "")
        header.attributedTitle = styledString("📊 Summary", font: headerFont)
        menu.addItem(header)

        let statsText = String(
            format: "  Sessions: %d   CPU: %.1f%%   MEM: %.1f%%",
            summary.total, summary.totalCpu, summary.totalMem
        )
        let statsItem = NSMenuItem(title: statsText, action: nil, keyEquivalent: "")
        statsItem.attributedTitle = styledString(statsText, font: monoFont, color: .secondaryLabelColor)
        menu.addItem(statsItem)

        let breakdownText = String(
            format: "  🟢 %d Active  🟡 %d Busy  🟣 %d Wait  🔵 %d Done  ⚪ %d Idle",
            summary.running, summary.busy, summary.wait, summary.done, summary.idle
        )
        let breakdownItem = NSMenuItem(title: breakdownText, action: nil, keyEquivalent: "")
        breakdownItem.attributedTitle = styledString(breakdownText, font: monoFont)
        menu.addItem(breakdownItem)
    }

    // MARK: - Sessions Section

    private func addSessionsSection(to menu: NSMenu, sessions: [Session]) {
        let header = NSMenuItem(title: "Sessions", action: nil, keyEquivalent: "")
        header.attributedTitle = styledString("📋 Sessions", font: headerFont)
        menu.addItem(header)

        for session in sessions {
            let icon = statusIcon(for: session.status)
            let color = statusColor(for: session.status)

            // プロジェクト名を18文字に切り詰め・パディング
            let project = String(session.project.prefix(18))
                .padding(toLength: 18, withPad: " ", startingAt: 0)

            // 経過時間
            var elapsedStr = ""
            if let elapsed = session.elapsed {
                elapsedStr = "  \(Session.formatElapsed(elapsed)) ago"
            }

            let text = String(
                format: "  %@ %-4s  %@  CPU:%5.1f%%%@",
                icon,
                (session.status.rawValue as NSString).utf8String!,
                project,
                session.cpu,
                elapsedStr
            )

            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.attributedTitle = styledString(text, font: monoFont, color: color)
            menu.addItem(item)
        }
    }

    // MARK: - Actions Section

    private func addActionsSection(to menu: NSMenu) {
        let refreshItem = NSMenuItem(
            title: "Refresh",
            action: #selector(handleRefresh),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        refreshItem.attributedTitle = styledString("🔄 Refresh", font: monoFont)
        menu.addItem(refreshItem)

        let terminalItem = NSMenuItem(
            title: "Open in Terminal",
            action: #selector(handleOpenTerminal),
            keyEquivalent: ""
        )
        terminalItem.target = self
        terminalItem.attributedTitle = styledString("🖥  Open in Terminal", font: monoFont)
        menu.addItem(terminalItem)

        menu.addItem(.separator())
    }

    // MARK: - Settings Section

    private func addSettingsSection(to menu: NSMenu, soundEnabled: Bool) {
        let settingsHeader = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settingsHeader.attributedTitle = styledString("⚙️  Settings", font: headerFont)
        menu.addItem(settingsHeader)

        // Sound toggle
        let soundText = soundEnabled ? "  🔔 Sound: ON" : "  🔕 Sound: OFF"
        let soundItem = NSMenuItem(
            title: soundText,
            action: #selector(handleToggleSound),
            keyEquivalent: ""
        )
        soundItem.target = self
        soundItem.attributedTitle = styledString(soundText, font: monoFont)
        menu.addItem(soundItem)

        // Interval
        let intervalItem = NSMenuItem(title: "Interval", action: nil, keyEquivalent: "")
        intervalItem.attributedTitle = styledString("  Interval: 5s", font: monoFont, color: .secondaryLabelColor)
        menu.addItem(intervalItem)

        menu.addItem(.separator())
    }

    // MARK: - Footer Section

    private func addFooterSection(to menu: NSMenu) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let aboutText = "About Claude Monitor v\(version)"
        let aboutItem = NSMenuItem(title: aboutText, action: nil, keyEquivalent: "")
        aboutItem.attributedTitle = styledString(
            aboutText,
            font: monoFont,
            color: .secondaryLabelColor
        )
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(
            title: "Quit",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func handleRefresh() {
        delegate?.menuBuilderDidRequestRefresh()
    }

    @objc private func handleOpenTerminal() {
        delegate?.menuBuilderDidRequestOpenTerminal()
    }

    @objc private func handleQuit() {
        delegate?.menuBuilderDidRequestQuit()
    }

    @objc private func handleToggleSound() {
        delegate?.menuBuilderDidToggleSound()
    }

    // MARK: - Helpers

    private func statusIcon(for status: SessionStatus) -> String {
        switch status {
        case .run:  return "🟢"
        case .busy: return "🟡"
        case .wait: return "🟣"
        case .done: return "🔵"
        case .idle: return "⚪"
        }
    }

    private func statusColor(for status: SessionStatus) -> NSColor {
        switch status {
        case .run:  return NSColor(red: 0.196, green: 0.804, blue: 0.196, alpha: 1.0) // #32CD32
        case .busy: return NSColor(red: 1.0,   green: 0.843, blue: 0.0,   alpha: 1.0) // #FFD700
        case .wait: return NSColor(red: 0.729, green: 0.333, blue: 0.827, alpha: 1.0) // #BA55D3
        case .done: return NSColor(red: 0.255, green: 0.412, blue: 0.882, alpha: 1.0) // #4169E1
        case .idle: return .secondaryLabelColor
        }
    }

    private func styledString(_ text: String, font: NSFont, color: NSColor? = nil) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [.font: font]
        if let color = color {
            attributes[.foregroundColor] = color
        }
        return NSAttributedString(string: text, attributes: attributes)
    }
}
