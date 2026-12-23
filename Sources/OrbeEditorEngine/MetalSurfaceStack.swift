import AppKit
import OrbeEditorCore

/// `SurfaceStack` の Metal 実装（main 側）。区画の列と配置を持ち、自分の置き場（→ `SurfacePlace`）に載せた面・絵・空きを
/// 上から積む。区画の上端は値として持たず、区画の高さ（見出しの高さ + 中身の高さ。面は縦の並びの高さ、左右の面は高い方、
/// 絵は絵の高さ、空きは並びが覚えた高さ）から、描画スレッドと同じ式（→ `StackGeometry`）で導く。
///
/// 区画の上端には帯（→ `Section.band`）が在る——見出しの高さで、文書の形では見え方の上端の余白（絵の無い、上端に留まる
/// 帯として扱う）。載っている面の上端の余白は、その区画の帯の高さ。面の中の縦の位置は「並びの位置 − 区画の上端」で
/// 決まり、面は帯の下から見せ、描く。上端に留まった見出しは、その区画の面の最初に見える行のすぐ上に来る。
@MainActor
final class MetalSurfaceStack: SurfaceStack {
  /// 区画 1 つ（id は `sectionIDs` が区画の順に持つ。空きの高さは置いたときに決める）。`band` は区画の上端の帯の高さ——
  /// 見出しの高さ（文書の形では、見出しの代わりに上端の余白）。`remembered` は、この id の区画が列に居続けた間に中身を
  /// 持っていたときの最後の高さ（空きの高さ）。
  struct Section {
    let header: Header?
    let body: Body
    let band: Double
    let remembered: Double?
  }

  struct Header {
    let zone: SurfaceZone
    let height: Double
    let shadow: StackHeaderShadow
  }

  enum Body {
    case none
    case picture(ZoneEntry)
    case surface(MetalTextSurface)
    case pair(MetalTextSurface, MetalTextSurface)
    case space(Double)
  }

