import AppKit
import OrbeEditorCore

/// 文書の並び——Files の文書 1 つにつき 1 つ在り、その文書の面だけを文書の形で載せた面の並び。コード表示の本体の view・焦点の
/// 受け口・スクロールの位置の持ち主で、差分へ面を貸し、返されたら載せ直す。
///
/// 文書を読んでいた所を、コード表示・整形表示・差分の間で受け渡す唯一の場所でもある。並びの面が見せていない所を読んでいた
/// （差分から返された・整形表示で見せた）間だけ、その所を「まだ置いていない位置」（`held`）として持つ。面を貸している間は、
/// 貸す前の位置を持つ。返された面には差分の見え方が残っていることがあり（差分は見え方を戻さない）、行を pt に直すのは Files の
/// 見え方の縦の並びでなければならないので、置くのは、pane がこの並びを本体に載せる取引で、Files の見え方を載せた後（→
/// `placeHeldPosition`）。
@MainActor
final class DocumentStack {
  let document: EditorDocument
  private let stack: any SurfaceStack
  private var held: Held?

  /// 整形表示で読んでいた所——読んでいた所と、その所の上端から画面の上端までのずれ（pt。整形表示の座標）。
  struct RenderedPlace: Equatable {
    var position: ReadingPosition
    var shift: Double

    /// 本文が `old` から `new` に変わった後の、同じ所。文書の先頭を見ていれば先頭のまま——先頭に書き足された字を、そのまま見せる。
    func moved(from old: TextRope, to new: TextRope) -> RenderedPlace {
      if position == ReadingPosition(offset: 0), shift <= 0 { return self }
      return RenderedPlace(position: position.moved(from: old, to: new), shift: shift)
    }
  }

  /// まだ置いていない位置。
  private struct Held {
    var place: RenderedPlace
    /// `place` の字の位置が指す本文。
    var text: TextRope
    var version: Int
    var x: CGFloat
    /// 差分へ貸している。
    var lent: Bool
  }

  /// 文書 `document` の面を、文書の形の並び `stack` に載せる。
  init(document: EditorDocument, stack: any SurfaceStack) {
    self.document = document
    self.stack = stack
    mount()
  }

  var view: NSView { stack.view }
  var responder: NSView { stack.responder }

  /// 読んでいた所——まだ置いていない位置を持っていればその位置（今の本文の上に直したもの）、無ければ面の見えている範囲の先頭。
  var place: RenderedPlace {
    guard let held else {
      return RenderedPlace(position: document.surface.readingPosition, shift: 0)
    }
    guard held.version != document.version else { return held.place }
    return held.place.moved(from: held.text, to: document.text)
  }

  /// 整形表示で見せ始める——読んでいた所を、まだ持っていなければ覚える。見せていないコード表示の面は、本文が変わっても
  /// 縦の位置を保つだけで、読んでいた字を追わない。
  func holdPlace() {
    guard held == nil else { return }
    hold(place, lent: false)
  }

  /// 整形表示で読んでいる所を `place` にする——人がスクロールしたときと、開いた文書の見せる所が決まっているとき。差分へ貸している
  /// 間は、貸す前の位置を変えない。
  func didRead(_ place: RenderedPlace) {
    guard held?.lent != true else { return }
    hold(place, lent: false)
  }

  /// 差分へ面を貸す——読んでいた所を覚えてから面を外し、その所を返す。貸している面を貸すのは呼び手の誤り。
  func lend() -> ReadingPosition {
    precondition(held?.lent != true, "貸している面は貸さない")
    let place = place
    hold(place, lent: true)
    stack.setSections([], layout: StackLayout())
    return place.position
  }

  /// 差分から面が返された（借り手が自分の並びから外した後に呼ぶ）——面を載せ直し、まだ置いていない位置を、縦は `top`（nil なら
  /// 貸す前の位置）、横は貸す前の位置にする。貸していない面を返すのは呼び手の誤り。
  func giveBack(top: ReadingPosition?) {
    guard let lent = held, lent.lent else { preconditionFailure("貸していない面は返さない") }
    hold(top.map { RenderedPlace(position: $0, shift: 0) } ?? place, lent: false)
    mount()
  }

  /// まだ置いていない位置を面に置く（無ければ何もしない）——縦は読んでいた所を上端に、横は貸す前の位置に。pane がコード表示を
  /// 本体に載せる取引で、Files の見え方を載せた後に呼ぶ。縦と横は、同じ確定で並びの 1 つの位置になる。
  func placeHeldPosition() {
    guard let held, !held.lent else { return }
    let place = place
    self.held = nil
    document.surface.scroll(to: place.position)
    stack.scroll(toX: held.x)
  }

  private func hold(_ place: RenderedPlace, lent: Bool) {
    held = Held(
      place: place, text: document.text, version: document.version,
      x: held?.x ?? stack.horizontalPosition, lent: lent)
  }

  /// 面を載せ、キーの行き先に置く。
  private func mount() {
    stack.setSections(
      [StackSection(id: AnyHashable(0), body: .surface(document.surface))], layout: StackLayout())
    stack.keySurface = document.surface
  }
}
