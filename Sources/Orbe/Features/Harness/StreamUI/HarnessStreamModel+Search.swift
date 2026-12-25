import AppKit

extension HarnessStreamModel {
  func presentSearch() {
    composer.disarmInterrupt()
    search.present()
    let hostView = boundBody?.hostView
    hostView?.layoutSubtreeIfNeeded()
    hostView?.updateLinkHoverTopTrailingReserved()
    focusCoordinator.requestSearchFocus(in: hostView)
  }

  func closeSearch() {
    guard search.isPresented else { return }
    let hostView = boundBody?.hostView
    composer.disarmInterrupt()
    cancelSearchMove()
    let heldFocus = focusCoordinator.releaseSearchFocus(in: hostView)
    search.dismiss()
    hostView?.updateLinkHoverTopTrailingReserved()
    if heldFocus {
      focusCoordinator.applyComposeLandingIfOwned(in: hostView, context: focusResolutionContext())
    }
  }

  func updateSearchNeedle(_ needle: String) {
    cancelSearchMove()
    search.updateNeedle(needle)
  }

  func handleSearchTextViewAttached() {
    focusCoordinator.applyPendingSearchFocusIfOwned(in: boundBody?.hostView)
  }

  func advanceSearch(_ direction: HarnessTurnDirection) {
    composer.disarmInterrupt()
    guard search.hasAnswer, !search.awaitsFirstMove else {
      search.deferStep(direction)
      if search.hasAnswer { resolvePendingSearchStep() }
      return
    }
    search.step(direction)
    jumpToCurrentSearchMatch()
  }

  func resolvePendingSearchStep() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.search.hasAnswer, let direction = self.search.takePendingStep() else {
        return
      }
      let latch = self.scrollTracker(for: self.activeDisplayedSessionId).scrollLatch
      let showsCurrent = latch?.showsCurrentMatch(of: self.search) ?? false
      if direction == .previous || !self.search.awaitsFirstMove || showsCurrent {
        self.search.step(direction)
      }
      self.jumpToCurrentSearchMatch()
    }
  }

  private func jumpToCurrentSearchMatch() {
    search.beginMove()
    guard let match = search.current else { return }
    jumpToSearchMatch(match)
  }
}
