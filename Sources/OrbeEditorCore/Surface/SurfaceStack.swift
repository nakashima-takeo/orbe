import AppKit

/// 面の並び——区画を上から隙間なく積んで 1 本のスクロールにし、1 枚に描く。区画は見出し（任意）と中身（面 1 枚・左右の
/// 面・絵・空き、または無し）を持つ。
///
/// 並びに載っている面の `view`・`responder` は使わない（並びのものを使う）。面は同時に 1 つの並びにだけ載る。並びから
/// 外した面は、自分の view に描かれる。ミニマップを出す構成（`SurfacePresentation.showsMinimap`）の面は、載せられず、
/// 載っている間にその構成へ置き直すこともできない（呼び手の誤り）。並びが描く絵（見出しと絵だけの区画）に置けるのは箱・
/// 字・画像・押せる場所・選べる文で、入力欄を持つ絵は置けない（呼び手の誤り）。
///
/// 並びが描く絵の選べる文は、絵の差し込みの選べる文と同じく、字の上を押す・ドラッグ・ダブルクリック・⇧クリックで選び、
/// ⌘C でコピー、⌘A でまとまり全体、Esc で解く（ドラッグが見えている範囲の外へ出ても、自動ではスクロールしない）。選んで
/// いる間は、並びの絵の文がキーとコマンドの行き先（主）で、⌘C・⌘A・Esc だけが効き、キーの行き先の面は焦点の無い姿で
/// 描かれる。キーの行き先の面が主を名乗る（面の主を置く——本文を押す・選択を置く・入力欄を主にする。同じ主を置き直しても）
/// か、キーの行き先の面が替わると、主は面へ戻り、並びの絵の文の選択は解ける。選んだまとまりが描き直した絵から消えたとき
/// と、並びを閉じたときも解ける。絵の選べる文の上の押下だけが並びの view に焦点を取り、絵の箱・押せる場所・余白の押下は
/// 焦点を取らない。キーの行き先の面が無い間も選べる。
@MainActor
public protocol SurfaceStack: AnyObject {
  var view: NSView { get }
  var responder: NSView { get }
  var delegate: SurfaceStackDelegate? { get set }

  /// 区画の列と配置を丸ごと置く。区画の id は列の中で一意（破れば呼び手の誤り）。
  func setSections(_ sections: [StackSection], layout: StackLayout)
  /// 列の中の区画を、同じ id の区画 `sections` に置き直し、配置を置く。列の順と、ほかの区画は変えない。仕事は渡した
  /// 区画の数に比例し、列の長さに依らない。列に無い id と、重なる id は呼び手の誤り。
  func updateSections(_ sections: [StackSection], layout: StackLayout)

  /// キーと IME の行き先の面（並びに載っている面か nil）。面の本文・入力欄・絵の差し込みの選べる文と、ほかに当たらない所を
  /// 押すと、その面に移る。行き先の面が並びから外れたら nil。
  var keySurface: (any TextSurface)? { get set }

  /// 見えている区画の id（上から）。
  var visibleSections: [AnyHashable] { get }
  /// 見えている範囲を、上下に配置の「近くの区画」の余白ぶん広げた範囲に掛かる区画の id（上から。載せる側が、面を用意する
  /// 区画を決めるのに使う）。
  var nearbySections: [AnyHashable] { get }

  /// 区画 `id` の頭を、送り方 `motion` で上端に置く（列に無い id なら何もしない）。
  func scroll(toSection id: AnyHashable, motion: ScrollMotion)

  /// 並びが描いている絵（見出し・絵だけの区画）を、今の幅で問い直す。
  func redrawZone(_ zone: SurfaceZone)

  /// 閉じる。載っている面を外す。
  func close()
}

extension SurfaceStack {
  /// 区画 `id` の頭を一瞬で上端に置く（→ `scroll(toSection:motion:)`）。
  public func scroll(toSection id: AnyHashable) {
    scroll(toSection: id, motion: .instant)
  }
}

/// 並びの区画 1 つ。
public struct StackSection {
  public var id: AnyHashable
  public var header: Header?
  public var body: Body

  public init(id: AnyHashable, header: Header? = nil, body: Body) {
    self.id = id
    self.header = header
    self.body = body
  }

  /// 見出し——並びの幅で問う絵と、その高さ（絵が返す高さは、この高さと同じであること）と、下の影の出し方。見出しは、見えて
  /// いる先頭の区画のものが上端に留まり、次の区画の見出しに押し出される。
  public struct Header {
    public var zone: SurfaceZone
    public var height: CGFloat
    public var shadow: StackHeaderShadow

