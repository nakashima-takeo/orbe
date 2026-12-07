import AppKit
import OrbeEditorCore

/// 文書の並び——Files の文書 1 つにつき 1 つ在り、その文書の面だけを文書の形で載せた面の並び。文書の本体の view・焦点の
/// 受け口・スクロールの位置の持ち主で、差分へ面を貸し、返されたら載せ直す。
///
/// 貸している間、並びは空で、位置を持たない。貸す前の位置（見えている範囲の先頭の位置と、横の位置）を覚え、返された面を
/// 載せ直しても、その位置はまだ置かない——返された面には差分の見え方が残っていることがあり（差分は見え方を戻さない）、
/// 行を pt に直すのは Files の見え方の縦の並びでなければならないから。置くのは、pane がこの並びを本体に載せる取引で、
/// Files の見え方を載せた後（→ `placeReturnedPosition`）。置くまでの間にまた貸すときは、その位置を貸す前の位置とする。
@MainActor
final class DocumentStack {
  let document: EditorDocument
  private let stack: any SurfaceStack
  /// 置き直す位置の持ち方——貸している間と、返されてまだ置いていない間だけ、位置を持つ。
  private var held: Held?

  private struct Held {
    var top: RowPosition
    var x: CGFloat
    /// 貸している（偽なら、返されてまだ置いていない）。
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

  /// 差分へ面を貸す——位置を覚えてから面を外し、貸す前の見えている範囲の先頭の位置を返す。返されてまだ置いていない位置を
  /// 持っていれば、今の位置ではなく、その位置を貸す前の位置とする。貸している面を貸すのは呼び手の誤り。
  func lend() -> RowPosition {
    precondition(held?.lent != true, "貸している面は貸さない")
    let position =
      held ?? Held(top: document.surface.viewport.top, x: stack.horizontalPosition, lent: false)
    held = Held(top: position.top, x: position.x, lent: true)
    stack.setSections([], layout: StackLayout())
    return position.top
  }

  /// 差分から面が返された（借り手が自分の並びから外した後に呼ぶ）——面を載せ直し、置き直す位置を、縦は `top`（nil なら
  /// 貸す前の位置）、横は貸す前の位置として持つ。位置は、本体に載せる取引で置く（→ `placeReturnedPosition`）。貸して
  /// いない面を返すのは呼び手の誤り。
  func giveBack(top: RowPosition?) {
    guard let lent = held, lent.lent else { preconditionFailure("貸していない面は返さない") }
    held = Held(top: top ?? lent.top, x: lent.x, lent: false)
    mount()
  }

  /// 返されてまだ置いていない位置を置く（無ければ何もしない）——縦はその行を上端に、横はその位置に。pane が並びを本体に
  /// 載せる取引で、Files の見え方を載せた後に呼ぶ。縦と横は、同じ確定で並びの 1 つの位置になる。縦の位置は、その行を、
  /// 確定のときの縦の並び（同じ取引の中で載せた Files の見え方を当てたもの）で pt にしたもの。
  func placeReturnedPosition() {
    guard let returned = held, !returned.lent else { return }
    held = nil
    document.surface.scroll(to: returned.top)
    stack.scroll(toX: returned.x)
  }

  /// 面を載せ、キーの行き先に置く。
  private func mount() {
    stack.setSections(
      [StackSection(id: AnyHashable(0), body: .surface(document.surface))], layout: StackLayout())
    stack.keySurface = document.surface
  }
}
