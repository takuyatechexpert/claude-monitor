import AppKit

// MARK: - SessionStatus

/// セッションステータス
/// 注意: core.sh の TSV 出力に合わせ、idle のみ小文字。他は大文字。
/// これは core.sh の実装に起因する意図的な設計。
public enum SessionStatus: String {
    case run = "RUN"
    case wait = "WAIT"
    case done = "DONE"
    case idle = "idle"
}

// MARK: - Session

public struct Session {
    public let sessionId: String
    public let name: String
    public let status: SessionStatus
    public let cpu: Double
    public let mem: Double
    public let project: String
    public let started: String
    public let elapsed: Int?
    public let detail: String
}

extension Session {
    /// TSV v2 1行（9列）をパース。フィールド数不正やステータス不明なら nil を返す。
    /// 列: session_id, name, status, cpu, mem, project, started, elapsed, detail
    /// パース規約: elapsed が空文字 → nil、数値文字列 → Int。detail は空文字可（String のまま保持）
    public static func parse(tsvLine: String) -> Session? {
        let fields = tsvLine.split(separator: "\t", omittingEmptySubsequences: false)
            .map(String.init)

        guard fields.count == 9 else { return nil }

        guard let status = SessionStatus(rawValue: fields[2]) else { return nil }
        guard let cpu = Double(fields[3]) else { return nil }
        guard let mem = Double(fields[4]) else { return nil }

        let elapsed: Int?
        if fields[7].isEmpty {
            elapsed = nil
        } else if let value = Int(fields[7]) {
            elapsed = value
        } else {
            return nil
        }

        return Session(
            sessionId: fields[0],
            name: fields[1],
            status: status,
            cpu: cpu,
            mem: mem,
            project: fields[5],
            started: fields[6],
            elapsed: elapsed,
            detail: fields[8]
        )
    }

    /// 経過時間フォーマット（core.sh の cm_elapsed_fmt と同等）
    /// 例: 45 → "45s", 120 → "2m", 7200 → "2h", 86400 → "1d"
    public static func formatElapsed(_ seconds: Int) -> String {
        if seconds < 60 {
            return "\(seconds)s"
        } else if seconds < 3600 {
            return "\(seconds / 60)m"
        } else if seconds < 86400 {
            return "\(seconds / 3600)h"
        } else {
            return "\(seconds / 86400)d"
        }
    }
}

extension Array where Element == Session {
    /// TSV 複数行（改行区切り）をパース。不正行はスキップ。
    public static func parseSessions(from tsv: String) -> [Session] {
        tsv.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { Session.parse(tsvLine: String($0)) }
    }
}

// MARK: - Summary

public struct Summary {
    public let total: Int
    public let running: Int
    public let wait: Int
    public let done: Int
    public let idle: Int
    public let totalCpu: Double
    public let totalMem: Double
}

extension Summary {
    /// サマリー TSV v2 1行（7列）をパース。不正なら nil。
    /// 列: total, running, wait, done, idle, total_cpu, total_mem
    public static func parse(tsvLine: String) -> Summary? {
        let fields = tsvLine.split(separator: "\t", omittingEmptySubsequences: false)
            .map(String.init)

        guard fields.count == 7 else { return nil }

        guard let total = Int(fields[0]),
              let running = Int(fields[1]),
              let wait = Int(fields[2]),
              let done = Int(fields[3]),
              let idle = Int(fields[4]),
              let totalCpu = Double(fields[5]),
              let totalMem = Double(fields[6])
        else { return nil }

        return Summary(
            total: total,
            running: running,
            wait: wait,
            done: done,
            idle: idle,
            totalCpu: totalCpu,
            totalMem: totalMem
        )
    }
}

// MARK: - MonitorData

/// ShellRunner の戻り値
public struct MonitorData {
    public let sessions: [Session]
    public let summary: Summary

    public init(sessions: [Session], summary: Summary) {
        self.sessions = sessions
        self.summary = summary
    }
}

// MARK: - StatusDisplay

/// メニューバー表示用データ（匿名タプル回避）
public struct StatusDisplay {
    public let text: String?
    public let color: NSColor?

    public init(text: String?, color: NSColor?) {
        self.text = text
        self.color = color
    }
}
