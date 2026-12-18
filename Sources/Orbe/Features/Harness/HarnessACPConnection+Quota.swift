import Foundation

/// ACP 拡張 `quota/status` の取得と最新値の保持。
extension HarnessACPConnection {
  /// 直近に受信した `quota/status` 応答または `quota/status_update` 通知（ハンドシェイク中の受信を含む）。
  var latestQuotaStatus: HarnessACPQuotaStatus? {
    ioQueue.sync { lastQuotaStatus }
  }

  /// 接続を維持したまま `quota/status` を 1 回要求する。呼び出し元タスクの取消で即座に `CancellationError` を返す。
  func fetchQuotaStatus() async throws -> HarnessACPQuotaStatus {
    let result = try await sendCancellableRequest(method: "quota/status", params: [:])
    guard let decoded = HarnessACPDecode.quotaStatus(result) else {
      throw HarnessACPError.invalidResponse(method: "quota/status", detail: "pools が配列ではありません")
    }
    ioQueue.async { [self] in lastQuotaStatus = decoded }
    return decoded
  }
}
