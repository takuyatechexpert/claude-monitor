import XCTest
@testable import ClaudeMonitorLib

final class SessionStatusTests: XCTestCase {

    // MARK: - SessionStatus 正常系

    func testRunStatus() {
        XCTAssertEqual(SessionStatus(rawValue: "RUN"), .run)
    }

    func testBusyStatus() {
        XCTAssertEqual(SessionStatus(rawValue: "BSY"), .busy)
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

    // MARK: - SessionStatus 異常系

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

    // MARK: - Session.parse(tsvLine:) 正常系

    func testParseFullTsvLineWithoutElapsed() {
        let line = "s000\tRUN\t23.1\t5.2\tmy-project\t10:22\t"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.tty, "s000")
        XCTAssertEqual(session?.status, .run)
        XCTAssertEqual(session?.cpu, 23.1)
        XCTAssertEqual(session?.mem, 5.2)
        XCTAssertEqual(session?.project, "my-project")
        XCTAssertEqual(session?.started, "10:22")
        XCTAssertNil(session?.elapsed)
    }

    func testParseLineWithElapsed() {
        let line = "s001\tWAIT\t0.0\t3.1\tother-project\t09:15\t300"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.tty, "s001")
        XCTAssertEqual(session?.status, .wait)
        XCTAssertEqual(session?.cpu, 0.0)
        XCTAssertEqual(session?.mem, 3.1)
        XCTAssertEqual(session?.project, "other-project")
        XCTAssertEqual(session?.started, "09:15")
        XCTAssertEqual(session?.elapsed, 300)
    }

    func testParseDoneStatusWithElapsed() {
        let line = "s002\tDONE\t0.1\t2.8\tthird\t08:00\t7200"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.status, .done)
        XCTAssertEqual(session?.elapsed, 7200)
    }

    func testParseIdleStatus() {
        let line = "s003\tidle\t0.0\t1.2\t-\t11:00\t"
        let session = Session.parse(tsvLine: line)

        XCTAssertNotNil(session)
        XCTAssertEqual(session?.status, .idle)
        XCTAssertEqual(session?.project, "-")
        XCTAssertNil(session?.elapsed)
    }

    // MARK: - Session.parse(tsvLine:) 異常系

    func testParseInsufficientFields() {
        // 6フィールド（elapsedフィールドが欠落）
        let line = "s000\tRUN\t23.1\t5.2\tmy-project\t10:22"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseUnknownStatus() {
        let line = "s000\tUNKNOWN\t23.1\t5.2\tmy-project\t10:22\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseNonNumericCpu() {
        let line = "s000\tRUN\tabc\t5.2\tmy-project\t10:22\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseNonNumericMem() {
        let line = "s000\tRUN\t23.1\txyz\tmy-project\t10:22\t"
        XCTAssertNil(Session.parse(tsvLine: line))
    }

    func testParseEmptyString() {
        XCTAssertNil(Session.parse(tsvLine: ""))
    }
}

final class ParseSessionsTests: XCTestCase {

    // MARK: - parseSessions(from:) 正常系

    /// 設計契約書 §7 の4行サンプルデータ
    func testParseMultipleSessions() {
        let tsv = "s000\tRUN\t23.1\t5.2\tmy-project\t10:22\t\n"
            + "s001\tWAIT\t0.0\t3.1\tother-project\t09:15\t300\n"
            + "s002\tDONE\t0.1\t2.8\tthird\t08:00\t7200\n"
            + "s003\tidle\t0.0\t1.2\t-\t11:00\t"

        let sessions = [Session].parseSessions(from: tsv)

        XCTAssertEqual(sessions.count, 4)
        XCTAssertEqual(sessions[0].tty, "s000")
        XCTAssertEqual(sessions[0].status, .run)
        XCTAssertEqual(sessions[1].tty, "s001")
        XCTAssertEqual(sessions[1].status, .wait)
        XCTAssertEqual(sessions[1].elapsed, 300)
        XCTAssertEqual(sessions[2].tty, "s002")
        XCTAssertEqual(sessions[2].status, .done)
        XCTAssertEqual(sessions[2].elapsed, 7200)
        XCTAssertEqual(sessions[3].tty, "s003")
        XCTAssertEqual(sessions[3].status, .idle)
    }

