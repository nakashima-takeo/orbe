import AppKit
import OrbeEditorCore

/// 点の下の並びのもの。見出し（上端に留まっているものを含む）・つまみ・境の当たりが、区画の中身より先に当たる。
enum StackHit {
  case surface(MetalTextSurface)
  /// 区画 `index` の見出しか絵だけの区画の絵と、絵の中の点。
  case header(Int, CGPoint)
  case picture(Int, CGPoint)
  /// 並列区画の境上の畳み帯（左面と畳みの添字）。
  case pairFold(MetalTextSurface, Int)
  /// 並列区画の中央操作ガターのボタン（左面とボタン id）。
  case pairGutterButton(MetalTextSurface, Int)
  /// 並列区画の中央操作ガター上の飾り帯（非インタラクティブ）。
  case pairRowBand
  case divider
  case thumb(StackThumb.Axis)
  /// 空き・見出しだけの区画の下・区画の無い所。
  case none

  /// 区画の中身の面（面でなければ nil）。
  var surface: MetalTextSurface? {
    if case .surface(let surface) = self { return surface }
    return nil
  }
}

/// 見出しか絵だけの区画の押せる場所（絵と id で引く）。絵そのものを持つので、絵を描かなくなった後も出たことを知らせられる。
struct StackButton: Equatable {
  let zone: SurfaceZone
  let id: AnyHashable

  static func == (lhs: StackButton, rhs: StackButton) -> Bool {
    lhs.zone === rhs.zone && lhs.id == rhs.id
  }
}

/// 押している押せる場所——絵・id・押した位置（並びの view の座標）と、重なる選べる文（まとまりと位置）。
struct StackButtonPress {
  let zone: ObjectIdentifier
  let id: AnyHashable
  let down: CGPoint
  let text: (AnyHashable, Int)?
}

/// 押している並びのもの——押せる場所（選べる文に重なれば 4pt を越えてドラッグしたときに選択へ切り替わる）、絵の選べる文
/// （引けば選択を伸ばす）、境（押した点から左の面の右端までの距離を保って引く）、つまみ（押したときの位置と点のその向きの
/// 座標 `from` から引く）。
enum StackPress {
  case button(StackButtonPress)
  case text
  /// 並列区画の境上の畳み帯を押している（左面・畳みの添字・押したときの行範囲）。
  case pairFold(MetalTextSurface, Int, Range<Int>)
  /// 並列区画の中央操作ガターのボタンを押している（左面・ボタン id・押したときの並びの版）。
  case pairGutterButton(MetalTextSurface, Int, rowsVersion: Int)
  case divider(grab: CGFloat)
  case thumb(StackThumb.Axis, ScrollbarGeometry, from: CGFloat)
  /// 何も受けない所（離すまで何もしない）。
  case idle

  /// 引いているつまみの向き。
  var thumbAxis: StackThumb.Axis? {
    if case .thumb(let axis, _, _) = self { return axis }
    return nil
  }

  var isDivider: Bool {
    if case .divider = self { return true }
    return false
  }
}
