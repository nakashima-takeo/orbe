import Foundation
import OrbeEditorCore

/// 頼まれた行とスレッドを見せる——見せるよう頼まれた行（`lineReveal`）と、コメントの層が置いたスレッドの絵を、見える位置まで
/// スクロールする。
extension EditorDiff {
  /// 行 `line` を送り方 `motion` で見せるよう頼む（今の頼みを置き換える）。初めて見せる位置を決め終えて
  /// （`placement == .placed`）、行の並びが面に載っていれば今スクロールし、まだなら載せたときにスクロールする。
  func requestReveal(_ line: DiffLine, motion: ScrollMotion = .instant) {
    lineReveal = (line, motion)
    revealRequested()
  }

  /// 見せる頼み（行またはスレッド）を預かっている。
  var hasPendingReveal: Bool {
    lineReveal != nil || comments?.revealRequest != nil
  }

  /// 頼まれた行と、コメントの層が預かる、見せる要求の対象のスレッドが見える位置までスクロールする（初めて見せる位置を決め終えた後で、
  /// 見せている面が大きさを持っている間だけ。一覧の区画の面は、並びの見えている範囲の外に在っても送る）。差分を表示できなければ、
  /// 頼みを失敗として終わらせる。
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

  /// 面 `surface` で、行 `target` の上端から次の行の上端まで（行の下に置いたスレッドの絵を含む）を中央に置いて見せる。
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
        return DiffRows.lineRow(of: anchor, lines.hunks, side: false)
      case .layered(let layers, _):
        return DiffRows.layeredLineRow(of: anchor, layers.segments, side: false)
      }
    }
    surface.reveal(
      from: surface.position(ofLineRow: row(line)), to: surface.position(ofLineRow: row(line + 1)),
      policy: .center, motion: motion)
  }

  /// 差分を表示できないため、預かっている行とスレッドの見せる頼みを失敗として終わらせる。
  func failReveals() {
    let lineMotion = lineReveal?.motion
    lineReveal = nil
    if let lineMotion { onRevealFail?(lineMotion) }
    comments?.failRevealIfPending()
  }

  /// 利用者が diff の面を操作した（スクロール・押下・打鍵）。行とスレッドを見せるという頼みを破棄する。
  func userDidInput() {
    lineReveal = nil
    comments?.userDidOperate()
  }
}