  let style: TextSurfaceStyle
  let overview: StackOverview
  weak var delegate: SurfaceStackDelegate?
  weak var host: (any TextSurfaceHost)?
  var sections: [Section] = []
  /// 区画の id（区画の順）。列を丸ごと置くときだけ替わり、出した区画の id としてそのまま覚える。
  var sectionIDs: [StackSectionID] = []
  var layout = StackLayout()
  /// 区画の id と、載っている面と、並びが描いている絵（絵だけの区画の絵と、描いている見出しの絵）から、区画の番号を引く表。
  var indexByID: [StackSectionID: Int] = [:]
  var indexBySurface: [ObjectIdentifier: Int] = [:]
  var indexByZone: [ObjectIdentifier: Int] = [:]
  /// 絵だけの区画の番号。
  var pictureIndices: Set<Int> = []
  /// 描画スレッドへまだ渡していない区画（nil なら列を丸ごと渡す）。
  var unplaced: Set<Int>? = []
  /// 載っている面（区画の順。左右の面は左・右の順）。
  var mounted: [MetalTextSurface] = []
  /// 区画の列を丸ごと置くたびに進む版（区画の id と番号の対応が変わりうる）。
  var listRevision = 0
  /// 区画の列か、倍率か、絵の高さが変わるたびに進む版（区画の上端の覚えを合わせ直す）。
  var sectionsRevision = 0
  /// 区画の上端と高さ（→ `geometry`）と、それを最後に合わせたときの鍵。
  var measured: StackGeometry?
  var measuredKey: MeasuredKey?
  /// 区画の上端と高さを合わせ直すたびに進む版。
  var geometryVersion = 0
  /// 次に合わせるときに高さを測り直す区画（載っている面の区画のほかに。nil なら全部を測り直す）。
  var unmeasured: Set<Int>?
  /// 最後に出した区画の列と上端（位置を保つずらしの起点）と範囲。
  var committed: CommittedSections?
  private(set) var committedLimits: LimitsUpdate?
  /// 出した回数。
  private(set) var flushes = 0
  /// 出す前の、並びに置いた位置（→ `placePosition` / `placeDestination`）。
  var pendingPosition: PendingPosition?
  /// 出す前の相対縦スクロール補正量（→ `adjustScroll(by:)`）。
  var pendingScrollDeltaY: Double = 0
  /// 見せた区画（→ `RevealedSection`）。替えるのは出したときで、利用者の操作で忘れる。
  var revealed: RevealedSection?
  /// 見せ方を共有する処理の入れ子の深さと、その間に求めた見せ方（→ `withShown`）。
  var shownScopeDepth = 0
  var scopedShown: StackShown?
  /// なめらかな送りの開始後、終了をまだ載せる側へ知らせていない。
  var activeGlide = false
  /// キーと IME の行き先の面。
  weak var key: MetalTextSurface?
  /// 描いた見出しの絵（区画の番号で引く。近くの区画の分だけ。出し入れは `drawHeader` / `eraseHeader`）と、絵を材料に
  /// 写す係。
  var headers: [Int: ZoneEntry] = [:]
  let painter = ZonePainter()
  /// 最後に知らせた、見えている区画と近くの区画。
  var announced = AnnouncedSections()
  /// 並びが描く絵の文の選択と、キャッシュした選択の地の矩形（→ `MetalSurfaceStack+Selection`）。
  var textSelection: ZoneTextSelection?
  var textSelectionRects: [CGRect] = []
  /// 押している並びのもの（見出しと絵の押せる場所・選べる文・境・つまみ）と、ポインタの下の押せる場所。
  var press: StackPress?
  var hoveredButton: StackButton?
  /// 境を強調表示するか（ドラッグ中またはポインタが `.divider` 当たり上にある間）。
  var dividerHighlighted = false
  /// ポインタの位置（並びの view の座標。並びの外なら nil）。
  var pointer: CGPoint?
  /// 並びの view の大きさ（pt）・倍率・描く色空間・見えているか。
  private(set) var size = CGSize.zero
  private(set) var scale: CGFloat = 2
  private(set) var space = FrameMaterial.defaultSpace
  private(set) var visible = false
  /// 解いた並びの色と、解いたときの外観の名前・色空間・境（外観が変わったら捨てる）。
  var palette: (key: PaletteKey, colors: StackPalette)?
  /// まだ置き場の材料へ書いていない変化がある。
  var isDirty = false
  var isClosed = false
  private(set) lazy var place = SurfacePlace(stack: self)

  init(style: TextSurfaceStyle, overview: StackOverview) {
    self.style = style
    self.overview = overview
    _ = place
  }

  /// 見出しの無い区画の上端の帯の高さ（文書の形では上端の余白、つまみの並びでは 0）。
  var documentInset: Double { overview == .document ? Double(style.topInset) : 0 }

  var view: NSView { place.view }
  var responder: NSView { place.view }

  var keySurface: (any TextSurface)? {
    get { key }
    set { makeKey(newValue as? MetalTextSurface) }
  }

  /// id `id` の区画の番号（列に無ければ nil）。
  func index(of id: AnyHashable) -> Int? { indexByID[StackSectionID(id)] }

  /// 載っていればキーの行き先の面。
  var keySurfaceIfMounted: MetalTextSurface? {
    guard let key, indexBySurface[ObjectIdentifier(key)] != nil else { return nil }
    return key
  }

  /// キーの行き先を面 `surface` にする（載っていない面なら行き先を無くす）。変わるなら、主を面へ戻し（並びの絵の文の選択を
  /// 解く）、前の面の変換を確定し、並びの view に焦点があれば、前の面から焦点を外して次の面に移し、載せる側へ知らせる。
  func makeKey(_ surface: MetalTextSurface?) {
    let next = surface.flatMap { indexBySurface[ObjectIdentifier($0)] != nil ? $0 : nil }
    guard next !== key else { return }
    let previous = key
    previous?.primarySite?.editor.finishComposition(.commit)
    key = next
    place.returnPrimaryToKeySurface()
    let focused = place.isFocused
    if place.isFirstResponder {
      previous?.primarySite?.editor.focusDidLeave()
      previous?.focusDidChange(false)
      next?.focusDidChange(true)
    }
    previous?.updateFocus(false)
    next?.updateFocus(focused)
    place.viewIfLoaded?.clearCommandHoveredLink()
    place.syncInputContext()
    delegate?.stackDidChangeKeySurface(self)
  }

