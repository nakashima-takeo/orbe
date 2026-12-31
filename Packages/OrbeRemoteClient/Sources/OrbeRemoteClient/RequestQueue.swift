import Foundation

@MainActor
final class RequestQueue {
  private struct Entry {
    let id: Int
    var wasSent = false
    let send: (MacConnection) -> Void
    let fail: (RequestFailure) -> Void
  }

  var connection: MacConnection? {
    didSet { for index in entries.indices { send(at: index) } }
  }
  private var entries: [Entry] = []
  private var lastID = 0

  func run<Reply: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable
  ) async throws(RequestFailure) -> Reply {
    lastID += 1
    let id = lastID
    let result: Result<Reply, RequestFailure> = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        entries.append(
          Entry(
            id: id,
            send: { connection in
              connection.send(verb, params) { (result: Result<Reply, RequestFailure>) in
                guard self.remove(id) != nil else { return }
                continuation.resume(returning: result)
              }
            }, fail: { continuation.resume(returning: .failure($0)) }))
        send(at: entries.endIndex - 1)
      }
    } onCancel: {
      Task { @MainActor in self.remove(id)?.fail(.cancelled) }
    }
    return try result.get()
  }

  func fail(_ reason: UnreachableReason) {
    failAll { .unreachable(reason, wasSent: $0.wasSent) }
  }

  func cancel() {
    failAll { _ in .cancelled }
  }

  private func send(at index: Int) {
    guard let connection else { return }
    entries[index].wasSent = true
    entries[index].send(connection)
  }

  private func remove(_ id: Int) -> Entry? {
    entries.firstIndex { $0.id == id }.map { entries.remove(at: $0) }
  }

  private func failAll(_ failure: (Entry) -> RequestFailure) {
    let failed = entries
    entries = []
    for entry in failed { entry.fail(failure(entry)) }
  }
}
