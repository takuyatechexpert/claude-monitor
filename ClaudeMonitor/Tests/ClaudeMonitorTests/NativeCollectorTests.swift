import XCTest
@testable import ClaudeMonitorLib

// MARK: - StatusResolver Tests

/// NativeCollector.resolveStatus の振る舞いをテストする。
/// 振動問題の修正（transcript 優先ロジック）が核心。
final class StatusResolverTests: XCTestCase {

    private var collector: NativeCollector!

    override func setUp() {
        super.setUp()
        collector = NativeCollector()
    }

    override func tearDown() {
        collector = nil
        super.tearDown()
    }

    // MARK: - transcript 優先（振動修正の核心）

    /// endTurn + STAT=R → DONE（R フラグがあっても transcript が優先）
    func testEndTurnWithStatR_ReturnsDone() {
        let now = fixedNow
        let process = makeAggregatedProcess(cpu: 5.0, stat: "R+")
        let transcript = TranscriptResult(stopReason: .endTurn, lastActivityEpoch: now - 60)

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: now)

        XCTAssertEqual(status, SessionStatus.done)
    }

    /// toolUse + STAT=R → WAIT（R フラグがあっても transcript が優先）
    func testToolUseWithStatR_ReturnsWait() {
        let now = fixedNow
        let process = makeAggregatedProcess(cpu: 5.0, stat: "R+")
        let transcript = TranscriptResult(stopReason: .toolUse, lastActivityEpoch: now - 30)

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: now)

        XCTAssertEqual(status, SessionStatus.wait)
    }

    /// endTurn + 高 CPU → DONE（CPU が高くても transcript 優先）
    func testEndTurnWithHighCpu_ReturnsDone() {
        let now = fixedNow
        let process = makeAggregatedProcess(cpu: 10.0, stat: "S+")
        let transcript = TranscriptResult(stopReason: .endTurn, lastActivityEpoch: now - 120)

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: now)

        XCTAssertEqual(status, SessionStatus.done)
    }

    // MARK: - transcript unknown → CPU/STAT フォールバック

    /// unknown + CPU=10% → BSY
    func testUnknownWithHighCpu_ReturnsBusy() {
        let process = makeAggregatedProcess(cpu: 10.0, stat: "S+")
        let transcript = TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: fixedNow)

        XCTAssertEqual(status, SessionStatus.busy)
    }

    /// STAT=R + CPU < 1.0 → idle（低 CPU スパイク除外）
    func testStatRWithLowCpu_ReturnsIdle() {
        let process = makeAggregatedProcess(cpu: 0.3, stat: "R+")
        let transcript = TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: fixedNow)

        XCTAssertEqual(status, SessionStatus.idle)
    }

    /// transcript=nil + CPU=0.1% → idle
    func testNilTranscriptWithLowCpu_ReturnsIdle() {
        let process = makeAggregatedProcess(cpu: 0.1, stat: "S+")

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: nil, nowEpoch: fixedNow)

        XCTAssertEqual(status, SessionStatus.idle)
    }

    /// unknown + STAT=R + CPU >= 1.0 → RUN
    func testUnknownWithStatRAndModerateCpu_ReturnsRun() {
        let process = makeAggregatedProcess(cpu: 2.0, stat: "R+")
        let transcript = TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)

        let (status, _) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: fixedNow)

        XCTAssertEqual(status, SessionStatus.run)
    }

    // MARK: - elapsed 計算

    /// DONE の場合: now - lastActivityEpoch
    func testDoneStatus_CalculatesElapsed() {
        let now = fixedNow
        let process = makeAggregatedProcess(cpu: 0.0, stat: "S+")
        let transcript = TranscriptResult(stopReason: .endTurn, lastActivityEpoch: now - 300)

        let (status, elapsed) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: now)

        XCTAssertEqual(status, SessionStatus.done)
        XCTAssertEqual(elapsed, 300)
    }

    /// WAIT の場合: now - lastActivityEpoch
    func testWaitStatus_CalculatesElapsed() {
        let now = fixedNow
        let process = makeAggregatedProcess(cpu: 0.0, stat: "S+")
        let transcript = TranscriptResult(stopReason: .toolUse, lastActivityEpoch: now - 60)

        let (status, elapsed) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: now)

        XCTAssertEqual(status, SessionStatus.wait)
        XCTAssertEqual(elapsed, 60)
    }

    /// RUN/BSY/idle の場合: elapsed は nil
    func testRunStatus_ElapsedIsNil() {
        let process = makeAggregatedProcess(cpu: 2.0, stat: "R+")
        let transcript = TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)

        let (status, elapsed) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: fixedNow)

        XCTAssertEqual(status, SessionStatus.run)
        XCTAssertNil(elapsed)
    }

    /// lastActivityEpoch が nil の場合の DONE: elapsed は nil
    func testDoneWithNilEpoch_ElapsedIsNil() {
        let process = makeAggregatedProcess(cpu: 0.0, stat: "S+")
        let transcript = TranscriptResult(stopReason: .endTurn, lastActivityEpoch: nil)

        let (status, elapsed) = collector.resolveStatus(process: process, transcriptResult: transcript, nowEpoch: fixedNow)

        XCTAssertEqual(status, SessionStatus.done)
        XCTAssertNil(elapsed)
    }

    // MARK: - Helpers

    /// テスト用の固定 epoch（決定的なテストのため）
    private var fixedNow: Int { 1_700_000_000 }

    private func makeAggregatedProcess(
        tty: String = "s000",
        pid: Int = 12345,
        cpu: Double = 0.0,
        mem: Double = 1.0,
        stat: String = "S+",
        started: String = "10:00",
        cwd: String? = "/Users/test/projects/my-project",
        project: String = "my-project"
    ) -> AggregatedProcess {
        AggregatedProcess(
            tty: tty,
            pid: pid,
            cpu: cpu,
            mem: mem,
            stat: stat,
            started: started,
            cwd: cwd,
            project: project
        )
    }
}

