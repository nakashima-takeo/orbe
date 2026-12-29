import AppKit

@MainActor @Observable
final class PrResultsReader {
  private struct Weak {
    weak var reader: PrResultsReader?
  }

  private(set) var results: GitHubPullRequestResults?
  private(set) var failure: GitHubFailure?
  var isWatched: Bool {
    get { schedule.isWatched }
    set {
      schedule.isWatched = newValue
      rearm()
    }
  }
  @ObservationIgnored var onChange: () -> Void = {}
  @ObservationIgnored private let read:
    (@escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void) -> Void
  @ObservationIgnored private var schedule: PrResultsSchedule
  @ObservationIgnored private var readAgain = false
  @ObservationIgnored private var timer: DispatchWorkItem?

  private static var live: [Weak] = []
  private static var activation: [NSObjectProtocol] = []

  init(
    read: @escaping (@escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void) -> Void
  ) {
    self.read = read
    schedule = PrResultsSchedule(isAppActive: NSApplication.shared.isActive)
    Self.observeActivation()
    Self.live.removeAll { $0.reader == nil }
    Self.live.append(Weak(reader: self))
  }

  private static func observeActivation() {
    guard activation.isEmpty else { return }
    let center = NotificationCenter.default
    activation = [
      NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
    ]
    .map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          let active = name == NSApplication.didBecomeActiveNotification
          for reader in live.compactMap(\.reader) {
            reader.schedule.isAppActive = active
            reader.rearm()
          }
        }
      }
    }
  }

  func reload() {
    guard schedule.isWatched else { return }
    guard !schedule.isReading else {
      readAgain = true
      return
    }
    cancelTimer()
    schedule.readDidStart()
    read { [weak self] result in
      guard let self else { return }
      schedule.readDidFinish(result, at: Date())
      if take(result) { onChange() }
      if readAgain {
        readAgain = false
        reload()
      }
      rearm()
    }
  }

  private func take(_ result: Result<GitHubPullRequestResults, GitHubFailure>) -> Bool {
    switch result {
    case .success(let read):
      guard read != results || failure != nil else { return false }
      if read != results { results = read }
      if failure != nil { failure = nil }
    case .failure(let reason):
      guard reason != failure else { return false }
      failure = reason
    }
    return true
  }

  private func rearm() {
    cancelTimer()
    guard let delay = schedule.delay(at: Date()) else { return }
    let item = DispatchWorkItem { [weak self] in
      self?.timer = nil
      self?.reload()
    }
    timer = item
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + delay, execute: item)
  }

  private func cancelTimer() {
    timer?.cancel()
    timer = nil
  }
}
