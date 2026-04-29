import Foundation

// MARK: - RawProcess

/// ps aux の1行をパースした生データ
struct RawProcess {
    let pid: Int
    let cpu: Double
    let mem: Double
    let tty: String
    let stat: String
    let started: String
}

// MARK: - AggregatedProcess

/// TTY 単位で集約済みのプロセスデータ
struct AggregatedProcess {
    let tty: String
    let pid: Int
    let cpu: Double
    let mem: Double
    let stat: String
    let started: String
    let cwd: String?
    let project: String
}

// MARK: - ProcessScanner

class ProcessScanner {
    /// ~/.claude のパス（テスト時に差し替え可能）
    let claudeDir: String

    init(claudeDir: String = NSHomeDirectory() + "/.claude") {
        self.claudeDir = claudeDir
    }

    /// /bin/ps aux を実行し、claude プロセスを抽出・TTY集約して返す
    func scanClaudeProcesses() async throws -> [AggregatedProcess] {
        let output = try await runPs()
        let lines = output.components(separatedBy: "\n")

        var rawProcesses: [RawProcess] = []
        for line in lines {
            if let raw = parseProcessLine(line) {
                rawProcesses.append(raw)
            }
        }

        return aggregateByTTY(rawProcesses)
    }

    // MARK: - Internal (テスト用に公開)

    /// ps aux 出力行をパースして RawProcess を返す（nil = パース失敗/非対象行）
    func parseProcessLine(_ line: String) -> RawProcess? {
        // ps aux のフォーマット:
        // USER  PID  %CPU  %MEM  VSZ  RSS  TT  STAT  STARTED  TIME  COMMAND
        // 0     1    2     3     4    5    6   7     8        9     10...
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        let components = trimmed.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: true)
        guard components.count >= 11 else { return nil }

        guard let pid = Int(components[1]) else { return nil }
        guard let cpu = Double(components[2]) else { return nil }
        guard let mem = Double(components[3]) else { return nil }

        let tty = String(components[6])
        let stat = String(components[7])
        let started = String(components[8])
        let command = String(components[10])

        // TTY が "??" のプロセスはスキップ
        guard tty != "??" else { return nil }

        // claude プロセスのみ対象（claude-monitor は除外）
        guard command.contains("claude") && !command.contains("claude-monitor") else { return nil }