  /// 利用者の操作を受けた——見せた区画を忘れ、載せる側へ知らせる。なめらかに送っている間は忘れない（送りを止める操作は、
  /// 止める所で忘れる。→ `stopGlide`・`SurfacePlace.scroll`）。
  func userDidInput() {
    if !isGliding { revealed = nil }
    delegate?.stackDidReceiveUserInput(self)
  }

  /// 載っている面 `surface` の本文を操作した（載せる側へ知らせる）。
  func bodyDidInteract(on surface: MetalTextSurface) {
    delegate?.stack(self, didInteractWithBodyOf: surface)
  }

  func close() {
    guard !isClosed else { return }
    pendingPosition = nil
    pendingScrollDeltaY = 0
    revealed = nil
    activeGlide = false
    setSections([], layout: layout)
    isClosed = true
  }

  /// 並びの view の大きさ・倍率・描く色空間・見えているかが変わった。載っている面へ、それぞれの幅で同じ値を渡す。幅が
  /// 変われば絵だけの区画の絵を問い直す。
  func viewStateDidChange(size: CGSize, scale: CGFloat, space: CGColorSpace, visible: Bool) {
    guard
      size != self.size || scale != self.scale || space != self.space || visible != self.visible
    else { return }
    let widened = size.width != self.size.width
    let looks = scale != self.scale || space != self.space
    if scale != self.scale {
      sectionsRevision += 1
      unmeasured = nil
    }
    (self.size, self.scale, self.space, self.visible) = (size, scale, space, visible)
    for surface in mounted { resize(surface, force: true) }
    if widened { widthDidChange() }
    if looks { appearanceDidChange() }
    invalidate()
    place.markPointerDirty()
  }

  /// 面 `surface` へ、区画の中の幅と並びの高さ・倍率・色空間を渡す（`force` でなければ、面の大きさが
  /// 変わるときだけ）。
  func resize(_ surface: MetalTextSurface, force: Bool) {
    let next = CGSize(width: frame(of: surface).width, height: size.height)
    guard force || next != surface.size else { return }
    surface.viewStateDidChange(size: next, scale: scale, space: space)
  }

  /// 面 `surface` の描く矩形の左端と幅（面 1 枚の区画は並びの幅、左右の面の区画は左が配置の左の幅、右が配置の右の幅——
  /// 残りから境の線の幅を引いた幅を超えない）。
  func frame(of surface: MetalTextSurface) -> (x: CGFloat, width: CGFloat) {
    guard let index = indexBySurface[ObjectIdentifier(surface)],
      case .pair(_, let right) = sections[index].body
    else { return (0, size.width) }
    let split = split
    return right === surface ? (split.right, split.rightWidth) : (0, split.left)
  }

  var split: StackSplit {
    let left = min(max(0, layout.leftWidth), size.width)
    let right = min(size.width, left + layout.divider.width)
    let rest = max(0, size.width - right)
    return StackSplit(
      left: left, right: right, rightWidth: min(rest, max(0, layout.rightWidth ?? rest)))
  }

  func invalidate() {
    isDirty = true
    place.flushLater()
  }