    public init(zone: SurfaceZone, height: CGFloat, shadow: StackHeaderShadow = .whenStuck) {
      self.zone = zone
      self.height = height
      self.shadow = shadow
    }
  }

  /// 中身。
  public enum Body {
    /// 見出しだけ。
    case none
    /// 並びの幅で問う絵（高さは絵が返した高さ）。
    case picture(SurfaceZone)
    case surface(any TextSurface)
    /// 左右の面（左の幅は配置が持つ）。並びは 2 面を互いの相手にする——2 面は並びの 1 本のスクロールで縦横に動き
    /// （折り返す面は横に送らない）、取引を共にする（片方の面への操作の中で、もう片方の面に行った操作は、同じ取引で
    /// 確定し、同じコマに出る）。
    /// 2 面とも折り返している間、上から同じ順番の項目（文書の行と差し込んだ行。絵の差し込みと空きは数えない）どうしの
    /// 高さは、段の多い方に揃う——段の少ない側の項目の下には、字の無い段ができる（`SurfacePresentation.gapStyle` の地が
    /// 出て、押せばその項目の最後の段に当たる）。項目の数が違う間は、短い方の数までが揃う。項目の中身が対応しているかは
    /// 面は確かめない（左右の項目の数と順を揃えるのは、並びを置く側）。折り返すかは 2 面の字の量の和で決まり、2 面で揃う
    /// （→ `TextSurface.setPresentation`）。
    case pair(left: any TextSurface, right: any TextSurface)
    /// まだ中身を置いていない区画。高さは、その id の区画が前に中身を持っていたなら、その最後の高さで、初めての id なら
    /// この見積もり。
    case space(estimatedHeight: CGFloat)
  }
}

/// 見出しの下の影——上端に留まっている間だけか、常にか。
public enum StackHeaderShadow: Sendable {
  case whenStuck
  case always
}

/// 並び全体で 1 つの配置。
public struct StackLayout: Equatable {
  /// 左右の面の区画の、左の面の幅と右の面の幅（pt）。右の面の幅は、残りから境の線の幅を引いた幅を超えない（nil なら
  /// その幅。残りの幅より狭ければ、余りは右端に空く）。
  public var leftWidth: CGFloat
  public var rightWidth: CGFloat?
  public var divider: Divider
  /// 「近くの区画」の余白——見えている高さの何枚ぶんを上下に広げるか。
  public var nearbyScreens: CGFloat

  public init(
    leftWidth: CGFloat = 0, rightWidth: CGFloat? = nil, divider: Divider = Divider(),
    nearbyScreens: CGFloat = 1
  ) {
    self.leftWidth = leftWidth
    self.rightWidth = rightWidth
    self.divider = divider
    self.nearbyScreens = nearbyScreens
  }

  /// 左右の面の間の境の線——線の幅と色、ドラッグとダブルクリックを受ける当たりの幅（線を中心に置く）、強調（nil なら出さない）。
  public struct Divider: Equatable {
    public var width: CGFloat
    public var color: NSColor
    public var hitWidth: CGFloat
    public var highlight: DividerHighlight?

    public init(
      width: CGFloat = 1, color: NSColor = .separatorColor, hitWidth: CGFloat = 8,
      highlight: DividerHighlight? = nil
    ) {
      self.width = width
      self.color = color
      self.hitWidth = hitWidth
      self.highlight = highlight
    }
  }

  /// 境の強調——当たりにポインタが載っている間と、境を引いている間、見えている全部の境の線の中央に重ねる縦の線の色と幅。
  public struct DividerHighlight: Equatable {
    public var color: NSColor
    public var width: CGFloat

    public init(color: NSColor, width: CGFloat) {
      self.color = color
      self.width = width
    }
  }
}

/// 並びの知らせの受け手。
@MainActor
public protocol SurfaceStackDelegate: AnyObject {
  /// 見えている区画か、近くの区画が変わった。
  func stackDidChangeSections(_ stack: any SurfaceStack)
  /// キーの行き先の面が変わった。
  func stackDidChangeKeySurface(_ stack: any SurfaceStack)
  /// 並びが利用者の操作（スクロール・押下・打鍵。どの区画の上かに依らない）を受けた。
  func stackDidReceiveUserInput(_ stack: any SurfaceStack)
  /// 境が引かれた（`left` は、ポインタの位置から出した左の面の幅）。
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat)
  /// 境がダブルクリックされた。
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack)
}
