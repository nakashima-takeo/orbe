import AppKit
import OrbeEditorCore

/// 差分のファイルの見出しの持ち主（差分の並び）——見出しの値を導き、絵を描き直させ、押下を受け、誤破棄防止の監視先と
/// 右クリックのメニューを答える。
@MainActor
protocol DiffHeaderZoneOwner: AnyObject {
  /// 見出し `zone` の値を導く（値の元が無ければ nil）。
  func deriveValue(of zone: DiffHeaderZone) -> DiffHeaderValue?
  /// 見出し `zone` の絵を描き直させる。
  func redraw(_ zone: DiffHeaderZone)
  /// 見出し `zone` の押せる場所 `control` が押された。
  func header(_ zone: DiffHeaderZone, didPress control: DiffHeaderControl)
  /// 見出し `zone` の押せる場所 `control` の誤破棄防止の監視先（並びが窓に載っていなければ nil）。
  func guardHost(of zone: DiffHeaderZone, for control: DiffHeaderControl)
    -> DiffHeaderZone.GuardHost?
  /// 見出し `zone` の右クリックのメニュー（nil なら出さない）。
  func menu(of zone: DiffHeaderZone) -> NSMenu?
}

extension DiffHeaderZone {
  func menu(at point: CGPoint, selection: ZoneMenuSelection?) -> ZoneMenu? {
    owner?.menu(of: self).map { ZoneMenu(menu: $0, includesSelection: false) }
  }
}
