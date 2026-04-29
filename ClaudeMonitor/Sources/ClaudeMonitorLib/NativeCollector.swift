import Foundation

/// SessionCollector のネイティブ実装（core.sh を置き換え）
class NativeCollector: SessionCollector {
    let processScanner: ProcessScanner
    let transcriptAnalyzer: TranscriptAnalyzer

    init(
        processScanner: ProcessScanner = ProcessScanner(),
        transcriptAnalyzer: TranscriptAnalyzer = TranscriptAnalyzer()
    ) {
        self.processScanner = processScanner
        self.transcriptAnalyzer = transcriptAnalyzer
    }

    func collectData() async throws -> MonitorData {
        let processes = try await processScanner.scanClaudeProcesses()

        let nowEpoch = Int(Date().timeIntervalSince1970)
        var sessions: [Session] = []

        for process in processes {
            let transcriptPath = transcriptAnalyzer.resolveTranscriptPath(
                pid: process.pid,
                tty: process.tty
            )

            let transcriptResult: TranscriptResult?
            if let path = transcriptPath {
                transcriptResult = transcriptAnalyzer.analyzeLastAssistant(transcriptPath: path)
            } else {
                transcriptResult = nil
            }

            let (status, elapsed) = resolveStatus(
                process: process,
                transcriptResult: transcriptResult,
                nowEpoch: nowEpoch
            )

            sessions.append(Session(
                tty: process.tty,
                status: status,
                cpu: process.cpu,
                mem: process.mem,
                project: process.project,
                started: process.started,
                elapsed: elapsed
            ))
        }

        let summary = NativeCollector.computeSummary(from: sessions)
        return MonitorData(sessions: sessions, summary: summary)
    }

    // MARK: - StatusResolver

    /// transcript 優先のステータス判定
    func resolveStatus(
        process: AggregatedProcess,
        transcriptResult: TranscriptResult?,
        nowEpoch: Int
    ) -> (status: SessionStatus, elapsed: Int?) {
        // Step 1: transcript の stopReason で判定
        if let result = transcriptResult {
            switch result.stopReason {
            case .endTurn:
                let elapsed = computeElapsed(lastEpoch: result.lastActivityEpoch, nowEpoch: nowEpoch)
                return (.done, elapsed)
            case .toolUse:
                let elapsed = computeElapsed(lastEpoch: result.lastActivityEpoch, nowEpoch: nowEpoch)
                return (.wait, elapsed)
            case .unknown:
                break  // Step 2 へ
            }
        }

        // Step 2: CPU/STAT で判定
        if process.cpu >= 5.0 {
            return (.busy, nil)
        }
        if process.stat.contains("R") && process.cpu >= 1.0 {
            return (.run, nil)
        }
        return (.idle, nil)
    }

    /// elapsed 計算（負の値は0クランプ）
    private func computeElapsed(lastEpoch: Int?, nowEpoch: Int) -> Int? {
        guard let lastEpoch = lastEpoch, lastEpoch > 0 else { return nil }
        let elapsed = nowEpoch - lastEpoch
        return max(elapsed, 0)
    }

    // MARK: - Summary

    /// Session 配列からサマリーを計算
    static func computeSummary(from sessions: [Session]) -> Summary {
        var running = 0, busy = 0, wait = 0, done = 0, idle = 0
        var totalCpu = 0.0, totalMem = 0.0

        for session in sessions {
            switch session.status {
            case .run:  running += 1
            case .busy: busy += 1
            case .wait: wait += 1
            case .done: done += 1
            case .idle: idle += 1
            }
            totalCpu += session.cpu
            totalMem += session.mem
        }

        return Summary(
            total: sessions.count,
            running: running,
            busy: busy,
            wait: wait,
            done: done,
            idle: idle,
            totalCpu: totalCpu,
            totalMem: totalMem
        )
    }
}
