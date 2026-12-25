import Foundation

final class FakeDeferredQuotaRequests {
  private let lock = NSLock()
  private var ids: [Any] = []

  func append(_ id: Any) {
    lock.lock()
    ids.append(id)
    lock.unlock()
  }

  func drain() -> [Any] {
    lock.lock()
    defer {
      ids.removeAll()
      lock.unlock()
    }
    return ids
  }
}

extension FakeACPServer {
  func handleQuotaStatus(id: Any) {
    guard !config.quotaHangs else { return }
    if let code = config.quotaErrorCode {
      sendError(id: id, code: code, message: "quota error \(code)")
      return
    }
    guard config.quotaDefers else {
      sendResult(id: id, result: quotaStatusBody())
      return
    }
    deferredQuotaRequests.append(id)
    send(["jsonrpc": "2.0", "method": "quota/status_update", "params": quotaStatusBody()])
  }

  func releaseDeferredQuota() {
    for id in deferredQuotaRequests.drain() {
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
