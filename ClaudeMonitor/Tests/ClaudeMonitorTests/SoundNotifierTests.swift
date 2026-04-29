import XCTest
@testable import ClaudeMonitorLib

// MARK: - Helper

private func makeSession(tty: String, status: String, elapsed: String = "") -> Session {
    let line = "\(tty)\t\(status)\t0.0\t1.0\tproject\t10:00\t\(elapsed)"
    return Session.parse(tsvLine: line)!
}

// MARK: - SoundNotifierTests

final class SoundNotifierTests: XCTestCase {

    private let userDefaultsKey = "SoundNotifierEnabled"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: userDefaultsKey)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: userDefaultsKey)
        super.tearDown()
    }

    // MARK: - 初回呼び出しは音を鳴らさない

    func testFirstCallReturnsInitializing() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("初回呼び出しで音が再生されてはいけない")
        })

        let sessions = [
            makeSession(tty: "s000", status: "DONE", elapsed: "100"),
            makeSession(tty: "s001", status: "WAIT", elapsed: "200"),
        ]

        let result = notifier.processSessionUpdate(sessions)
        XCTAssertEqual(result, .initializing)
    }

    func testFirstCallWithRunSessionsReturnsInitializing() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("初回呼び出しで音が再生されてはいけない")
        })

        let sessions = [makeSession(tty: "s000", status: "RUN")]
        let result = notifier.processSessionUpdate(sessions)
        XCTAssertEqual(result, .initializing)
    }

    // MARK: - RUN→DONE 変化で音が鳴る

    func testRunToDoneTransitionPlaysDoneSound() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: RUN 状態
        let initial = [makeSession(tty: "s000", status: "RUN")]
        _ = notifier.processSessionUpdate(initial)

        // 2回目: DONE に変化
        let updated = [makeSession(tty: "s000", status: "DONE", elapsed: "5")]
        let result = notifier.processSessionUpdate(updated)

        XCTAssertEqual(result, .played(.done))
        XCTAssertEqual(playedSounds, ["Glass"])
    }

    // MARK: - RUN→WAIT 変化で音が鳴る

    func testRunToWaitTransitionPlaysWaitSound() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: RUN 状態
        let initial = [makeSession(tty: "s000", status: "RUN")]
        _ = notifier.processSessionUpdate(initial)

        // 2回目: WAIT に変化
        let updated = [makeSession(tty: "s000", status: "WAIT", elapsed: "10")]
        let result = notifier.processSessionUpdate(updated)

        XCTAssertEqual(result, .played(.wait))
        XCTAssertEqual(playedSounds, ["Blow"])
    }

    // MARK: - 同じDONE状態が連続しても音が鳴らない

    func testSameDoneWithIncreasingElapsedDoesNotPlay() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: DONE (elapsed=100)
        _ = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "100")])

        // 2回目: DONE (elapsed=105 — 単調増加、同一イベント)
        let result = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "105")])

        XCTAssertEqual(result, .none)
        XCTAssertTrue(playedSounds.isEmpty)
    }

    func testSameWaitWithIncreasingElapsedDoesNotPlay() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: WAIT (elapsed=50)
        _ = notifier.processSessionUpdate([makeSession(tty: "s000", status: "WAIT", elapsed: "50")])

        // 2回目: WAIT (elapsed=55 — 単調増加、同一イベント)
        let result = notifier.processSessionUpdate([makeSession(tty: "s000", status: "WAIT", elapsed: "55")])

        XCTAssertEqual(result, .none)
        XCTAssertTrue(playedSounds.isEmpty)
    }

    // MARK: - elapsed が小さくなったら再通知

    func testDoneWithSmallerElapsedTriggersRenotification() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: DONE (elapsed=300)
        _ = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "300")])

        // 2回目: DONE (elapsed=310 — 単調増加、通知なし)
        let result1 = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "310")])
        XCTAssertEqual(result1, .none)

        // 3回目: DONE (elapsed=5 — リセット、新イベント)
        let result2 = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "5")])
        XCTAssertEqual(result2, .played(.done))
        XCTAssertEqual(playedSounds, ["Glass"])
    }

    func testWaitWithSmallerElapsedTriggersRenotification() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: WAIT (elapsed=200)
        _ = notifier.processSessionUpdate([makeSession(tty: "s000", status: "WAIT", elapsed: "200")])

        // 2回目: WAIT (elapsed=3 — リセット、新イベント)
        let result = notifier.processSessionUpdate([makeSession(tty: "s000", status: "WAIT", elapsed: "3")])
        XCTAssertEqual(result, .played(.wait))
        XCTAssertEqual(playedSounds, ["Blow"])
    }

    // MARK: - WAIT+DONE 同時変化は WAIT 優先で1回だけ

    func testWaitAndDoneSimultaneouslyPrefersWait() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: 2セッションとも RUN
        let initial = [
            makeSession(tty: "s000", status: "RUN"),
            makeSession(tty: "s001", status: "RUN"),
        ]
        _ = notifier.processSessionUpdate(initial)

        // 2回目: s000→WAIT, s001→DONE
        let updated = [
            makeSession(tty: "s000", status: "WAIT", elapsed: "10"),
            makeSession(tty: "s001", status: "DONE", elapsed: "20"),
        ]
        let result = notifier.processSessionUpdate(updated)

        XCTAssertEqual(result, .played(.wait))
        XCTAssertEqual(playedSounds.count, 1, "音は1回だけ再生される")
        XCTAssertEqual(playedSounds.first, "Blow")
    }

    // MARK: - isEnabled=false で音が鳴らない

    func testDisabledNotifierReturnsSuppressed() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("isEnabled=false のとき音が再生されてはいけない")
        })

        // 初回
        _ = notifier.processSessionUpdate([makeSession(tty: "s000", status: "RUN")])

        // isEnabled を false に
        notifier.isEnabled = false

        // 2回目: 状態変化があっても抑制
        let result = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "5")])
        XCTAssertEqual(result, .suppressed)
    }

    func testDisabledNotifierReturnsInitializingOnFirstCall() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("初回呼び出しで音が再生されてはいけない")
        })
        notifier.isEnabled = false

        // isEnabled=false でも初回は isFirstUpdate が優先され .initializing を返す
        let result = notifier.processSessionUpdate([makeSession(tty: "s000", status: "DONE", elapsed: "100")])
        XCTAssertEqual(result, .initializing)
    }

    // MARK: - 消えたセッションは前回状態から削除される

    func testDisappearedSessionIsRemovedFromPreviousState() {
        var playedSounds: [String] = []
        let notifier = SoundNotifier(soundPlayer: { name in
            playedSounds.append(name)
        })

        // 初回: s000=DONE, s001=RUN
        let initial = [
            makeSession(tty: "s000", status: "DONE", elapsed: "100"),
            makeSession(tty: "s001", status: "RUN"),
        ]
        _ = notifier.processSessionUpdate(initial)

        // 2回目: s000 が消え、s001 のみ
        let withoutS000 = [makeSession(tty: "s001", status: "RUN")]
        _ = notifier.processSessionUpdate(withoutS000)

        // 3回目: s000 が DONE で再出現
        // 消えたセッションは previousStates から削除されているため、
        // 再出現時は「前回状態なし = 新規セッション」として扱われる
        // 実装では新規セッションは通知対象外（初見スキップ）
        let reappeared = [
            makeSession(tty: "s000", status: "DONE", elapsed: "5"),
            makeSession(tty: "s001", status: "RUN"),
        ]
        let result = notifier.processSessionUpdate(reappeared)

        XCTAssertEqual(result, .none, "再出現セッションは新規扱いで通知対象外")
        XCTAssertTrue(playedSounds.isEmpty)
    }

    // MARK: - 変化なしは通知なし

    func testNoChangeReturnsNone() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("変化がないとき音が再生されてはいけない")
        })

        let sessions = [makeSession(tty: "s000", status: "RUN")]

        // 初回
        _ = notifier.processSessionUpdate(sessions)

        // 2回目: 同じ状態
        let result = notifier.processSessionUpdate(sessions)
        XCTAssertEqual(result, .none)
    }

    func testRunToRunDoesNotPlay() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("RUN→RUN で音が再生されてはいけない")
        })

        _ = notifier.processSessionUpdate([makeSession(tty: "s000", status: "RUN")])
        let result = notifier.processSessionUpdate([makeSession(tty: "s000", status: "RUN")])

        XCTAssertEqual(result, .none)
    }

    // MARK: - 空セッション

    func testEmptySessionsReturnsInitializingOnFirstCall() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("空セッションで音が再生されてはいけない")
        })

        let result = notifier.processSessionUpdate([])
        XCTAssertEqual(result, .initializing)
    }

    func testEmptySessionsReturnsNoneOnSubsequentCall() {
        let notifier = SoundNotifier(soundPlayer: { _ in
            XCTFail("空セッションで音が再生されてはいけない")
        })

        _ = notifier.processSessionUpdate([])
        let result = notifier.processSessionUpdate([])
        XCTAssertEqual(result, .none)
    }
}
