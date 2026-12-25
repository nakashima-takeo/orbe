import Foundation

@MainActor
final class EditorDelay {
  var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, fire in
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(fire) }
  }
  private var generation = 0

  func run(after delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
    generation += 1
    let current = generation
    schedule(delay) { [weak self] in
      guard let self, generation == current else { return }
      action()
    }
  }

  func cancel() {
    generation += 1
  }
}
