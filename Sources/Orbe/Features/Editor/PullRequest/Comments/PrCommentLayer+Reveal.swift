import Foundation
import OrbeEditorCore

extension PrCommentLayer {
  struct RevealRequest: Equatable {
    let thread: String
    let comment: String
    let motion: ScrollMotion
    var highlight: Bool
    var typesetting = false
  }

  struct RevealTarget {
    let zone: PrCommentZone
    let surface: any TextSurface
    let version: DiffRows.Version
    let line: Int
    let comment: Range<CGFloat>?
    let motion: ScrollMotion
  }

  func requestReveal(
    thread: String, comment: String, motion: ScrollMotion = .instant, highlight: Bool = false
  ) {
    revealRequest = RevealRequest(
      thread: thread, comment: comment, motion: motion, highlight: highlight)
    threads[thread]?.isCollapsed = false
    if let placed, shownThreads[thread] == nil { settleRevealRequest(ends: placed.ends) }
    onRevealChange()
  }

  func takeRevealTarget() -> RevealTarget? {
    guard let request = revealRequest, !request.typesetting, isCurrentPullRequest,
      let shown = shownThreads[request.thread], let zone = shown.zone as? PrCommentZone,
      let surface = zone.surface
    else { return nil }
    if zone.isTypesetting {
      revealRequest?.typesetting = true
      revealRequest?.highlight = false
    } else {
      revealRequest = nil
    }
    if request.highlight { raiseHighlight(request.thread) }
    return RevealTarget(
      zone: zone, surface: surface, version: shown.version, line: shown.line,
      comment: zone.commentSpans[request.comment], motion: request.motion)
  }

  func zoneDidTypeset(_ zone: PrCommentZone) {
    guard let request = revealRequest, request.typesetting, threads[request.thread] === zone else {
      return
    }
    revealRequest?.typesetting = false
    onRevealChange()
  }

  func userDidOperate() {
    revealRequest = nil
    placing?.failedReveal = nil
  }

  func endReveal() {
    revealRequest = nil
    placing?.failedReveal = nil
    lowerHighlight()
  }

  private func raiseHighlight(_ thread: String) {
    lowerHighlight()
    highlighted = thread
    threads[thread]?.isHighlighted = true
    let timer = Timer(
      timeInterval: Theme.Motion.editorPrThreadHighlight, repeats: false
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.lowerHighlight() }
    }
    RunLoop.main.add(timer, forMode: .common)
    highlightTimer = timer
  }

  private func lowerHighlight() {
    highlightTimer?.invalidate()
    highlightTimer = nil
    guard let thread = highlighted else { return }
    highlighted = nil
    threads[thread]?.isHighlighted = false
  }

  @discardableResult
  private func failReveal(deferring: Bool = false) -> ScrollMotion? {
    let motion = revealRequest?.motion
    endReveal()
    guard let motion else { return nil }
    if deferring { return motion }
    onRevealFail(motion)
    return nil
  }

  func failRevealIfPending() {
    guard isCurrentPullRequest else { return endReveal() }
    guard revealRequest != nil else { return }
    switch state.bounds {
    case .failed:
      failReveal()
    case .none, .fetching:
      if state.stoppedAligning { failReveal() }
    case .ready(_, let ends):
      if state.review?.headCommit != ends.head, !state.stoppedAligning { return }
      failReveal()
    }
  }

  @discardableResult
  func settleRevealRequest(ends: PullRequestState.DiffEnds, deferringFail: Bool = false)
    -> ScrollMotion?
  {
    guard isCurrentPullRequest else {
      endReveal()
      return nil
    }
    guard let request = revealRequest else { return nil }
    guard let thread = state.review?.threads.first(where: { $0.id == request.thread }) else {
      if state.review?.headCommit == ends.head || state.stoppedAligning {
        return failReveal(deferring: deferringFail)
      }
      return nil
    }
    if state.placement(of: thread, shown: ends) == .unplaceable {
      return failReveal(deferring: deferringFail)
    }
    return nil
  }
}
