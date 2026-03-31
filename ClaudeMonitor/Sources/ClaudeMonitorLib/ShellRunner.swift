import Foundation

/// シェルスクリプト経由でセッション情報を収集するサービス
class ShellRunner {
    let scriptsDirectory: URL

    init(scriptsDirectory: URL) {
        self.scriptsDirectory = scriptsDirectory
    }

    /// セッション情報を収集し、MonitorData として返す
    /// 1回の Process 実行で sessions と summary の両方を取得する（整合性のため）
    func collectData() async throws -> MonitorData {
        let corePath = scriptsDirectory.appendingPathComponent("claude-monitor-core.sh").path
        // source core.sh → DATA に collect 結果を格納 → sessions 出力 → separator → summary 出力
        let command = """
            source '\(corePath)' && \
            DATA=$(cm_collect_sessions) && \
            echo "$DATA" && \
            echo '---SEPARATOR---' && \
            echo "$DATA" | cm_compute_summary
            """

        let output = try await runShell(command)
        let parts = output.components(separatedBy: "---SEPARATOR---")

        guard parts.count == 2 else {
            throw ShellRunnerError.unexpectedOutput("SEPARATOR not found in output")
        }

        let sessionsTSV = parts[0].trimmingCharacters(in: .newlines)
        let summaryTSV = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)

        let sessions = [Session].parseSessions(from: sessionsTSV)

        guard let summary = Summary.parse(tsvLine: summaryTSV) else {
            throw ShellRunnerError.parseFailed("Failed to parse summary: \(summaryTSV)")
        }

        return MonitorData(sessions: sessions, summary: summary)
    }

    /// jq がインストールされているか確認
    func checkJqAvailable() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["jq"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// 汎用コマンド実行ヘルパー
    private func runShell(_ command: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                process.arguments = ["-c", command]

                let pipe = Pipe()
                let errorPipe = Pipe()
                process.standardOutput = pipe
                process.standardError = errorPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: ShellRunnerError.processLaunchFailed(error))
                    return
                }

                process.waitUntilExit()

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""

                if process.terminationStatus != 0 {
                    let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
                    let errorOutput = String(data: errorData, encoding: .utf8) ?? ""
                    continuation.resume(throwing: ShellRunnerError.nonZeroExit(
                        status: process.terminationStatus,
                        stderr: errorOutput
                    ))
                    return
                }

                continuation.resume(returning: output)
            }
        }
    }
}

/// ShellRunner のエラー型
enum ShellRunnerError: Error, LocalizedError {
    case processLaunchFailed(Error)
    case nonZeroExit(status: Int32, stderr: String)
    case unexpectedOutput(String)
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .processLaunchFailed(let error):
            return "Process launch failed: \(error.localizedDescription)"
        case .nonZeroExit(let status, let stderr):
            return "Process exited with status \(status): \(stderr)"
        case .unexpectedOutput(let message):
            return "Unexpected output: \(message)"
        case .parseFailed(let message):
            return "Parse failed: \(message)"
        }
    }
}
