import Foundation

extension HarnessACPConnection {
  var latestQuotaStatus: HarnessACPQuotaStatus? {
    ioQueue.sync { lastQuotaStatus }
  }

  func fetchQuotaStatus() async throws -> HarnessACPQuotaStatus {
    let result = try await sendCancellableRequest(method: "quota/status", params: [:])
    guard let decoded = HarnessACPDecode.quotaStatus(result) else {
      throw HarnessACPError.invalidResponse(method: "quota/status", detail: "pools が配列ではありません")
    }
    ioQueue.async { [self] in lastQuotaStatus = decoded }
    return decoded
  }
}
