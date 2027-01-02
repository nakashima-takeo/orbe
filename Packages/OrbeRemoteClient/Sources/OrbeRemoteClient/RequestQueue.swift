import Foundation

@MainActor
final class RequestQueue {
  private struct Entry {
    let id: Int
    let deadline: ContinuousClock.Instant
    let timer: Task<Void, Never>
    let send: (MacConnection) -> Void
    let fail: (RequestFailure) -> Void
    var wasSent = false
    var isInFlight = false
  }

  var connection: MacConnection? {
    didSet {
      for index in entries.indices { entries[index].isInFlight = false }
      failExpired()
      for index in entries.indices { send(at: index) }
    }
  }
  private let clock: SteadyClock
  private var entries: [Entry] = []
  private var lastID = 0

  init(clock: SteadyClock) { self.clock = clock }

  func run<Reply: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> Reply {
    guard clock.now < deadline else { throw .unreachable(.noResponse, wasSent: false) }
    lastID += 1
    let id = lastID
    let timer = clock.run(after: deadline - clock.now) { [weak self] in self?.failExpired() }
    let result: Result<Reply, RequestFailure> = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let finish: @MainActor @Sendable (Result<Reply, RequestFailure>) -> Void = { result in
          guard self.remove(id) != nil else { return }
          continuation.resume(returning: result)
        }
        entries.append(
          Entry(
            id: id, deadline: deadline, timer: timer,
            send: { $0.send(verb, params, by: deadline, then: finish) },
            fail: { continuation.resume(returning: .failure($0)) }))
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
    entries[index].isInFlight = true
    entries[index].send(connection)
  }

  private func remove(_ id: Int) -> Entry? {
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
    entries[index].timer.cancel()
    return entries.remove(at: index)
  }

  // 送り終えた要求は、接続が続く限り、期限を過ぎても応答を待つ。Mac の処理に数分かかる操作があるため。
  private func failExpired() {
    let now = clock.now
    let isExpired = { (entry: Entry) in entry.deadline <= now && !entry.isInFlight }
    failAll(where: isExpired) {
      .unreachable(.noResponse, wasSent: $0.wasSent)
    }
  }

  private func failAll(
    where isFailed: (Entry) -> Bool = { _ in true }, _ failure: (Entry) -> RequestFailure
  ) {
    let failed = entries.filter(isFailed)
    for entry in failed { remove(entry.id)?.fail(failure(entry)) }
  }
}
