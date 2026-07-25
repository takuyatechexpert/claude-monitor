import XCTest
@testable import ClaudeMonitorLib

// 仕様の真: design-contract.md §4 正規語彙 + §5.3 Swift API。
//   - SessionStatus: RUN / WAIT / DONE / idle の4値のみ（BSY は廃止）
//   - Session TSV v2（9列）: session_id name status cpu mem project started elapsed detail
//   - Summary TSV v2（7列）: total running wait done idle total_cpu total_mem（busy 廃止）

final class SessionStatusTests: XCTestCase {

    // MARK: - 正常系（4値）

    func testRunStatus() {
        XCTAssertEqual(SessionStatus(rawValue: "RUN"), .run)
    }

    func testWaitStatus() {
        XCTAssertEqual(SessionStatus(rawValue: "WAIT"), .wait)
    }

    func testDoneStatus() {
        XCTAssertEqual(SessionStatus(rawValue: "DONE"), .done)
    }

    /// idle は小文字（core.sh 準拠の意図的な設計）
    func testIdleStatusIsLowercase() {
        XCTAssertEqual(SessionStatus(rawValue: "idle"), .idle)
    }

    // MARK: - 異常系

    /// BSY は v2 で廃止（RUN に統合）→ nil
    func testBusyTokenIsRemoved() {
        XCTAssertNil(SessionStatus(rawValue: "BSY"))
    }

    func testUnknownStatusReturnsNil() {
        XCTAssertNil(SessionStatus(rawValue: "UNKNOWN"))
    }

    func testEmptyStringReturnsNil() {
        XCTAssertNil(SessionStatus(rawValue: ""))
    }

    /// 大文字の IDLE は不正（idle のみ小文字が正）
    func testUppercaseIdleReturnsNil() {
        XCTAssertNil(SessionStatus(rawValue: "IDLE"))
    }

    /// 小文字の run は不正（RUN のみ大文字が正）
    func testLowercaseRunReturnsNil() {
        XCTAssertNil(SessionStatus(rawValue: "run"))
    }
}

final class SessionParseTests: XCTestCase {

    // MARK: - 正常系（9列）

