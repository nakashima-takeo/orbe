import AppKit

/// 面の並び——区画を上から隙間なく積んで 1 本のスクロールにし、1 枚に描く。区画は見出し（任意）と中身（面 1 枚・左右の
/// 面・絵・空き、または無し）を持つ。
///
/// 面は同時に 1 つの並びにだけ載る——ほかの並びに載っている面を載せるのは呼び手の誤りで、載せる側は、前の並びから外して
/// から次の並びへ載せる。並びから外した面は描かれない（→ `TextSurface`）。俯瞰の出し方（`StackOverview`）は並びを作るときに決まる。つまみの並びには、
/// ミニマップを出す構成（`SurfacePresentation.showsMinimap`）の面を載せられず、載っている間にその構成へ置き直すことも
/// できない（呼び手の誤り）。並びが描く絵（見出しと絵だけの区画）に置けるのは箱・字・画像・押せる場所・選べる文で、入力欄を
/// 持つ絵は置けない（呼び手の誤り）。
///
/// 並びが描く絵の選べる文は、絵の差し込みの選べる文と同じく、字の上を押す・ドラッグ・ダブルクリック・⇧クリックで選び、
/// ⌘C でコピー、⌘A でまとまり全体、Esc で解く（ドラッグが見えている範囲の外へ出ても、自動ではスクロールしない）。選べる
/// 文に重なる押せる場所は、4pt を越えてドラッグすれば選択へ切り替わり（その時点で並びの view に焦点を取る）、越えずに離せば
/// 押せる場所の押下になる。選んでいる間は、並びの絵の文がキーとコマンドの行き先（主）で、⌘C・⌘A・Esc だけが効き、キーの
/// 行き先の面は焦点の無い姿で描かれる。選べる文の上（押せる場所と重ならない所）の右クリックは、並びを載せる側（`host`、
/// 無ければキーの行き先の面の `host`）が組むメニューを受け取り、選択の外なら押した点を選んで、選べる文のメニューを出す
/// （載せる側が無ければ出さない）。キーの行き先の面が主を名乗る（面の主を置く——本文を押す・選択を置く・入力欄を主にする。
/// 同じ主を置き直しても）か、キーの行き先の面が替わるか、`focusBody(of:)` を呼ぶか、絵の余白（ボタンと選べる文以外）を
/// 押すと、主は面へ戻り、並びの絵の文の選択は解ける。選んだまとまりが描き直した絵から消えたときと、並びを閉じたときも
/// 解ける。絵の選べる文の上の押下と右クリック（および重なる押せる場所の 4pt 超ドラッグ）だけが並びの view に焦点を取り、
/// 絵の箱・押せる場所のクリック・余白の押下は焦点を取らない（余白の押下で選択を解くときも焦点を動かさない）。キーの行き先の
/// 面が無い間も選べる。
@MainActor
public protocol SurfaceStack: AnyObject {
  var view: NSView { get }
  var responder: NSView { get }
  var delegate: SurfaceStackDelegate? { get set }
  /// 並びを載せる側（弱い参照）。並びが描く絵の選べる文の右クリックメニューなどを問う口。
  var host: (any TextSurfaceHost)? { get set }

  /// 区画の列と配置を丸ごと置く。区画の id は列の中で一意（破れば呼び手の誤り）。
  func setSections(_ sections: [StackSection], layout: StackLayout)
  /// 列の中の区画を、同じ id の区画 `sections` に置き直し、配置を置く。列の順と、ほかの区画は変えない。仕事は渡した
  /// 区画の数に比例し、列の長さに依らない。列に無い id と、重なる id は呼び手の誤り。
  func updateSections(_ sections: [StackSection], layout: StackLayout)

  /// キーと IME の行き先の面（並びに載っている面か nil）。面の本文・入力欄・絵の差し込みの選べる文と、ほかに当たらない所を
  /// 押すか、面の入力欄を主にする口（`TextSurface.focus(_:)`）を呼ぶと、その面に移る。行き先の面が並びから外れたら nil。
  var keySurface: (any TextSurface)? { get set }

