import Foundation
import OrbeEditorCore

/// 頼まれた行とスレッドを見せる——見せるよう頼まれた行（`lineReveal`）と、コメントの層が置いたスレッドの絵を、見える位置まで
/// スクロールする。
extension EditorDiff {
  /// 行 `line` を見せるよう頼む（今の頼みを置き換える）。初めて見せる位置を決め終えて（`placement == .placed`）、行の並びが
  /// 面に載っていれば今スクロールし、まだなら載せたときにスクロールする。
  func requestReveal(_ line: DiffLine) {
    lineReveal = line
    revealRequested()
  }

  /// 頼まれた行と、コメントの層が預かる、見せる要求の対象のスレッドが見える位置までスクロールする（初めて見せる位置を決め終えた後で、
  /// 見せている面に見えている行がある間だけ）。
  func revealRequested() {
    guard placement == .placed, newSurface?.viewport.visibleLines ?? 0 > 0,
      let plan = appliedPlan
    else { return }
    if let line = lineReveal {
      lineReveal = nil
      let surface =
        line.version == .old && presented == .side ? oldSurface ?? newSurface : newSurface
      if let surface { revealLine(line, on: surface, plan: plan) }
    }
    guard let comments, let target = comments.takeRevealTarget() else { return }
    revealLine(DiffLine(version: target.version, line: target.line), on: target.surface, plan: plan)
    if let span = target.comment {
      target.surface.reveal(
        target.zone, from: span.lowerBound, to: span.upperBound, policy: .minimal)
    }
  }

  /// 面 `surface` で、行 `target` の上端から次の行の上端までを中央に置いて見せる。
  private func revealLine(_ target: DiffLine, on surface: any TextSurface, plan: RowPlan) {
    let old = target.version == .old
    let lines = old ? oldSide.lines : plan.newSide.lines
    let line = min(target.line, max(0, lines - 1))
    let inlineOld = old && presented != .side
    let row = { (line: Int) -> LineRow in
      guard inlineOld else { return LineRow(line: line) }
      let anchor = DiffRows.Anchor(line: line, added: 0)
      switch plan {
      case .twoWay(let hunks, _):
        return DiffRows.lineRow(of: anchor, hunks, side: false)
      case .layered(let segments, _):
        return DiffRows.layeredLineRow(of: anchor, segments, side: false)
      }
    }
    surface.reveal(
      from: surface.position(ofLineRow: row(line)), to: surface.position(ofLineRow: row(line + 1)),
      policy: .center)
  }

  /// 利用者が diff の面を操作した（スクロール・押下・打鍵）。行とスレッドを見せるという頼みを破棄する。
  func userDidInput() {
    lineReveal = nil
    comments?.userDidOperate()
  }
}
