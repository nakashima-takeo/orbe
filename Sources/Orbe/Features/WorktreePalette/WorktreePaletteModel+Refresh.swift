import Foundation

extension WorktreePaletteModel {
  var refresh: WorktreePaletteRefreshModel? {
    if case .refresh(let model)? = subscreen { return model }
    return nil
  }

  func enterRefresh(
    sync: WorktreeBranchSync, relativeDate: String,
    firstInput: WorktreePaletteFirstInput.Subject? = nil
  ) {
    enter(
      .refresh(
        WorktreePaletteRefreshModel(sync: sync, relativeDate: relativeDate, firstInput: firstInput))
    )
  }

  func exitRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    leaveSubscreen()
  }

  func failPreparation(_ message: String) {
    isPreparing = false
    errorMessage = message
    if refresh != nil { leaveSubscreen() }
  }

  func moveRefresh(_ direction: Int) {
    inputModality = .keyboard
    refresh?.move(direction)
  }

  func hoverRefresh(_ choice: WorktreePaletteStaleChoice) {
    guard inputModality == .pointer else { return }
    refresh?.choose(choice)
  }

  func confirmRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    switch refresh.choice {
    case .refreshed:
      startRefresh()
    case .asIs:
      refresh.beginCreating()
      onSettleStale(.asIs, refresh.sync)
    }
  }

  func confirmRefresh(_ choice: WorktreePaletteStaleChoice) {
    guard let refresh, !refresh.isBusy else { return }
    refresh.choose(choice)
    confirmRefresh()
  }

  func startRefresh() {
    guard let refresh, !refresh.isBusy else { return }
    refresh.beginUpdating()
    onSettleStale(.refreshed, refresh.sync)
  }

  func retryRefresh() {
    guard refresh?.failure != nil else { return }
    startRefresh()
  }
}