// MARK: - TranscriptAnalyzer Tests

final class TranscriptAnalyzerTests: XCTestCase {

    private var tmpDir: URL!
    private var analyzer: TranscriptAnalyzer!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("TranscriptAnalyzerTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        analyzer = TranscriptAnalyzer(
            stateDir: tmpDir.appendingPathComponent("state").path,
            claudeDir: tmpDir.appendingPathComponent("claude").path
        )
        // state ディレクトリと claude ディレクトリを作成
        try! FileManager.default.createDirectory(
            atPath: tmpDir.appendingPathComponent("state").path,
            withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(
            atPath: tmpDir.appendingPathComponent("claude/sessions").path,
            withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
        analyzer = nil
        super.tearDown()
    }

    // MARK: - analyzeLastAssistant: stop_reason 判定

    /// stop_reason: "end_turn" → .endTurn
    func testStopReasonEndTurn() {
        let path = createTranscriptFile(lines: [
            #"{"role":"user","content":"hello"}"#,
            #"{"role":"assistant","stop_reason":"end_turn","timestamp":"2026-03-30T16:47:13.586Z","content":[{"type":"text","text":"hi"}]}"#,
        ])

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertEqual(result.stopReason, .endTurn)
    }

    /// stop_reason: "tool_use" → .toolUse
    func testStopReasonToolUse() {
        let path = createTranscriptFile(lines: [
            #"{"role":"assistant","stop_reason":"tool_use","timestamp":"2026-03-30T16:47:13Z","content":[{"type":"tool_use","name":"bash"}]}"#,
        ])

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertEqual(result.stopReason, .toolUse)
    }

    /// stop_reason が null でも content に "type":"tool_use" があれば .toolUse
    func testNullStopReasonWithToolUseContent() {
        let path = createTranscriptFile(lines: [
            #"{"role":"assistant","stop_reason":null,"timestamp":"2026-03-30T16:47:13Z","content":[{"type":"tool_use","name":"read"}]}"#,
        ])

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertEqual(result.stopReason, .toolUse)
    }

    /// stop_reason なし → .unknown
    func testNoStopReason() {
        let path = createTranscriptFile(lines: [
            #"{"role":"assistant","timestamp":"2026-03-30T16:47:13Z","content":[{"type":"text","text":"hello"}]}"#,
        ])

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertEqual(result.stopReason, .unknown)
    }

    // MARK: - analyzeLastAssistant: timestamp → epoch

    /// ISO 8601 with millis "2026-03-30T16:47:13.586Z" → epoch
    func testTimestampWithMillis() {
        let path = createTranscriptFile(lines: [
            #"{"role":"assistant","stop_reason":"end_turn","timestamp":"2026-03-30T16:47:13.586Z","content":[]}"#,
        ])

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertNotNil(result.lastActivityEpoch)
        // 2026-03-30T16:47:13Z (UTC)
        XCTAssertEqual(result.lastActivityEpoch, 1774889233)
    }

    /// ISO 8601 without millis "2026-03-30T16:47:13Z" → epoch
    func testTimestampWithoutMillis() {
        let path = createTranscriptFile(lines: [
            #"{"role":"assistant","stop_reason":"end_turn","timestamp":"2026-03-30T16:47:13Z","content":[]}"#,
        ])

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertNotNil(result.lastActivityEpoch)
        XCTAssertEqual(result.lastActivityEpoch, 1774889233)
    }

    // MARK: - analyzeLastAssistant: テール読み

    /// 大きなファイルの末尾から assistant 行を正しく取得
    func testTailReadFromLargeFile() {
        // 1000行の user メッセージ + 最後に assistant メッセージ
        var lines: [String] = []
        for i in 0..<1000 {
            lines.append(#"{"role":"user","content":"message \#(i)"}"#)
        }
        lines.append(#"{"role":"assistant","stop_reason":"end_turn","timestamp":"2026-03-30T16:47:13Z","content":[]}"#)

        let path = createTranscriptFile(lines: lines)

        let result = analyzer.analyzeLastAssistant(transcriptPath: path)

        XCTAssertEqual(result.stopReason, .endTurn)
        XCTAssertNotNil(result.lastActivityEpoch)
    }

    // MARK: - analyzeLastAssistant: エラーケース

    /// ファイル不在 → TranscriptResult(stopReason: .unknown, lastActivityEpoch: nil)
    func testFileNotFound() {
        let result = analyzer.analyzeLastAssistant(transcriptPath: "/nonexistent/path.jsonl")

        XCTAssertEqual(result.stopReason, .unknown)
        XCTAssertNil(result.lastActivityEpoch)
    }

    // MARK: - resolveTranscriptPath: state ファイル優先

    /// state ファイルが存在する場合 → state ファイルのパスを返す
    func testResolvePathPrefersStateFile() {
        let transcriptPath = createTranscriptFile(lines: [
            #"{"role":"assistant","stop_reason":"end_turn","timestamp":"2026-03-30T16:47:13Z","content":[]}"#,
        ])
        // state ファイル: 1行目=epoch, 2行目=transcript パス
        let stateFile = tmpDir.appendingPathComponent("state/s000")
        try! "\(Int(Date().timeIntervalSince1970))\n\(transcriptPath)".write(
            to: stateFile, atomically: true, encoding: .utf8)

        let resolved = analyzer.resolveTranscriptPath(pid: 12345, tty: "s000")

        XCTAssertEqual(resolved, transcriptPath)
    }

    /// state ファイルなし → sessions/{pid}.json フォールバック
    func testResolvePathFallsBackToSessionsFile() {
        // sessions/12345.json を作成
        let transcriptPath = createTranscriptFile(lines: [
            #"{"role":"assistant","stop_reason":"end_turn","content":[]}"#,
        ])
        let sessionsDir = tmpDir.appendingPathComponent("claude/sessions")
        // sessions/{pid}.json に sessionId と cwd を書き込む
        let sessionData: [String: Any] = [
            "sessionId": "test-session-id",
            "cwd": tmpDir.path,
        ]
        let sessionJson = try! JSONSerialization.data(withJSONObject: sessionData)
        try! sessionJson.write(to: sessionsDir.appendingPathComponent("12345.json"))

        // projects ディレクトリに transcript を配置
        let projectDir = tmpDir.path.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let projectsPath = tmpDir.appendingPathComponent("claude/projects/\(projectDir)")
        try! FileManager.default.createDirectory(at: projectsPath, withIntermediateDirectories: true)
        try! FileManager.default.copyItem(
            atPath: transcriptPath,
            toPath: projectsPath.appendingPathComponent("test-session-id.jsonl").path)

        let resolved = analyzer.resolveTranscriptPath(pid: 12345, tty: "s000")

        // sessions フォールバックパスが解決されることを検証
        XCTAssertNotNil(resolved)
    }

    /// state ファイルも sessions ファイルも存在しない → nil
    func testResolvePathReturnsNilWhenNoFiles() {
        let resolved = analyzer.resolveTranscriptPath(pid: 99999, tty: "s999")

        XCTAssertNil(resolved)
    }

    // MARK: - Helpers

    private func createTranscriptFile(lines: [String]) -> String {
        let content = lines.joined(separator: "\n")
        let filePath = tmpDir.appendingPathComponent("\(UUID().uuidString).jsonl").path
        try! content.write(toFile: filePath, atomically: true, encoding: .utf8)
        return filePath
    }
}

// MARK: - ProcessScanner Tests

final class ProcessScannerTests: XCTestCase {

    private var tmpDir: URL!
    private var scanner: ProcessScanner!

    override func setUp() {
        super.setUp()
        tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProcessScannerTests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        scanner = ProcessScanner(claudeDir: tmpDir.path)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tmpDir)
        scanner = nil
        super.tearDown()
    }

    // MARK: - parseProcessLine

    /// 正常な ps aux 行 → RawProcess
    func testParseValidProcessLine() {
        // ps aux format: USER PID %CPU %MEM VSZ RSS TTY STAT START TIME COMMAND
        let line = "user     12345  23.1  5.2  123456  78910 s000  S+   10:00AM   0:05.23 claude --resume"

        let result = scanner.parseProcessLine(line)

        XCTAssertNotNil(result)
        XCTAssertEqual(result?.pid, 12345)
        XCTAssertEqual(result?.cpu, 23.1)
        XCTAssertEqual(result?.mem, 5.2)
        XCTAssertEqual(result?.tty, "s000")
        XCTAssertEqual(result?.stat, "S+")
        XCTAssertEqual(result?.started, "10:00AM")
    }

    /// TTY が "??" → nil（除外）
    func testParseLineWithQuestionMarkTTY_ReturnsNil() {
        let line = "user     12345  23.1  5.2  123456  78910 ??    S    10:00AM   0:05.23 claude"

        let result = scanner.parseProcessLine(line)

        XCTAssertNil(result)
    }

    /// "claude" を含まない行は除外（parseProcessLine は claude フィルタリング含む場合）
    func testParseLineWithoutClaude_ReturnsNil() {
        let line = "user     12345  23.1  5.2  123456  78910 s000  S+   10:00AM   0:05.23 node server.js"

        let result = scanner.parseProcessLine(line)

        XCTAssertNil(result)
    }

    // MARK: - aggregateByTTY

    /// 同一 TTY の CPU/MEM 合算
    func testAggregate_SumsCpuAndMem() {
        let processes = [
            RawProcess(pid: 100, cpu: 10.0, mem: 2.0, tty: "s000", stat: "S+", started: "10:00"),
            RawProcess(pid: 101, cpu: 5.0, mem: 1.5, tty: "s000", stat: "S+", started: "10:01"),
        ]

        let aggregated = scanner.aggregateByTTY(processes)

        XCTAssertEqual(aggregated.count, 1)
        XCTAssertEqual(aggregated[0].tty, "s000")
        XCTAssertEqual(aggregated[0].cpu, 15.0, accuracy: 0.01)
        XCTAssertEqual(aggregated[0].mem, 3.5, accuracy: 0.01)
    }

    /// R フラグを持つ行の stat が優先される
    func testAggregate_PrefersRFlag() {
        let processes = [
            RawProcess(pid: 100, cpu: 10.0, mem: 2.0, tty: "s000", stat: "S+", started: "10:00"),
            RawProcess(pid: 101, cpu: 5.0, mem: 1.5, tty: "s000", stat: "R+", started: "10:01"),
        ]

        let aggregated = scanner.aggregateByTTY(processes)

        XCTAssertEqual(aggregated.count, 1)
        XCTAssertTrue(aggregated[0].stat.contains("R"))
    }

    /// 異なる TTY は別エントリとして返される
    func testAggregate_DifferentTTYs() {
        let processes = [
            RawProcess(pid: 100, cpu: 10.0, mem: 2.0, tty: "s000", stat: "S+", started: "10:00"),
            RawProcess(pid: 200, cpu: 5.0, mem: 1.5, tty: "s001", stat: "S+", started: "10:01"),
        ]

        let aggregated = scanner.aggregateByTTY(processes)

        XCTAssertEqual(aggregated.count, 2)
    }

    /// 最初に出現した PID が代表値として採用される
    func testAggregate_FirstPidIsRepresentative() {
        let processes = [
            RawProcess(pid: 100, cpu: 10.0, mem: 2.0, tty: "s000", stat: "S+", started: "10:00"),
            RawProcess(pid: 101, cpu: 5.0, mem: 1.5, tty: "s000", stat: "S+", started: "10:01"),
        ]

        let aggregated = scanner.aggregateByTTY(processes)

        XCTAssertEqual(aggregated[0].pid, 100)
    }

    // MARK: - deriveProjectName

    /// /Users/x/projects/foo → "foo"
    func testDeriveProjectName_Projects() {
        let result = ProcessScanner.deriveProjectName(from: "/Users/x/projects/foo")
        XCTAssertEqual(result, "foo")
    }

    /// /Users/x/private-projects/bar → "private-projects/bar"
    func testDeriveProjectName_PrivateProjects() {
        let result = ProcessScanner.deriveProjectName(from: "/Users/x/private-projects/bar")
        XCTAssertEqual(result, "private-projects/bar")
    }

    /// /private/var/... → "-"
    func testDeriveProjectName_PrivateVar() {
        let result = ProcessScanner.deriveProjectName(from: "/private/var/folders/xx/temp")
        XCTAssertEqual(result, "-")
    }

    /// nil → "-"
    func testDeriveProjectName_Nil() {
        let result = ProcessScanner.deriveProjectName(from: nil)
        XCTAssertEqual(result, "-")
    }
}

// MARK: - NativeCollector computeSummary Tests

final class ComputeSummaryTests: XCTestCase {

    // MARK: - 空配列

    /// 空配列 → total=0, 全て0
    func testEmptySessionsReturnsZeroSummary() {
        let summary = NativeCollector.computeSummary(from: [])

        XCTAssertEqual(summary.total, 0)
        XCTAssertEqual(summary.running, 0)
        XCTAssertEqual(summary.busy, 0)
        XCTAssertEqual(summary.wait, 0)
        XCTAssertEqual(summary.done, 0)
        XCTAssertEqual(summary.idle, 0)
        XCTAssertEqual(summary.totalCpu, 0.0)
        XCTAssertEqual(summary.totalMem, 0.0)
    }

    // MARK: - 各ステータスのカウント

    /// 各ステータスが正しくカウントされる
    func testCountsByStatus() {
        let sessions = [
            makeSession(status: .run, cpu: 10.0, mem: 2.0),
            makeSession(status: .busy, cpu: 5.0, mem: 1.0),
            makeSession(status: .wait, cpu: 0.0, mem: 1.5),
            makeSession(status: .done, cpu: 0.1, mem: 1.2),
            makeSession(status: .idle, cpu: 0.0, mem: 0.5),
        ]

        let summary = NativeCollector.computeSummary(from: sessions)

        XCTAssertEqual(summary.total, 5)
        XCTAssertEqual(summary.running, 1)
        XCTAssertEqual(summary.busy, 1)
        XCTAssertEqual(summary.wait, 1)
        XCTAssertEqual(summary.done, 1)
        XCTAssertEqual(summary.idle, 1)
    }

    // MARK: - CPU/MEM 合算

    /// CPU/MEM の合算が正しい
    func testCpuMemAggregation() {
        let sessions = [
            makeSession(status: .run, cpu: 10.5, mem: 2.3),
            makeSession(status: .run, cpu: 15.2, mem: 3.7),
            makeSession(status: .done, cpu: 0.1, mem: 1.0),
        ]

        let summary = NativeCollector.computeSummary(from: sessions)

        XCTAssertEqual(summary.total, 3)
        XCTAssertEqual(summary.running, 2)
        XCTAssertEqual(summary.done, 1)
        XCTAssertEqual(summary.totalCpu, 25.8, accuracy: 0.01)
        XCTAssertEqual(summary.totalMem, 7.0, accuracy: 0.01)
    }

    // MARK: - Helpers

    private func makeSession(
        tty: String = "s\(Int.random(in: 0...999))",
        status: SessionStatus,
        cpu: Double = 0.0,
        mem: Double = 0.0
    ) -> Session {
        Session(
            tty: tty,
            status: status,
            cpu: cpu,
            mem: mem,
            project: "test-project",
            started: "10:00",
            elapsed: nil
        )
    }
}
