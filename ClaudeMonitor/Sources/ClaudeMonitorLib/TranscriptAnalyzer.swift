import Foundation

// MARK: - StopReason

/// transcript の stop_reason 判定結果
enum StopReason {
    case endTurn    // "stop_reason":"end_turn"
    case toolUse    // "stop_reason":"tool_use" または "type":"tool_use"
    case unknown    // 上記以外
}

// MARK: - TranscriptResult

/// transcript 解析結果
struct TranscriptResult {
    let stopReason: StopReason
    let lastActivityEpoch: Int?  // assistant メッセージの timestamp → epoch 秒
}

// MARK: - TranscriptAnalyzer

class TranscriptAnalyzer {
    /// stateDir: $TMPDIR/claude-monitor-state のパス（テスト時に差し替え可能）
    let stateDir: String
    /// claudeDir: ~/.claude のパス
    let claudeDir: String

    /// timestamp パース用 DateFormatter（ISO 8601）
    private static let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    init(stateDir: String? = nil, claudeDir: String = NSHomeDirectory() + "/.claude") {
        if let stateDir = stateDir {
            self.stateDir = stateDir
        } else {
            let tmpDir = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
            self.stateDir = tmpDir + "claude-monitor-state"
        }
        self.claudeDir = claudeDir
    }

    /// PID + TTY から transcript ファイルパスを解決
    func resolveTranscriptPath(pid: Int, tty: String) -> String? {
        // 1. Stop hook state ファイルを優先
        let stateFile = "\(stateDir)/\(tty)"
        if let stateContent = try? String(contentsOfFile: stateFile, encoding: .utf8) {
            let lines = stateContent.components(separatedBy: "\n")
            if lines.count >= 2 {
                let transcriptPath = lines[1]
                if !transcriptPath.isEmpty && FileManager.default.fileExists(atPath: transcriptPath) {
                    return transcriptPath
                }
            }
        }

        // 2. フォールバック: sessions/{pid}.json → sessionId + cwd → projects/{dir}/{sessionId}.jsonl
        let sessionFile = "\(claudeDir)/sessions/\(pid).json"
        guard let data = FileManager.default.contents(atPath: sessionFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionId = json["sessionId"] as? String, !sessionId.isEmpty,
              let cwd = json["cwd"] as? String, !cwd.isEmpty
        else {
            return nil
        }

        // cwd → projects ディレクトリ名に変換: /Users/foo/projects/bar → -Users-foo-projects-bar
        let projectsDirName = convertCwdToDirectoryName(cwd)
        let transcriptPath = "\(claudeDir)/projects/\(projectsDirName)/\(sessionId).jsonl"

        if FileManager.default.fileExists(atPath: transcriptPath) {
            return transcriptPath
        }

        return nil
    }

    /// transcript JSONL の末尾から最新の assistant メッセージを解析
    /// ファイル不在・読み取り失敗・assistant 行なしの場合: TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)
    func analyzeLastAssistant(transcriptPath: String) -> TranscriptResult {
        let defaultResult = TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)

        // テール読み: FileHandle で末尾 64KB
        guard let fileHandle = FileHandle(forReadingAtPath: transcriptPath) else {
            return defaultResult
        }
        defer { fileHandle.closeFile() }

        let tailSize: UInt64 = 64 * 1024
        let fileSize = fileHandle.seekToEndOfFile()

        if fileSize == 0 {
            return defaultResult
        }

        let offset: UInt64 = fileSize > tailSize ? fileSize - tailSize : 0
        fileHandle.seek(toFileOffset: offset)
        let tailData = fileHandle.readDataToEndOfFile()

        guard let tailString = String(data: tailData, encoding: .utf8) else {
            return defaultResult
        }

        // 逆方向に "role":"assistant" を含む最終行を検索
        let lines = tailString.components(separatedBy: "\n")
        var lastAssistantLine: String?
        for line in lines.reversed() {
            if line.contains("\"role\":\"assistant\"") {
                lastAssistantLine = line
                break
            }
        }

        guard let assistantLine = lastAssistantLine else {
            return defaultResult
        }

        // stop_reason 判定: 文字列検索（JSON パーサー不使用 — 制御文字対策）
        let stopReason = determineStopReason(from: assistantLine)

        // timestamp 抽出: "timestamp":"..." を正規表現で抽出 → ISO 8601 → epoch
        let lastActivityEpoch = extractTimestampEpoch(from: assistantLine)

        return TranscriptResult(stopReason: stopReason, lastActivityEpoch: lastActivityEpoch)
    }

    // MARK: - Private

    /// cwd を projects ディレクトリ名に変換
    /// /Users/foo/projects/bar → -Users-foo-projects-bar
    private func convertCwdToDirectoryName(_ cwd: String) -> String {
        // sed 's|[/._]|-|g' と同等
        var result = cwd
        for char: Character in ["/", ".", "_"] {
            result = result.replacingOccurrences(of: String(char), with: "-")
        }
        return result
    }

    /// stop_reason を文字列検索で判定
    /// 優先順位:
    /// 1. "stop_reason":"tool_use" → .toolUse
    /// 2. "stop_reason":"end_turn" → .endTurn
    /// 3. "type":"tool_use" → .toolUse
    /// 4. それ以外 → .unknown
    private func determineStopReason(from line: String) -> StopReason {
        if line.contains("\"stop_reason\":\"tool_use\"") {
            return .toolUse
        } else if line.contains("\"stop_reason\":\"end_turn\"") {
            return .endTurn
        } else if line.contains("\"type\":\"tool_use\"") {
            return .toolUse
        }
        return .unknown
    }

    /// timestamp を正規表現で抽出し epoch 秒に変換
    private func extractTimestampEpoch(from line: String) -> Int? {
        // "timestamp":"2026-03-30T16:47:13.586Z" のようなパターンを抽出
        guard let regex = try? NSRegularExpression(pattern: "\"timestamp\":\"([^\"]+)\""),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line)
        else {
            return nil
        }

        let timestampStr = String(line[range])

        // ミリ秒部分を除去: "2026-03-30T16:47:13.586Z" → "2026-03-30T16:47:13Z"
        let cleaned: String
        if let dotRange = timestampStr.range(of: #"\.\d+Z$"#, options: .regularExpression) {
            cleaned = timestampStr.replacingCharacters(in: dotRange, with: "Z")
        } else {
            cleaned = timestampStr
        }

        // ISO 8601 → epoch
        // DateFormatter の "+0000" 形式に合わせるため "Z" を "+0000" に置換
        let normalized = cleaned.replacingOccurrences(of: "Z", with: "+0000")
        guard let date = TranscriptAnalyzer.isoFormatter.date(from: normalized) else {
            return nil
        }

        return Int(date.timeIntervalSince1970)
    }
}
