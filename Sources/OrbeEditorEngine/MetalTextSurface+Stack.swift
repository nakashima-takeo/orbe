import AppKit
import OrbeEditorCore

extension MetalTextSurface {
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

  func setPlacement(_ placing: PlacingArrangement) {
    guard arrangement.placing != placing else { return }
    transact {
      arrangement.placing = placing
      let arrangement = arrangement
      write { $0.arrangement = arrangement }
    }
  }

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

  func partnerDidClose() {
    transact {
      transaction?.leftPartner = true
      settleGaps()
    }
  }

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

  func local(_ point: CGPoint) -> CGPoint {
    let origin = place?.origin(of: self) ?? .zero
    return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
  }

  func viewRect(_ rect: CGRect) -> CGRect {
    let origin = place?.origin(of: self) ?? .zero
    return rect.offsetBy(dx: origin.x, dy: origin.y)
  }

  var bounds: CGRect { CGRect(origin: .zero, size: size) }
}
