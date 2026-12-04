import Darwin
import Foundation

/// TCP 接続を受け入れるが応答を返さず保留し、`stop()` で全接続を閉じるテスト用ループバックサーバー。
final class HangingLoopbackServer: @unchecked Sendable {
  private let lock = NSLock()
  private var clients: [Int32] = []
  private var _acceptedCount = 0
  private var stopped = false
  private let listener: LoopbackListener
  let port: UInt16

  var acceptedCount: Int {
    lock.withLock { _acceptedCount }
  }

  init() throws {
    let created = try LoopbackListener(label: "dev.orbe.test.hang-loopback", port: 0)
    self.listener = created
    self.port = created.port
    created.start { [weak self] client in
      guard let self else {
        Darwin.close(client)
        return
      }
      self.acceptClient(client)
    }
  }

  deinit {
    closeAllClients()
  }

  func stop() {
    closeAllClients()
    listener.stop()
  }

  private func acceptClient(_ client: Int32) {
    let shouldClose: Bool = lock.withLock {
      if stopped { return true }
      _acceptedCount += 1
      clients.append(client)
      return false
    }
    if shouldClose {
      Darwin.close(client)
    }
  }

  private func closeAllClients() {
    let openClients: [Int32] = lock.withLock {
      stopped = true
      let copy = clients
      clients.removeAll()
      return copy
    }
    for client in openClients {
      shutdown(client, SHUT_RDWR)
      Darwin.close(client)
    }
  }
}