  /// 出した——見せた区画を `next` に替え、出した区画の列と範囲を覚え、置いた位置と相対補正量を手放し、置き場の材料へ書く変化を
  /// 返す（変わっていなければ nil）。
  func didFlush(limits: LimitsUpdate, revealed next: RevealedSection?) -> (
    @Sendable (inout PlaceMaterial) -> Void
  )? {
    revealed = next
    commitSections()
    committedLimits = limits
    flushes += 1
    pendingPosition = nil
    pendingScrollDeltaY = 0
    guard isDirty else { return nil }
    isDirty = false
    let placed = takeUnplaced()
    let split = split
    let (size, scale, space, visible) = (size, scale, space, visible)
    let pictures = pictureMaterials()
    let headers = headerMaterials()
    let selection = textSelectionMaterial()
    let palette = resolvedPalette()
    let thumb = thumbInput
    let reduceMotion = place.reduceMotion
    let overview = overview
    let dividerStyle = layout.divider.style
    let highlighted = computeDividerHighlighted()
    dividerHighlighted = highlighted
    return { material in
      material.place(placed)
      material.split = (Double(split.left), Double(split.right))
      material.dividerStyle = dividerStyle
      material.dividerHighlighted = highlighted
      material.size = size
      material.scale = scale
      material.space = space
      material.visible = visible
      material.pictures = pictures
      material.headers = headers
      material.textSelection = selection
      material.palette = palette
      material.thumb = thumb
      material.reduceMotion = reduceMotion
      material.overview = overview
    }
  }

  /// 描画スレッドへまだ渡していない区画を手放して返す（絵だけの区画は、今の絵の高さにする）。
  private func takeUnplaced() -> PlaceSectionsChange {
    defer { unplaced = [] }
    guard let unplaced else { return .whole(sections.map(\.place)) }
    return .changed(unplaced.sorted().map { ($0, sections[$0].place) })
  }

  /// 並びの色——外観の名前・色空間・境が、最後に解いたときと同じなら、解いたものを使う。
  private func resolvedPalette() -> StackPalette {
    let appearance = place.appearance
    let key = PaletteKey(appearance: appearance.name, space: space, divider: layout.divider)
    if let palette, palette.key == key { return palette.colors }
    let colors = StackPalette(style: style, divider: layout.divider, appearance, space)
    palette = (key, colors)
    return colors
  }
}

/// 区画の id と、一度だけ求めたそのハッシュ。区画を引く表は、ハッシュの違う id とは id を比べずに見分ける（`AnyHashable`
/// どうしの比較は、中の値を取り出すたびに型を確かめ、大きな値では確保も伴う）。
struct StackSectionID: Hashable {
  let id: AnyHashable
  private let hash: Int

  init(_ id: AnyHashable) {
    self.id = id
    hash = id.hashValue
  }

  static func == (lhs: StackSectionID, rhs: StackSectionID) -> Bool {
    lhs.hash == rhs.hash && lhs.id == rhs.id
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(hash)
  }
}

/// 並びの色を解いたときの外観の名前・色空間・境。
struct PaletteKey: Equatable {
  let appearance: NSAppearance.Name
  let space: CGColorSpace
  let divider: StackLayout.Divider
}

extension MetalSurfaceStack.Section {
  /// 載っている面（左右の面は左・右の順）。
  var surfaces: [MetalTextSurface] {
    switch body {
    case .surface(let surface): [surface]
    case .pair(let left, let right): [left, right]
    case .none, .picture, .space: []
    }
  }

  /// 見えている先頭を保つずらしと末尾の余白に使う面（左右の面は、行の高さを対で揃えているので右の面）。
  var anchorSurface: MetalTextSurface? {
    switch body {
    case .surface(let surface): surface
    case .pair(_, let right): right
    case .none, .picture, .space: nil
    }
  }

  /// 中身（面・絵）を持つ（空きにしたとき、この高さを覚える）。
  var holdsContent: Bool {
    switch body {
    case .picture, .surface, .pair: true
    case .none, .space: false
    }
  }

  /// 左右の面の組の鍵。
  var pairKey: StackPairKey? {
    guard case .pair(let left, let right) = body else { return nil }
    return StackPairKey(left: ObjectIdentifier(left), right: ObjectIdentifier(right))
  }
}
