import AppKit
import OrbeEditorCore

/// 文書の並び——Files の文書 1 つにつき 1 つ在り、その文書の面だけを文書の形で載せた面の並び。文書の本体の view・焦点の
/// 受け口・スクロールの位置の持ち主で、差分へ面を貸し、返されたら載せ直す。
///
/// 貸している間、並びは空で、位置を持たない。貸す前の位置（見えている範囲の先頭の位置と、横の位置）を覚え、返されたときに
/// 置き直す。
@MainActor
final class DocumentStack {
  let document: EditorDocument
  private let stack: any SurfaceStack
  private let surfaces: EditorSurfaces
  /// 貸す前の位置（貸している間だけ在る）。
  private var lent: (top: RowPosition, x: CGFloat)?

  /// 文書 `document` の面を、文書の形の並び `stack` に載せる。
  init(document: EditorDocument, stack: any SurfaceStack, surfaces: EditorSurfaces) {
    self.document = document
    self.stack = stack
    self.surfaces = surfaces
    mount()
  }

  var view: NSView { stack.view }
  var responder: NSView { stack.responder }

  /// 差分へ面を貸す——位置を覚えてから面を外し、貸す前の見えている範囲の先頭の位置を返す。貸している面を貸すのは呼び手の
  /// 誤り。
  func lend() -> RowPosition {
    precondition(lent == nil, "貸している面は貸さない")
    let top = document.surface.viewport.top
    lent = (top, stack.horizontalPosition)
    stack.setSections([], layout: StackLayout())
    return top
  }

  /// 差分から面が返された（借り手が自分の並びから外した後に呼ぶ）——面を載せ直し、縦は `top`（nil なら貸す前の位置）を
  /// 上端に、横は貸す前の位置に置く。縦と横は、同じ確定で並びの 1 つの位置になる。縦の位置は、確定のときの縦の並び（載せる
  /// 側が同じ取引の中で載せ替えた見え方を当てたもの）で、行から決まる。
  func giveBack(top: RowPosition?) {
    guard let lent else { return }
    self.lent = nil
    surfaces.transact {
      mount()
      document.surface.scroll(to: top ?? lent.top)
      stack.scroll(toX: lent.x)
    }
  }

  /// 面を載せ、キーの行き先に置く。
  private func mount() {
    stack.setSections(
      [StackSection(id: AnyHashable(0), body: .surface(document.surface))], layout: StackLayout())
    stack.keySurface = document.surface
  }
}