  /// 並びの主がキーの行き先の面にあり、かつその面の主が本文にあるか（並びの絵の文・面の絵の差し込みの文・入力欄が主の
  /// ときと、キーの行き先の面が無いときは false）。
  var isBodyPrimary: Bool { get }

  /// キーの行き先を `surface`（`nil` または並びに載っていない面なら行き先無し）にして、主を本文へ戻す（選択とキャレットは
  /// 変えない）。並びの絵の文の選択は解き、離れる入力欄・前の面の変換は確定し、`surface` が並びに載っていればその面の本文を
  /// 主にして入力の文脈を揃える。今のキーの行き先を保ったまま主だけ本文へ戻すときは `focusBody(of: keySurface)` を呼ぶ。
  func focusBody(of surface: (any TextSurface)?)

  /// 見えている区画の id（上から）。
  var visibleSections: [AnyHashable] { get }
  /// 見えている範囲を、上下に配置の「近くの区画」の余白ぶん広げた範囲に掛かる区画の id（上から。載せる側が、面を用意する
  /// 区画を決めるのに使う）。
  var nearbySections: [AnyHashable] { get }

  /// 位置を保つ基準の区画——区画の列か面の縦の並びが変わっても、画面の同じ所に保つ区画。見せた区画（区画の頭へ送る操作か、
  /// 面の 2 つの位置の間・絵の差し込みの中の範囲を見せる操作の、最後の宛先）があればその区画、無ければ見えている先頭の区画。
  /// 見せた区画は、利用者が操作したとき・宛先の無い位置を置いたとき・その区画が列から消えたときに忘れる（なめらかに送って
  /// いる間は、送りを止めない操作では忘れない）。まだ確定していない置いた位置を当てた値。
  var anchorSection: AnyHashable? { get }

  /// 並びの中身への利用者の操作（並びに焦点がある間の打鍵・並びに添えたボタンの押下）を、並びの外で受けて並びへ届ける。並びが
  /// 自分で受けた操作と同じに扱い、受け手へ知らせる（→ `SurfaceStackDelegate.stackDidReceiveUserInput`）。
  func userDidInput()

  /// 区画 `id` の頭を、送り方 `motion` で上端に置く（列に無い id なら何もしない）。
  func scroll(toSection id: AnyHashable, motion: ScrollMotion)

  /// なめらかな送りが予約済み、または進行中か。
  var isGliding: Bool { get }

  /// 横の位置（pt。左端が 0）。並び全体で 1 つで、まだ確定していない置いた位置を当てた値。
  var horizontalPosition: CGFloat { get }

  /// 縦の位置（pt。先頭が 0）。まだ確定していない置いた位置を当てた値。
  var verticalPosition: CGFloat { get }

  /// 横の位置を `x` にする（縦は動かさない）。置いた値は並びの横の範囲に収まり、ほかの操作と同じ取引で確定する——同じ
  /// 確定の中で範囲が変われば、範囲が先、位置が後に当たる。同じ取引の中で載っている面が縦の位置を置けば、その縦の位置と
  /// この横の位置は、呼んだ順に依らず、どちらも残る。
  func scroll(toX x: CGFloat)

  /// 縦スクロール位置への相対補正量 `deltaY`（pt）を積み、確定時のずらし・範囲・置いた位置（なめらかな送りを含む）へ合成して収める。
  func adjustScroll(by deltaY: CGFloat)

  /// 載っている面 `surface` 内の行番号選択行 `row`（組 `group`）の上端の、並びの view 座標での Y 位置（pt）。
  func viewY(of row: NumberSelectRow, group: Int, in surface: any TextSurface) -> CGFloat?

  /// 並びが描いている絵（見出し・絵だけの区画）を、今の幅で問い直す。
  func redrawZone(_ zone: SurfaceZone)

  /// 並びが描いている絵 `zone` の押せる場所 `id` の、並びの view 座標での矩形（描いていなければ nil）。
  func buttonFrame(of id: AnyHashable, in zone: SurfaceZone) -> CGRect?

  /// 閉じる。載っている面を外す。
  func close()
}

