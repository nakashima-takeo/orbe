import OrbeEditorCore

/// 差分の並びの先頭に置く絵の区画のうち、並びとやりとりするもの（PR の概要）。並びは、区画の絵を描き直させる処理を区画に
/// 設定し、並びが画面に出始めたときと出なくなったときを区画に知らせる。
@MainActor
protocol EditorDiffLead: SurfaceZone {
  /// 区画の絵を描き直させる処理（並びが設定する）。
  var redraw: () -> Void { get set }
  /// 並びが画面に出始めた（`on` が true）か、出なくなった（false）。
  func setWatching(_ on: Bool)
}
