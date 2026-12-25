import Foundation

struct HarnessTrustRequest: Equatable {
  enum Start: Equatable {
    case fresh
    case resume
  }

  let target: HarnessRepositoryTarget
  let start: Start
}

@MainActor
@Observable
final class HarnessTrustPromptModel {
  enum Choice: Int, CaseIterable {
    case trust
    case decline
  }

  @ObservationIgnored let confirmGuard = HarnessConfirmGuard()
  @ObservationIgnored private weak var stream: HarnessStreamModel?

  private(set) var request: HarnessTrustRequest?
  private(set) var selectedChoice = Choice.trust
  private(set) var errorMessage: String?

  func attach(stream: HarnessStreamModel) {
    self.stream = stream
  }

  func sync(request next: HarnessTrustRequest?) {
    guard request != next else { return }
    request = next
    selectedChoice = .trust
    errorMessage = nil
    if next == nil { confirmGuard.disarm() } else { confirmGuard.arm() }
  }

  func handleKey(_ key: HarnessDockKey, isRepeat: Bool) {
    if isRepeat, key.ignoresRepeat { return }
    guard key != .confirm else { return choose(selectedChoice) }
    let moved = key.movedButtonIndex(from: selectedChoice.rawValue, count: Choice.allCases.count)
    selectedChoice = moved.flatMap(Choice.init) ?? selectedChoice
  }

  func choose(_ choice: Choice) {
    guard let request, let stream, !confirmGuard.isActive else { return }
    switch choice {
    case .trust: errorMessage = stream.startTrusting(request)
    case .decline: stream.actions.onClearConnectFailure()
    }
  }
}