extension SurfaceStack {
  /// 区画 `id` の頭を一瞬で上端に置く（→ `scroll(toSection:motion:)`）。
  public func scroll(toSection id: AnyHashable) {
    scroll(toSection: id, motion: .instant)
  }
}

/// 面の並びの俯瞰の出し方。並びを作るときに決まり、並びの寿命の間は変わらない。
public enum StackOverview: Sendable {
  /// 並びが、印の無い縦横のつまみを、右端と下端に重ねて描く。
  case thumbs
  /// 載っている面が、自分の表示の構成のとおりに俯瞰（ミニマップ・印つきの縦スクロールバー・横スクロールバー・上端の影・
  /// ミニマップの左の影）を描き、本文の上に見え方の上端の余白（`TextSurfaceStyle.topInset`）を空ける。行は上端の余白の下に
  /// 潜る。並びはつまみを描かない。置ける区画の列は、見出しの無い、面 1 枚の区画 1 つか、空（ほかは呼び手の誤り）。
  case document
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
    /// まだ中身を置いていない区画。高さは、その id の区画が列に居続けた間に中身を持っていたなら、その最後の高さで、それ
    /// 以外（初めての id か、列から一度外れて戻った id）ならこの見積もり。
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

  /// 左右の面の間の境の線——線の幅と色、ドラッグとダブルクリックを受ける当たりの幅（線を中心に置く）、強調（nil なら出さない）、様式。
  public struct Divider: Equatable {
    public var width: CGFloat
    public var color: NSColor
    public var hitWidth: CGFloat
    public var highlight: DividerHighlight?
    public var style: Style

    public init(
      width: CGFloat = 1, color: NSColor = .separatorColor, hitWidth: CGFloat = 8,
      highlight: DividerHighlight? = nil, style: Style = .line
    ) {
      self.width = width
      self.color = color
      self.hitWidth = hitWidth
      self.highlight = highlight
      self.style = style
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

extension StackLayout.Divider {
  /// 並列区画の境の様式——通常の 1 本線（`.line`）か、中央操作ガター（`.gutter`）。
  public enum Style: Equatable, Sendable {
    case line
    case gutter
  }
}

/// 並びの知らせの受け手。
@MainActor
public protocol SurfaceStackDelegate: AnyObject {
  /// 見えている区画か、近くの区画が変わった。
  func stackDidChangeSections(_ stack: any SurfaceStack)
  /// キーの行き先の面が変わった。
  func stackDidChangeKeySurface(_ stack: any SurfaceStack)
  /// 並びが利用者の操作を受けたか、並びの外で受けた操作が届いた。数えるのは、スクロール（ドラッグで運ぶ物を端に寄せた自動の
  /// スクロールも）・押下・右クリック・ドロップ・打鍵（面が処理する key equivalent と、IME が使ったキーも）・打鍵を通らない
  /// IME の入力（候補窓のクリック・絵文字の一覧など）・メニューとサービスのコマンド（⌘V など、キーで選んだものも）で、どの
  /// 区画の上かに依らない。面も並びも処理せずに流すキー（アプリのショートカット）・ホバー・無視する IME の呼び出し・載せる側が
  /// 頼んだ移動（区間を見せる・位置を置く）は数えない。押下と右クリックの続き（ドラッグ・離し・メニューの項目）は、始まりで
  /// 知らせる。1 つの操作で 2 回以上届くことがある（打鍵が IME の入力とコマンドになるとき）。
  func stackDidReceiveUserInput(_ stack: any SurfaceStack)
  /// 境が引かれた（`left` は、ポインタの位置から出した左の面の幅）。
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat)
  /// 境がダブルクリックされた。
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack)
  /// なめらかな送りが着地または中断で終わった。
  func stackDidEndGlide(_ stack: any SurfaceStack)
  /// 載っている面の本文へ利用者操作（本文・未変更行番号の押下、本文の編集・選択変更・IME 変換）があった。
  /// `stackDidReceiveUserInput` と違い、右クリックは数えない。
  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface)
}

extension SurfaceStackDelegate {
  public func stackDidEndGlide(_ stack: any SurfaceStack) {}
  public func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {}
}
