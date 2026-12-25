import Foundation

enum WorktreePaletteStaleChoice: Equatable {
  case refreshed, asIs
}

enum WorktreePaletteRefreshPhase: Equatable {
  case choosing
  case updating
  case creating
  case failed(GitRefreshFailure)
}

@Observable final class WorktreePaletteRefreshModel {
  let sync: WorktreeBranchSync
  let relativeDate: String
  let firstInput: WorktreePaletteFirstInput.Subject?
  private(set) var choice: WorktreePaletteStaleChoice = .refreshed
  private(set) var phase: WorktreePaletteRefreshPhase = .choosing

  init(
    sync: WorktreeBranchSync, relativeDate: String,
    firstInput: WorktreePaletteFirstInput.Subject? = nil
  ) {
    self.sync = sync
    self.relativeDate = relativeDate
    self.firstInput = firstInput
  }

  var isBusy: Bool { phase == .updating || phase == .creating }

  var failure: GitRefreshFailure? {
    if case .failed(let failure) = phase { return failure }
    return nil
  }

  func move(_ direction: Int) {
    guard !isBusy else { return }
    choice = choice == .refreshed ? .asIs : .refreshed
  }

  func choose(_ choice: WorktreePaletteStaleChoice) {
    guard !isBusy else { return }
    self.choice = choice
  }

  func beginUpdating() {
    choice = .refreshed
    phase = .updating
  }

  func beginCreating() {
    phase = .creating
  }

  func fail(_ failure: GitRefreshFailure) {
    phase = .failed(failure)
    choice = .asIs
  }
}