        return RawProcess(pid: pid, cpu: cpu, mem: mem, tty: tty, stat: stat, started: started)
    }

    /// RawProcess 配列を TTY 単位で集約
    func aggregateByTTY(_ processes: [RawProcess]) -> [AggregatedProcess] {
        // 出現順を保持するために配列で管理
        var ttyOrder: [String] = []
        var grouped: [String: [RawProcess]] = [:]

        for process in processes {
            if grouped[process.tty] == nil {
                ttyOrder.append(process.tty)
                grouped[process.tty] = []
            }
            grouped[process.tty]?.append(process)
        }

        var result: [AggregatedProcess] = []

        for tty in ttyOrder {
            guard let group = grouped[tty], let first = group.first else { continue }

            let totalCpu = group.reduce(0.0) { $0 + $1.cpu }
            let totalMem = group.reduce(0.0) { $0 + $1.mem }

            // R フラグを持つ行を優先
            let stat = group.first(where: { $0.stat.contains("R") })?.stat ?? first.stat

            // 代表 PID で cwd を取得
            let cwd = resolveCwd(pid: first.pid)

            // project: cwd から導出。group 内で "-" 以外があればそちらを優先
            var project = ProcessScanner.deriveProjectName(from: cwd)
            if project == "-" {
                // 他の PID の cwd からプロジェクト名を取得できるかチェック
                for proc in group.dropFirst() {
                    let otherCwd = resolveCwd(pid: proc.pid)
                    let otherProject = ProcessScanner.deriveProjectName(from: otherCwd)
                    if otherProject != "-" {
                        project = otherProject
                        break
                    }
                }
            }

            result.append(AggregatedProcess(
                tty: tty,
                pid: first.pid,
                cpu: totalCpu,
                mem: totalMem,
                stat: stat,
                started: first.started,
                cwd: cwd,
                project: project
            ))
        }

        return result
    }

    /// cwd からプロジェクト名を導出
    /// /Users/x/projects/foo → "foo"
    /// /Users/x/private-projects/bar → "private-projects/bar"
    /// /private/var/... → "-"
    /// nil → "-"
    static func deriveProjectName(from cwd: String?) -> String {
        guard let cwd = cwd, !cwd.isEmpty else { return "-" }

        // /private/var/, /var/, TMPDIR 配下は対象外
        let tmpDir = ProcessInfo.processInfo.environment["TMPDIR"] ?? "/tmp"
        if cwd.hasPrefix("/private/var/") || cwd.hasPrefix("/var/") || cwd.hasPrefix(tmpDir) {
            return "-"
        }

        // ".../projects/" を含む場合、その後ろを返す
        // 例: /Users/x/projects/foo → "foo"
        // 例: /Users/x/private-projects/bar → "private-projects/bar"
        //     → sed 's|.*/projects/||' は最後の "projects/" にマッチ
        if let range = cwd.range(of: "/projects/", options: .backwards) {
            // "projects/" より前の部分を確認して、private-projects 等のパターンを扱う
            let beforeProjects = cwd[..<range.lowerBound]
            let afterProjects = String(cwd[range.upperBound...])

            // "/private-projects/bar" のように projects の前にハイフンつき語があるケース
            if let lastSlash = beforeProjects.lastIndex(of: "/") {
                let dirName = String(beforeProjects[beforeProjects.index(after: lastSlash)...])
                if dirName.hasSuffix("-projects") || dirName.hasSuffix("_projects") {
                    // 例: private-projects/bar
                    return dirName + "/" + afterProjects
                }
            }

            return afterProjects.isEmpty ? "-" : afterProjects
        }

        // /Users/<username>/ プレフィックスを除去
        let homePattern = try? NSRegularExpression(pattern: "^/Users/[^/]+/")
        if let homePattern = homePattern {
            let nsRange = NSRange(cwd.startIndex..., in: cwd)
            let stripped = homePattern.stringByReplacingMatches(in: cwd, range: nsRange, withTemplate: "")
            return stripped.isEmpty ? "-" : stripped
        }

        return "-"
    }

    // MARK: - Private

    /// /bin/ps aux を実行して出力を返す
    private func runPs() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/ps")
                process.arguments = ["aux"]

                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }

                // readDataToEndOfFile を waitUntilExit より先に呼ぶ
                // （パイプバッファ溢れによるデッドロック防止）
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()

                let output = String(data: data, encoding: .utf8) ?? ""
                continuation.resume(returning: output)
            }
        }
    }

    /// PID の cwd を取得
    /// 1. sessions/{pid}.json の .cwd
    /// 2. lsof フォールバック
    private func resolveCwd(pid: Int) -> String? {
        // 1. sessions ファイルから取得
        let sessionFile = "\(claudeDir)/sessions/\(pid).json"
        if let data = FileManager.default.contents(atPath: sessionFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let cwd = json["cwd"] as? String, !cwd.isEmpty {
            return cwd
        }

        // 2. lsof フォールバック
        return resolveCwdViaLsof(pid: pid)
    }

    /// lsof -a -p {pid} -d cwd -Fn で cwd を取得
    private func resolveCwdViaLsof(pid: Int) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-a", "-p", "\(pid)", "-d", "cwd", "-Fn"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8) else { return nil }

        // lsof -Fn 出力: "n/path/to/cwd" の行を探す
        for line in output.components(separatedBy: "\n") {
            if line.hasPrefix("n/") {
                return String(line.dropFirst(1))
            }
        }

        return nil
    }
}
