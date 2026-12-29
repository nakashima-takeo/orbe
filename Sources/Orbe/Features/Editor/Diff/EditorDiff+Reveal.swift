import Foundation
import OrbeEditorCore

extension EditorDiff {
  func requestReveal(_ line: DiffLine, motion: ScrollMotion = .instant) {
    lineReveal = (line, motion)
    revealRequested()
  }

  var hasPendingReveal: Bool {
    lineReveal != nil || comments?.revealRequest != nil
  }

  func revealRequested() {
    guard presented != nil else { return }
    if case .unavailable = content {
      failReveals()
      return
    }
    guard content == .ready, placement == .placed, isListed || surfacesAreSized,
      let plan = applied?.plan
    else { return }
    if let (line, motion) = lineReveal {
      lineReveal = nil
      let surface =
        line.version == .old && presented == .side ? oldSurface ?? newSurface : newSurface
      if let surface {
        revealLine(line, on: surface, plan: plan, motion: motion)
        onRevealSurface?(surface)
      }
    }
    guard let comments, let target = comments.takeRevealTarget() else { return }
    revealLine(
      DiffLine(version: target.version, line: target.line), on: target.surface, plan: plan,
      motion: target.motion)
    if let span = target.comment {
      target.surface.reveal(
        target.zone, from: span.lowerBound, to: span.upperBound, policy: .minimal,
        motion: target.motion)
    }
    onRevealSurface?(target.surface)
  }

  private func revealLine(
    _ target: DiffLine, on surface: any TextSurface, plan: RowPlan, motion: ScrollMotion
  ) {
    let old = target.version == .old
    let lines = old ? oldSide.lines : plan.newSide.lines
    let line = min(target.line, max(0, lines - 1))
    let inlineOld = old && presented != .side
    let row = { (line: Int) -> LineRow in
      guard inlineOld else { return LineRow(line: line) }
      let anchor = DiffRows.Anchor(line: line, added: 0)
      switch plan {
      case .twoWay(let lines, _):
        return DiffRows.lineRow(of: anchor, lines, side: false)
      case .layered(let layers, _):
        return DiffRows.layeredLineRow(of: anchor, layers, side: false)
      }
    }
    surface.reveal(
      from: surface.position(ofLineRow: row(line)), to: surface.position(ofLineRow: row(line + 1)),
      policy: .center, motion: motion)
  }

  func failReveals() {
    let lineMotion = lineReveal?.motion
    lineReveal = nil
    if let lineMotion { onRevealFail?(lineMotion) }
    comments?.failRevealIfPending()
  }

  func userDidInput() {
    lineReveal = nil
    comments?.userDidOperate()
  }
}
