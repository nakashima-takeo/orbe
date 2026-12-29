import Foundation

@MainActor
enum HarnessTaskWait {
  static func value<T>(of task: Task<T, Never>) async throws -> T {
    try Task.checkCancellation()
    let waiter = Waiter<T>()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
          return
        }
        waiter.attach(continuation)
        Task { @MainActor in
          waiter.resume(.success(await task.value))
        }
      }
    } onCancel: {
      Task { @MainActor in
        waiter.resume(.failure(CancellationError()))
      }
    }
  }

  @MainActor
  private final class Waiter<T> {
    private var continuation: CheckedContinuation<T, Error>?

    func attach(_ continuation: CheckedContinuation<T, Error>) {
      self.continuation = continuation
    }

    func resume(_ result: Result<T, Error>) {
      guard let continuation else { return }
      self.continuation = nil
      continuation.resume(with: result)
    }
  }
}
