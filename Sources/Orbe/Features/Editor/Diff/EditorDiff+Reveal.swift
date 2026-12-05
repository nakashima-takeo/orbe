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
      let (hunks, newSide) = currentRows
    else { return }
    if let line = lineReveal {
      lineReveal = nil
      let surface =
        line.version == .old && presented == .side ? oldSurface ?? newSurface : newSurface
      if let surface { revealLine(line, on: surface, hunks: hunks, newSide: newSide) }
    }
    guard let comments, let target = comments.takeRevealTarget() else { return }
    revealLine(
      DiffLine(version: target.version, line: target.line), on: target.surface,
      hunks: hunks, newSide: newSide)
    if let span = target.comment {
      target.surface.reveal(
        target.zone, from: span.lowerBound, to: span.upperBound, policy: .minimal)
    }
  }

  /// 面 `surface` で、行 `line` の上端から次の行の上端まで（行の下に置いたスレッドの絵を含む）を、行を中央に置いて見せ、
  /// その範囲が画面に収まらなければ行を上端に置く。インラインの古い側の行は、差し込んだ削除行の位置に変換する（並列の古い側の行は、左の面の
  /// その行）。
  private func revealLine(
    _ target: DiffLine, on surface: any TextSurface, hunks: [LineHunk], newSide: DiffRows.Side
  ) {
    let old = target.version == .old
    let lines = old ? oldSide.lines : newSide.lines
    let line = min(target.line, max(0, lines - 1))
    let inlineOld = old && presented != .side
    let row = { (line: Int) -> LineRow in
      inlineOld
        ? DiffRows.lineRow(of: DiffRows.Anchor(line: line, added: 0), hunks, side: false)
        : LineRow(line: line)
    }
    surface.reveal(
      from: surface.position(ofLineRow: row(line)), to: surface.position(ofLineRow: row(line + 1)),
      policy: .center)
  }

  /// 利用者が diff の面を操作した（スクロール・押下・打鍵）。行とスレッドを見せるという頼みを破棄する——読んでいる最中・
  /// 返信を打っている最中に、後から置かれたスレッドへ画面を動かさない。
  func userDidInput() {
    lineReveal = nil
    comments?.userDidOperate()
  }
}
