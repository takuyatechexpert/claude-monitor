import Foundation

/// データ収集プロトコル（NativeCollector が準拠、テスト時はモック差し替え可能）
protocol SessionCollector {
    func collectData() async throws -> MonitorData
}