    func testParseEmptyString() {
        let sessions = [Session].parseSessions(from: "")
        XCTAssertTrue(sessions.isEmpty)
    }

    func testParseSkipsInvalidLines() {
        let tsv = "s000\tRUN\t23.1\t5.2\tmy-project\t10:22\t\nINVALID_LINE\ns001\tWAIT\t0.0\t3.1\tother-project\t09:15\t300"
        let sessions = [Session].parseSessions(from: tsv)

        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].tty, "s000")
        XCTAssertEqual(sessions[1].tty, "s001")
    }
}

final class SummaryParseTests: XCTestCase {

    // MARK: - Summary.parse(tsvLine:) 正常系

    /// 設計契約書 §7 のサマリーデータ
    func testParseSummary() {
        let line = "4\t1\t0\t1\t1\t1\t23.2\t12.3"
        let summary = Summary.parse(tsvLine: line)

        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.total, 4)
        XCTAssertEqual(summary?.running, 1)
        XCTAssertEqual(summary?.busy, 0)
        XCTAssertEqual(summary?.wait, 1)
        XCTAssertEqual(summary?.done, 1)
        XCTAssertEqual(summary?.idle, 1)
        XCTAssertEqual(summary?.totalCpu, 23.2)
        XCTAssertEqual(summary?.totalMem, 12.3)
    }

    func testParseAllZeroSummary() {
        let line = "0\t0\t0\t0\t0\t0\t0.0\t0.0"
        let summary = Summary.parse(tsvLine: line)

        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.total, 0)
        XCTAssertEqual(summary?.running, 0)
        XCTAssertEqual(summary?.busy, 0)
        XCTAssertEqual(summary?.wait, 0)
        XCTAssertEqual(summary?.done, 0)
        XCTAssertEqual(summary?.idle, 0)
        XCTAssertEqual(summary?.totalCpu, 0.0)
        XCTAssertEqual(summary?.totalMem, 0.0)
    }

    // MARK: - Summary.parse(tsvLine:) 異常系

    func testParseInsufficientFields() {
        // 7フィールド（8つ必要）
        let line = "4\t1\t0\t1\t1\t1\t23.2"
        XCTAssertNil(Summary.parse(tsvLine: line))
    }

    func testParseEmptyString() {
        XCTAssertNil(Summary.parse(tsvLine: ""))
    }

    func testParseNonNumericField() {
        let line = "4\t1\t0\tabc\t1\t1\t23.2\t12.3"
        XCTAssertNil(Summary.parse(tsvLine: line))
    }
}

final class FormatElapsedTests: XCTestCase {

    // MARK: - formatElapsed 秒 (0-59)

    func testZeroSeconds() {
        XCTAssertEqual(Session.formatElapsed(0), "0s")
    }

    func testFortyFiveSeconds() {
        XCTAssertEqual(Session.formatElapsed(45), "45s")
    }

    func testFiftyNineSeconds() {
        XCTAssertEqual(Session.formatElapsed(59), "59s")
    }

    // MARK: - formatElapsed 分 (60-3599)

    func testSixtySecondsIsOneMinute() {
        XCTAssertEqual(Session.formatElapsed(60), "1m")
    }

    func testTwoMinutes() {
        XCTAssertEqual(Session.formatElapsed(120), "2m")
    }

    func testFiftyNineMinutes() {
        XCTAssertEqual(Session.formatElapsed(3599), "59m")
    }

    // MARK: - formatElapsed 時 (3600-86399)

    func testOneHour() {
        XCTAssertEqual(Session.formatElapsed(3600), "1h")
    }

    func testTwoHours() {
        XCTAssertEqual(Session.formatElapsed(7200), "2h")
    }

    func testTwentyThreeHours() {
        XCTAssertEqual(Session.formatElapsed(86399), "23h")
    }

    // MARK: - formatElapsed 日 (86400+)

    func testOneDay() {
        XCTAssertEqual(Session.formatElapsed(86400), "1d")
    }

    func testTwoDays() {
        XCTAssertEqual(Session.formatElapsed(172800), "2d")
    }
}
