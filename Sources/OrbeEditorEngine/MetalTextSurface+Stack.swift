import AppKit
import OrbeEditorCore

/// 面の並びへの載せ外しと、左右の面の区画の相手と、面を閉じる（契約）。面は同時に 1 つの置き場にだけ載る——並びに
/// 載せた面は面自身の置き場から外れ、並びから外すと面自身の置き場へ戻る。位置は置き場のもので、置き場を替えても付いて
/// 行かない。選択と undo は載せ外しで変わらない。
extension MetalTextSurface {
  /// 面の並びの置き場 `stack` に載せる（nil なら面自身の置き場へ戻す）。前の置き場で出す前の状態は、前の置き場から出して
  /// から移る。窓から外れた view は外観の変化を受けないので、行き先の置き場の外観が配色を解いた外観と違えば解き直す。
  func move(to stack: SurfacePlace?) {
    guard stack !== stackPlace else { return }
    primarySite?.editor.finishComposition(.commit)
    place.flush()
    stackPlace = stack
    stackedLimits = nil
    bodySite.placeDidChange()
    for site in fields.values { site.placeDidChange() }
    let id = id
    let own = ownPlace.id
    RenderThread.shared.perform { renderer in
      if stack == nil { renderer.mount(id, on: own) } else { renderer.unmount(id) }
    }
    transact {
      arrangement.stacked = stack != nil
      if stack == nil { arrangement.stackInset = 0 }
      let arrangement = arrangement
      write { $0.arrangement = arrangement }
    }
    if stack == nil {
      if let view = ownPlace.viewIfLoaded {
        view.stateDidChange()
      } else {
        viewStateDidChange(size: .zero, scale: scale, space: space, visible: false)
      }
    }
    if place.appearance.name != resolvedAppearance { appearanceDidChange() }
  }

  /// 並びの区画の見出しの高さ `inset` を上端の余白にする（上端に留まった見出しの下から見せ、描く）。
  func setStackInset(_ inset: CGFloat) {
    guard arrangement.stackInset != inset else { return }
    transact {
      arrangement.stackInset = inset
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
    guard let other = partner else { return }
    other.transact {
      partner = nil
      other.partner = nil
      leadsPair = false
      other.leadsPair = false
      other.partnerDidClose()
    }
  }

  /// 点（載っている置き場の view の座標）を、面の座標にしたもの（並びでは、描く矩形の左上を引いたもの）。
  func local(_ point: CGPoint) -> CGPoint {
    let origin = place.origin(of: self)
    return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
  }

  /// 面の座標の矩形を、載っている置き場の view の座標にしたもの。
  func viewRect(_ rect: CGRect) -> CGRect {
    let origin = place.origin(of: self)
    return rect.offsetBy(dx: origin.x, dy: origin.y)
  }

  /// 面の全体を、面の座標で表したもの。
  var bounds: CGRect { CGRect(origin: .zero, size: size) }
}
