import Foundation

final class FakeQuotaState {
  private let lock = NSLock()
  private var receivedCount = 0
  private var deferredIds: [Any] = []

  func recordReceived() -> Int {
    lock.withLock {
      receivedCount += 1
      return receivedCount
    }
  }

  func deferRequest(_ id: Any) {
    lock.withLock { deferredIds.append(id) }
  }

  func drainDeferred() -> [Any] {
    lock.withLock {
      defer { deferredIds.removeAll() }
      return deferredIds
    }
  }
}

extension FakeACPServer {
  func handleQuotaStatus(id: Any) {
    let count = quotaState.recordReceived()
    if let path = config.dumpQuotaRequestsPath {
      writeJSONFile(path: path, object: ["count": count])
    }
    guard !config.quotaHangs else { return }
    if let code = config.quotaErrorCode {
      sendError(id: id, code: code, message: "quota error \(code)")
      return
    }
    guard config.quotaDefers else {
      sendResult(id: id, result: quotaStatusBody())
      return
    }
    quotaState.deferRequest(id)
    send(["jsonrpc": "2.0", "method": "quota/status_update", "params": quotaStatusBody()])
  }

  func releaseDeferredQuota() {
    for id in quotaState.drainDeferred() {
      sendResult(id: id, result: quotaStatusBody())
    }
  }

  func quotaStatusBody() -> [String: Any] {
    guard let raw = config.quotaJSON,
      let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
    else {
      return ["pools": [Any]()]
    }
    return object
  }
}
