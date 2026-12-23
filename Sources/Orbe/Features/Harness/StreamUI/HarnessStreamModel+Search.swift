import AppKit

/// 会話内検索の開閉と、一致への移動の制御。
extension HarnessStreamModel {
  /// 検索バーを出して検索欄へ焦点を移す。表示中なら検索欄へ戻って全選択する。
  func presentSearch() {
    composer.disarmInterrupt()
    search.present()
    let hostView = boundBody?.hostView
    // 続く打鍵を検索欄で受けられるよう、検索欄をこの場で出す。
    hostView?.layoutSubtreeIfNeeded()
    hostView?.updateLinkHoverTopTrailingReserved()
    focusCoordinator.requestSearchFocus(in: hostView)
  }

  /// 検索バーを閉じて語・件数・色を捨てる。検索で開いた折りたたみは戻さない。検索欄に焦点があったときだけ、既定の着地先へ移す。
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

  /// 語を変える。件数と色だけを更新し、画面は動かさない。
  func updateSearchNeedle(_ needle: String) {
    cancelSearchMove()
    search.updateNeedle(needle)
  }

  func handleSearchTextViewAttached() {
    focusCoordinator.applyPendingSearchFocusIfOwned(in: boundBody?.hostView)
  }

  /// 次 / 前の一致へ移動する。結果が届いていなければ、届いてから行う。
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

  /// 語やセッションが変わった後の最初の移動。`Enter` では、選ばれている一致が見えていなければ、次へ進まずその一致へ移る。
  /// 一致を描くビューは結果の反映で初めて位置を持つので、次のメインターンで確かめる。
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
    search.finishFirstMove()
    guard let match = search.current else { return }
    jumpToSearchMatch(match)
  }
}
