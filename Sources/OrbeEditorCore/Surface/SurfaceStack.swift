import AppKit

/// 面の並び——区画を上から隙間なく積んで 1 本のスクロールにし、1 枚に描く。区画は中身（面 1 枚・空き）を持つ。
///
/// 並びに載っている面の `view`・`responder` は使わない（並びのものを使う）。面は同時に 1 つの並びにだけ載る。並びから
/// 外した面は、自分の view に描かれる。
@MainActor
public protocol SurfaceStack: AnyObject {
  var view: NSView { get }
  var responder: NSView { get }

  /// 区画の列を丸ごと置く。区画の id は列の中で一意（破れば呼び手の誤り）。
  func setSections(_ sections: [StackSection])

  /// キーと IME の行き先の面（並びに載っている面か nil）。面の本文・入力欄・絵の差し込みの選べる文を押すと、その面に
  /// 移る。行き先の面が並びから外れたら nil。
  var keySurface: (any TextSurface)? { get set }

  /// 閉じる。載っている面を外す。
  func close()
}

/// 並びの区画 1 つ。
public struct StackSection {
  public var id: AnyHashable
  public var body: Body

  public init(id: AnyHashable, body: Body) {
    self.id = id
    self.body = body
  }

  /// 中身。
  public enum Body {
    case surface(any TextSurface)
    /// まだ中身を置いていない区画。高さは、その id の区画が前に中身を持っていたなら、その最後の高さで、初めての id なら
    /// この見積もり。
    case space(estimatedHeight: CGFloat)
  }
}
