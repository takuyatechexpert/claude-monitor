import AppKit

// MARK: - SoundType

/// 通知音の種類
enum SoundType {
    case done  // Glass
    case wait  // Blow

    var soundName: String {
        switch self {
        case .done: return "Glass"
        case .wait: return "Blow"
        }
    }
}

// MARK: - NotificationResult

/// processSessionUpdate の結果
enum NotificationResult: Equatable {
    case none           // 通知なし
    case initializing   // 初回呼び出し（状態初期化のみ）
    case played(SoundType)  // 通知音を再生
    case suppressed     // isEnabled=false で抑制
}

// MARK: - SoundNotifier

/// 通知音の判定・再生を担当するクラス
/// メインスレッドから呼ぶこと（MainActor.run 内で使用される前提）
class SoundNotifier {
    /// 音再生関数の型（テスト時にモック可能）
    typealias SoundPlayer = (_ soundName: String) -> Void

    /// 前回状態の保持用
    private struct SessionSnapshot {
        let status: SessionStatus
        let elapsed: Int?
    }

    /// 前回のセッション状態（キー: TTY）
    private var previousStates: [String: SessionSnapshot] = [:]

    /// 通知済みステータス（キー: TTY）— 同じステータスへの再通知を抑制
    private var notifiedStatus: [String: SessionStatus] = [:]

    /// RUN/BSY 連続カウント（キー: TTY）— 2回連続で安定とみなし notifiedStatus をクリア
    private var activeStreakCount: [String: Int] = [:]

    /// 初回呼び出しフラグ
    private var isFirstUpdate = true

    /// 音再生関数
    private let soundPlayer: SoundPlayer

    /// 通知音のON/OFF（UserDefaultsで永続化）
    var isEnabled: Bool {
        get {
            // UserDefaults に未登録の場合は true（デフォルト ON）
            if UserDefaults.standard.object(forKey: "SoundNotifierEnabled") == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: "SoundNotifierEnabled")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "SoundNotifierEnabled")
        }
    }

    /// 初期化（デフォルトは NSSound で再生）
    init(soundPlayer: SoundPlayer? = nil) {
        self.soundPlayer = soundPlayer ?? { soundName in
            NSSound(named: NSSound.Name(soundName))?.play()
        }
    }

    /// セッション一覧を受け取り、前回との差分で音を鳴らす
    /// - 初回呼び出し時は状態初期化のみ（音を抑制）
    /// - 返り値: 通知が発生したかどうか（テスト用）
    @discardableResult
    func processSessionUpdate(_ sessions: [Session]) -> NotificationResult {
        // 初回は状態初期化のみ（既存 DONE/WAIT を notifiedStatus に記録して振動抑制）
        if isFirstUpdate {
            isFirstUpdate = false
            updatePreviousStates(sessions)
            for session in sessions {
                if session.status == .done || session.status == .wait {
                    notifiedStatus[session.tty] = session.status
                }
            }
            return .initializing
        }

        // 変化検知
        var hasWaitNotification = false
        var hasDoneNotification = false

        for session in sessions {
            let current = SessionSnapshot(status: session.status, elapsed: session.elapsed)
            let tty = session.tty

            // RUN/BSY の連続カウントを更新
            if current.status == .run || current.status == .busy {
                activeStreakCount[tty] = (activeStreakCount[tty] ?? 0) + 1
                // 2回連続 RUN/BSY = 安定した作業再開 → 通知済みステータスをクリア
                if (activeStreakCount[tty] ?? 0) >= 2 {
                    notifiedStatus.removeValue(forKey: tty)
                }
            } else {
                activeStreakCount[tty] = 0
            }

            if let previous = previousStates[tty] {
                // 前回状態あり → 変化を判定
                if previous.status != current.status {
                    // ステータスが変わった
                    if current.status == .wait {
                        // 既に WAIT で通知済みなら抑制
                        if notifiedStatus[tty] != .wait {
                            hasWaitNotification = true
                        }
                    } else if current.status == .done {
                        // 既に DONE で通知済みなら抑制
                        if notifiedStatus[tty] != .done {
                            hasDoneNotification = true
                        }
                    }
                } else if current.status == .done || current.status == .wait {
                    // 同じステータスが継続 → elapsed で新イベント判定
                    // elapsed が前回より小さい = epoch がリセットされた = 新イベント
                    if let currentElapsed = current.elapsed,
                       let previousElapsed = previous.elapsed,
                       currentElapsed < previousElapsed {
                        if current.status == .wait {
                            hasWaitNotification = true
                        } else {
                            hasDoneNotification = true
                        }
                    }
                }
            } else {
                // 新しいセッション（前回状態なし）→ 通知対象外（初見）
                // ただし状態は記録する（updatePreviousStates で処理）
            }
        }

        // 前回状態を更新（消えたセッションは削除される）
        updatePreviousStates(sessions)

        // 通知判定
        let shouldNotify = hasWaitNotification || hasDoneNotification
        guard shouldNotify else {
            return .none
        }

        // isEnabled チェック
        guard isEnabled else {
            return .suppressed
        }

        // WAIT 優先で1回だけ再生
        let soundType: SoundType = hasWaitNotification ? .wait : .done
        soundPlayer(soundType.soundName)

        // 通知済みステータスを記録（振動による再通知を抑制）
        for session in sessions {
            if session.status == .done || session.status == .wait {
                notifiedStatus[session.tty] = session.status
            }
        }

        return .played(soundType)
    }

    // MARK: - Private

    /// 前回状態を現在のセッション一覧で置き換え
    private func updatePreviousStates(_ sessions: [Session]) {
        let currentTTYs = Set(sessions.map { $0.tty })

        // 消えたセッションの追跡データをクリーンアップ
        for tty in previousStates.keys where !currentTTYs.contains(tty) {
            notifiedStatus.removeValue(forKey: tty)
            activeStreakCount.removeValue(forKey: tty)
        }

        var newStates: [String: SessionSnapshot] = [:]
        for session in sessions {
            newStates[session.tty] = SessionSnapshot(
                status: session.status,
                elapsed: session.elapsed
            )
        }
        previousStates = newStates
    }
}