    func testParseRunWithoutElapsed() {
        // elapsed 空・detail 空
        let line = "sid-1\tsess-a\tRUN\t23.1\t5.2\tmy-project\t10:22\t\t"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.sessionId, "sid-1")
        XCTAssertEqual(session?.name, "sess-a")
        XCTAssertEqual(session?.status, .run)
        XCTAssertEqual(session?.cpu, 23.1)
        XCTAssertEqual(session?.mem, 5.2)
        XCTAssertEqual(session?.project, "my-project")
        XCTAssertEqual(session?.started, "10:22")
        XCTAssertNil(session?.elapsed)
        XCTAssertEqual(session?.detail, "")
    }

    func testParseWaitWithElapsedAndDetail() {
        let line = "sid-2\tsess-b\tWAIT\t0.0\t3.1\tother-project\t09:15\t300\tpermission prompt"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.sessionId, "sid-2")
        XCTAssertEqual(session?.name, "sess-b")
        XCTAssertEqual(session?.status, .wait)
        XCTAssertEqual(session?.cpu, 0.0)
        XCTAssertEqual(session?.mem, 3.1)
        XCTAssertEqual(session?.project, "other-project")
        XCTAssertEqual(session?.started, "09:15")
        XCTAssertEqual(session?.elapsed, 300)
        XCTAssertEqual(session?.detail, "permission prompt")
    }

    func testParseDoneWithElapsed() {
        let line = "sid-3\tsess-c\tDONE\t0.1\t2.8\tthird\t08:00\t7200\t"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.status, .done)
        XCTAssertEqual(session?.elapsed, 7200)
        XCTAssertEqual(session?.detail, "")
    }

    func testParseIdle() {
        let line = "sid-4\tsess-d\tidle\t0.0\t1.2\t-\t11:00\t\t"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.status, .idle)
        XCTAssertEqual(session?.project, "-")
        XCTAssertNil(session?.elapsed)
        XCTAssertEqual(session?.detail, "")
    }

    // MARK: - 異常系

    /// 8列（1列不足）→ nil
    func testParseTooFewFields() {
        let line = "sid-1\tsess-a\tRUN\t23.1\t5.2\tmy-project\t10:22\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    /// 10列（1列過剰）→ nil
    func testParseTooManyFields() {
        let line = "sid-1\tsess-a\tRUN\t23.1\t5.2\tmy-project\t10:22\t\t\textra"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseUnknownStatus() {
        let line = "sid-1\tsess-a\tUNKNOWN\t23.1\t5.2\tmy-project\t10:22\t\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    /// BSY は v2 で status として不正 → nil
    func testParseBusyStatusIsInvalid() {
        let line = "sid-1\tsess-a\tBSY\t23.1\t5.2\tmy-project\t10:22\t\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseNonNumericCpu() {
        let line = "sid-1\tsess-a\tRUN\tabc\t5.2\tmy-project\t10:22\t\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseNonNumericMem() {
        let line = "sid-1\tsess-a\tRUN\t23.1\txyz\tmy-project\t10:22\t\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    /// elapsed が数値でない（空でもない）→ nil
    func testParseNonNumericElapsed() {
        let line = "sid-1\tsess-a\tWAIT\t23.1\t5.2\tmy-project\t10:22\tabc\tdetail"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    /// elapsed 空文字 → nil（エラーではなく elapsed=nil のセッションになる）
    func testParseEmptyElapsedYieldsNilElapsed() {
        let line = "sid-1\tsess-a\tidle\t0.0\t1.2\t-\t11:00\t\t"
        let session = Session.parse(tsvLine: line)
        XCTAssertNotNil(session)
        XCTAssertNil(session?.elapsed)
    }

    func testParseEmptyString() {
        XCTAssertNil(Session.parse(tsvLine: ""))
    }
}

final class ParseSessionsTests: XCTestCase {

    func testParseMultipleSessions() {
        let tsv = "sid-1\tsess-a\tRUN\t23.1\t5.2\tmy-project\t10:22\t\t\n"
            + "sid-2\tsess-b\tWAIT\t0.0\t3.1\tother-project\t09:15\t300\tpermission prompt\n"
            + "sid-3\tsess-c\tDONE\t0.1\t2.8\tthird\t08:00\t7200\t\n"
            + "sid-4\tsess-d\tidle\t0.0\t1.2\t-\t11:00\t\t"

        let sessions = [Session].parseSessions(from: tsv)

        XCTAssertEqual(sessions.count, 4)
        XCTAssertEqual(sessions[0].sessionId, "sid-1")
        XCTAssertEqual(sessions[0].status, .run)
        XCTAssertEqual(sessions[1].sessionId, "sid-2")
        XCTAssertEqual(sessions[1].status, .wait)
        XCTAssertEqual(sessions[1].elapsed, 300)
        XCTAssertEqual(sessions[1].detail, "permission prompt")
        XCTAssertEqual(sessions[2].sessionId, "sid-3")
        XCTAssertEqual(sessions[2].status, .done)
        XCTAssertEqual(sessions[2].elapsed, 7200)
        XCTAssertEqual(sessions[3].sessionId, "sid-4")
        XCTAssertEqual(sessions[3].status, .idle)
    }

    func testParseEmptyString() {
        let sessions = [Session].parseSessions(from: "")
        XCTAssertTrue(sessions.isEmpty)
    }

    func testParseSkipsInvalidLines() {
        let tsv = "sid-1\tsess-a\tRUN\t23.1\t5.2\tmy-project\t10:22\t\t\n"
            + "INVALID_LINE\n"
            + "sid-2\tsess-b\tWAIT\t0.0\t3.1\tother\t09:15\t300\tpermission prompt"
        let sessions = [Session].parseSessions(from: tsv)

        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].sessionId, "sid-1")
        XCTAssertEqual(sessions[1].sessionId, "sid-2")
    }
}

final class SummaryParseTests: XCTestCase {

    // MARK: - 正常系（7列）

    func testParseSummary() {
        let line = "4\t1\t1\t1\t1\t23.2\t12.3"
        let summary = Summary.parse(tsvLine: line)

        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.total, 4)
        XCTAssertEqual(summary?.running, 1)
        XCTAssertEqual(summary?.wait, 1)
        XCTAssertEqual(summary?.done, 1)
        XCTAssertEqual(summary?.idle, 1)
        XCTAssertEqual(summary?.totalCpu, 23.2)
        XCTAssertEqual(summary?.totalMem, 12.3)
    }

    func testParseAllZeroSummary() {
        let line = "0\t0\t0\t0\t0\t0.0\t0.0"
        let summary = Summary.parse(tsvLine: line)

        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.total, 0)
        XCTAssertEqual(summary?.running, 0)
        XCTAssertEqual(summary?.wait, 0)
        XCTAssertEqual(summary?.done, 0)
        XCTAssertEqual(summary?.idle, 0)
        XCTAssertEqual(summary?.totalCpu, 0.0)
        XCTAssertEqual(summary?.totalMem, 0.0)
    }

    // MARK: - 異常系

    /// 6列（1列不足）→ nil
    func testParseTooFewFields() {
        let line = "4\t1\t1\t1\t1\t23.2"
        XCTAssertNil(Summary.parse(tsvLine: line))
    }

    /// 8列（busy 残骸などで1列過剰）→ nil
    func testParseTooManyFields() {
        let line = "4\t1\t1\t1\t1\t23.2\t12.3\t9"
        XCTAssertNil(Summary.parse(tsvLine: line))
    }

    func testParseNonNumericField() {
        let line = "4\t1\tabc\t1\t1\t23.2\t12.3"
        XCTAssertNil(Summary.parse(tsvLine: line))
    }

    func testParseEmptyString() {
        XCTAssertNil(Summary.parse(tsvLine: ""))
    }
}

final class FormatElapsedTests: XCTestCase {

    // 秒 (0-59)
    func testZeroSeconds() { XCTAssertEqual(Session.formatElapsed(0), "0s") }
    func testFortyFiveSeconds() { XCTAssertEqual(Session.formatElapsed(45), "45s") }
    func testFiftyNineSeconds() { XCTAssertEqual(Session.formatElapsed(59), "59s") }

    // 分 (60-3599)
    func testSixtySecondsIsOneMinute() { XCTAssertEqual(Session.formatElapsed(60), "1m") }
    func testTwoMinutes() { XCTAssertEqual(Session.formatElapsed(120), "2m") }
    func testFiftyNineMinutes() { XCTAssertEqual(Session.formatElapsed(3599), "59m") }

    // 時 (3600-86399)
    func testOneHour() { XCTAssertEqual(Session.formatElapsed(3600), "1h") }
    func testTwoHours() { XCTAssertEqual(Session.formatElapsed(7200), "2h") }
    func testTwentyThreeHours() { XCTAssertEqual(Session.formatElapsed(86399), "23h") }

    // 日 (86400+)
    func testOneDay() { XCTAssertEqual(Session.formatElapsed(86400), "1d") }
    func testTwoDays() { XCTAssertEqual(Session.formatElapsed(172800), "2d") }
}
