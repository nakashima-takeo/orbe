import Foundation

@MainActor
final class HarnessFallbackRecoveryScheduler {
  static let margin: TimeInterval = 2

  var sleep: @Sendable (TimeInterval) async throws -> Void = { seconds in
    try await Task.sleep(for: .seconds(seconds))
  }
  private(set) var scheduledAt: Date?
  private var task: Task<Void, Never>?

  func schedule(at earliest: Date?, now: Date, fire: @escaping @MainActor () -> Void) {
    guard earliest != scheduledAt else { return }
    task?.cancel()
    task = nil
    scheduledAt = earliest
    guard let earliest else { return }
    let delay = max(earliest.timeIntervalSince(now), 0) + Self.margin
    let sleep = self.sleep
    task = Task { [weak self] in
      do { try await sleep(delay) } catch { return }
      guard !Task.isCancelled, let self else { return }
      self.scheduledAt = nil
      self.task = nil
      fire()
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    scheduledAt = nil
  }
}
