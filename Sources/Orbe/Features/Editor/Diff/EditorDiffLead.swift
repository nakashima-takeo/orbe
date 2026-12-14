import OrbeEditorCore

/// 差分の並びの先頭に置く絵の区画のうち、並びとやりとりするもの（PR の概要など）。並びは、区画の絵を描き直させる処理を区画に
/// 設定し、並びが画面に出始めたときと出なくなったときを区画に知らせる。
@MainActor
protocol EditorDiffLead: SurfaceZone {
  /// 区画の絵を描き直させる処理（並びが設定する）。
  var redraw: () -> Void { get set }
  /// 先頭に見えている間、上端にファイルの見出しが留まっていない扱いとする（バーの右下の札をバーのすぐ下から並べる）。
  var coversTop: Bool { get }
  /// 直後の先頭ファイルの見出しの上端に罫線を引く。
  var rulesFirstHeader: Bool { get }
  /// 並びが画面に出始めた（`on` が true）か、出なくなった（false）。
  func setWatching(_ on: Bool)
}

extension EditorDiffLead {
  var coversTop: Bool { false }
  var rulesFirstHeader: Bool { false }
  func setWatching(_ on: Bool) {}
}
