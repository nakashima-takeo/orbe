import AppKit
import OrbeEditorCore

@MainActor
protocol DiffHeaderZoneOwner: AnyObject {
  func deriveValue(of zone: DiffHeaderZone) -> DiffHeaderValue?
  func redraw(_ zone: DiffHeaderZone)
  func header(_ zone: DiffHeaderZone, didPress control: DiffHeaderControl)
  func guardHost(of zone: DiffHeaderZone, for control: DiffHeaderControl)
    -> DiffHeaderZone.GuardHost?
  func menu(of zone: DiffHeaderZone) -> NSMenu?
}

extension DiffHeaderZone {
  func menu(at point: CGPoint, selection: ZoneMenuSelection?) -> ZoneMenu? {
    owner?.menu(of: self).map { ZoneMenu(menu: $0, includesSelection: false) }
  }
}
