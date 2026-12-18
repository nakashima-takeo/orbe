import AppKit
import OrbeEditorCore

/// 面の並びへの載せ外しと、左右の面の区画の相手と、面を閉じる（契約）。面は同時に 1 つの並びにだけ載る。位置は並びの
/// もので、載せ外しで付いて行かない。並びから外した面は描かれず、位置を持たない。選択と undo は載せ外しで変わらない。
extension MetalTextSurface {
  /// 面の並び `next` に載せる（nil なら外す）。ほかの並びに載っている面を載せるのは呼び手の誤り。出す前の状態は、
  /// 移る前の置き場で出す。外した面は描かれず、見えている範囲が空になる（大きさと配色は最後に受けたまま——同じ幅の
  /// 並びへ載せ直すとき、折り返し直さない）。載せるとき、行き先の外観が配色を解いた外観と違えば解き直す。
  func move(to next: MetalSurfaceStack?) {
    guard next !== stack else { return }
    precondition(next == nil || stack == nil, "ほかの並びに載っている面は、外してから載せる")
    primarySite?.editor.finishComposition(.commit)
    if next == nil { releasePointerInteractions() }
    flush()
    stack = next
    stackedLimits = nil
    bodySite.placeDidChange()
    for site in fields.values { site.placeDidChange() }
    if next == nil, viewport != .empty {
      viewport = .empty
      delegate?.surfaceDidChangeViewport(self)
    }
    if next != nil, appearance.name != resolvedAppearance { appearanceDidChange() }
  }

  /// 置き場が渡す配置 `placing` を置く（俯瞰を描くかと、上端の帯の高さ）。
  func setPlacement(_ placing: PlacingArrangement) {
    guard arrangement.placing != placing else { return }
    transact {
      arrangement.placing = placing
      let arrangement = arrangement
      write { $0.arrangement = arrangement }
    }
  }

  /// 並びの左右の面の区画で、`other`（右の面）と互いの相手になる——左右の行の高さを対で揃え、折り返すかを 2 面で揃える。
  /// 2 面とも並びの 1 本のスクロールで動く。
  func pairInStack(with other: MetalTextSurface) {
    precondition(partner == nil && other.partner == nil, "並びの左右の面は、ほかの面と相手どうしでない面")
    transact {
      other.transact {
        partner = other
        other.partner = self
        leadsPair = true
        other.leadsPair = false
        transaction?.unpaired.all = true
        settleGaps()
        other.settleGaps()
      }
    }
  }

  /// 並びの左右の面の区画の相手を外す（2 面とも、相手と同じ高さの空きを 0 にし、項目の高さを段の数へ戻す）。
  func unpairInStack() {
    guard let other = partner else { return }
    transact {
      other.transact {
        partner = nil
        other.partner = nil
        leadsPair = false
        other.leadsPair = false
        partnerDidClose()
        other.partnerDidClose()
      }
    }
  }

  /// 相手の面が外れた——相手と同じ高さの空きの高さを 0 にし、項目の高さを段の数へ戻す。
  func partnerDidClose() {
    transact {
      transaction?.leftPartner = true
      settleGaps()
    }
  }

  /// 面を閉じる。この面の取引は、この後は確定しない（確定を待っていた取引も捨てる——手放す面で、全部の行を折り返し
  /// 直さない）。相手の面があれば、残る面の取引で相手の関係を外す——残る面は、相手と同じ高さの空きの高さが 0 になる。
  func close() {
    guard !isClosed else { return }
    isClosed = true
    SurfaceTransactions.forget(self)
    releasePointerInteractions()
    guard let other = partner else { return }
    other.transact {
      partner = nil
      other.partner = nil
      leadsPair = false
      other.leadsPair = false
      other.partnerDidClose()
    }
  }

  /// 並びから外れる・閉じる前に、この面へ紐づくポインタ・俯瞰・並列中央押下・行頭ドラッグを打ち切る。
  private func releasePointerInteractions() {
    if let view = place?.viewIfLoaded {
      if view.pointer.surface === self {
        view.pointer.cancel()
        view.pointer.surface = nil
      }
      if view.overview.surface === self { view.overview.cancel() }
    }
    stack?.cancelPress(for: self)
    releaseLeadingMark()
    releaseNumberSelect()
  }

  /// 点（載っている置き場の view の座標）を、面の座標にしたもの（描く矩形の左上を引いたもの）。
  func local(_ point: CGPoint) -> CGPoint {
    let origin = place?.origin(of: self) ?? .zero
    return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
  }

  /// 面の座標の矩形を、載っている置き場の view の座標にしたもの。
  func viewRect(_ rect: CGRect) -> CGRect {
    let origin = place?.origin(of: self) ?? .zero
    return rect.offsetBy(dx: origin.x, dy: origin.y)
  }

  /// 面の全体を、面の座標で表したもの。
  var bounds: CGRect { CGRect(origin: .zero, size: size) }
}
