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
  /// 区画 1 つ（空きの高さは置いたときに決める）。`band` は区画の上端の帯の高さ——見出しの高さ（文書の形では、見出しの
  /// 代わりに上端の余白）。
  struct Section {
    let id: AnyHashable
    let header: Header?
    let body: Body
    let band: Double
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
  var layout = StackLayout()
  /// 区画の id と、載っている面と、並びが描く絵から、区画の番号を引く表。
  var indexByID: [AnyHashable: Int] = [:]
  var indexBySurface: [ObjectIdentifier: Int] = [:]
  var indexByZone: [ObjectIdentifier: Int] = [:]
  /// 絵だけの区画の番号。
  var pictureIndices: Set<Int> = []
  /// 描画スレッドへ渡す区画の列（区画を置き直すたびに、その区画だけ書き換える）。
  var placeList: [PlaceSection] = []
  /// 載っている面（区画の順。左右の面は左・右の順）。
  var mounted: [MetalTextSurface] = []
  /// 区画の列を丸ごと置くたびに進む版（区画の id と番号の対応が変わりうる）。
  var listRevision = 0
  /// 区画の列か、倍率か、絵の高さが変わるたびに進む版（区画の上端の覚えを合わせ直す）。
  var sectionsRevision = 0
  /// 区画の上端と高さ（→ `geometry`）と、それを最後に合わせたときの鍵。
  private var measured: (key: [Int], geometry: StackGeometry)?
  /// 次に合わせるときに高さを測り直す区画（載っている面の区画のほかに。nil なら全部を測り直す）。
  var unmeasured: Set<Int>?
  /// 最後に出した区画の列と上端（見えている先頭を保つずらしの起点）と範囲。
  private(set) var committed: CommittedSections?
  private(set) var committedLimits: LimitsUpdate?
  /// 出す前の、並びに置いた位置（→ `placePosition` / `placeGlide`）。
  var pendingPosition: PendingPosition?
  /// なめらかに送っている目的地（→ `retargetGlide`）。
  var glideTarget: GlideTarget?
  /// なめらかな送りの開始後、終了をまだ載せる側へ知らせていない。
  var activeGlide = false
  /// キーと IME の行き先の面。
  weak var key: MetalTextSurface?
  /// 区画の id ごとの、中身を持っていたときの最後の高さ（空きの高さ）。
  var lastHeights: [AnyHashable: Double] = [:]
  /// 描いた見出しの絵（区画の番号で引く。近くの区画の分だけ）と、絵を材料に写す係。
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
  /// ポインタの位置（並びの view の座標。並びの外なら nil）。
  var pointer: CGPoint?
  /// 並びの view の大きさ（pt）・倍率・描く色空間・見えているか。
  private(set) var size = CGSize.zero
  private(set) var scale: CGFloat = 2
  private(set) var space = FrameMaterial.defaultSpace
  private(set) var visible = false
  /// まだ置き場の材料へ書いていない変化——区画の列（と配置と大きさ）か、それ以外（見出しと絵の材料・色・つまみ）。
  var listDirty = false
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
    place.syncInputContext()
    delegate?.stackDidChangeKeySurface(self)
  }

  /// 利用者の操作を受けた（載せる側へ知らせる）。
  func userDidInput() {
    delegate?.stackDidReceiveUserInput(self)
  }

  func close() {
    guard !isClosed else { return }
    pendingPosition = nil
    glideTarget = nil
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
    listDirty = true
    invalidate()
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

  // MARK: - 高さ

  /// 区画 `index` の中身の高さ（見出しを除く。閉じた面は 0）。
  func bodyHeight(of index: Int) -> Double {
    switch sections[index].body {
    case .none: 0
    case .picture(let entry): Double(max(0, entry.picture.height))
    case .surface(let surface): height(of: surface)
    case .pair(let left, let right): max(height(of: left), height(of: right))
    case .space(let height): height
    }
  }

  /// 面の縦の並びの全体の高さ（閉じた面は 0）。
  func height(of surface: MetalTextSurface) -> Double {
    guard !surface.isClosed else { return 0 }
    return surface.rows.totalHeight(lineCount: surface.currentContent?.text.lineCount ?? 1)
  }

  /// 区画の上端と高さの覚えの鍵——区画の列・倍率・絵の高さの版と、載っている面の縦の並びの版と行の数。
  var geometryKey: [Int] {
    var key = [sectionsRevision]
    key.reserveCapacity(1 + mounted.count * 2)
    for surface in mounted {
      key.append(surface.isClosed ? -1 : surface.rows.version)
      key.append(surface.currentContent?.text.lineCount ?? 1)
    }
    return key
  }

  /// 今の区画の上端と高さ。鍵 `geometryKey` が変わらない間は、覚えたものを使う。変わったら、置き直した区画と載っている面の
  /// 区画の高さだけを測り直す（区画の列を丸ごと置いたときと倍率が変わったときは、全部を測り直す）。
  var geometry: StackGeometry {
    let key = geometryKey
    if let measured, measured.key == key { return measured.geometry }
    let geometry: StackGeometry
    if let unmeasured, var kept = measured.take()?.geometry {
      for index in unmeasured.union(indexBySurface.values) {
        kept.setHeight(sectionHeight(of: index), of: index)
      }
      geometry = kept
    } else {
      geometry = StackGeometry(
        heights: sections.indices.lazy.map(sectionHeight(of:)), scale: Double(scale))
    }
    measured = (key, geometry)
    unmeasured = []
    return geometry
  }

  /// 区画 `index` の高さ（帯の高さ + 中身の高さ）。
  private func sectionHeight(of index: Int) -> Double {
    sections[index].band + bodyHeight(of: index)
  }

  /// 範囲の値——縦の端は、最後の区画の中身が面なら、その最後の項目の上端が、上端に留まった見出しのすぐ下に来る位置（末尾の
  /// 余白）、それ以外なら並びの下端が見えている下端に来る位置。
  func limits() -> LimitsUpdate {
    let geometry = geometry
    let height = Double(size.height)
    var lastTop = geometry.total - height
    if let last = sections.last, let surface = last.anchorSurface, !surface.isClosed {
      let lineCount = surface.currentContent?.text.lineCount ?? 1
      lastTop = geometry.top(sections.count - 1) + surface.rows.lastTop(lineCount: lineCount)
    }
    let cell = mounted.first.map { Double($0.config.cell) } ?? 7
    return LimitsUpdate(
      lastTop: lastTop, lineHeight: Double(style.lineHeight),
      viewport: SIMD2(Double(size.width), height), cell: cell,
      wraps: mounted.allSatisfy { $0.rows.wrapping != nil })
  }

  /// 区画の上端（面が載っていなければ nil）。
  func top(of surface: MetalTextSurface) -> Double? {
    indexBySurface[ObjectIdentifier(surface)].map { geometry.top($0) }
  }

  /// 出した——出した区画の列と範囲を覚え、置いた位置を手放し、置き場の材料へ書く変化を返す（変わっていなければ nil）。
  func didFlush(limits: LimitsUpdate) -> (@Sendable (inout PlaceMaterial) -> Void)? {
    let key = geometryKey
    if committed?.key != key {
      let ids = committed.flatMap { $0.list == listRevision ? $0.ids : nil } ?? sections.map(\.id)
      committed = CommittedSections(
        key: key, list: listRevision, ids: ids, sections: placeList, geometry: geometry)
    }
    committedLimits = limits
    switch pendingPosition {
    case .instant:
      glideTarget = nil
    case .glide(let pending):
      if let index = indexByID[pending.id] {
        glideTarget = GlideTarget(
          id: pending.id, offset: pending.offset,
          committedY: limits.clampY(geometry.top(index) + pending.offset))
      }
    case nil:
      break
    }
    pendingPosition = nil
    guard isDirty else { return nil }
    isDirty = false
    let list = listDirty ? placeSections() : nil
    listDirty = false
    let split = split
    let (size, scale, space, visible) = (size, scale, space, visible)
    let pictures = pictureMaterials()
    let headers = headerMaterials()
    let selection = textSelectionMaterial()
    let palette = StackPalette(style: style, divider: layout.divider, place.appearance, space)
    let thumb = thumbInput
    let reduceMotion = place.reduceMotion
    let overview = overview
    let reach = Double(split.reach(hitWidth: layout.divider.hitWidth))
    let dragging = press?.isDivider == true
    return { material in
      if let list { material.sections = list }
      material.split = (Double(split.left), Double(split.right))
      material.dividerReach = reach
      material.dividerDragging = dragging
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

  /// 描画スレッドへ渡す区画の列（絵だけの区画は、今の絵の高さにする）。
  private func placeSections() -> [PlaceSection] {
    for index in pictureIndices { placeList[index] = sections[index].place }
    return placeList
  }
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

/// 左右の面の組（同一性で比べる）。
struct StackPairKey: Hashable {
  let left: ObjectIdentifier
  let right: ObjectIdentifier
}

/// 左右の面の区画の、左の面の幅と、右の面の左端と幅（pt）。
struct StackSplit {
  let left: CGFloat
  let right: CGFloat
  let rightWidth: CGFloat

  /// 境の線の中央。
  var center: CGFloat { (left + right) / 2 }

  /// 当たりの幅 `hitWidth` の境の当たりの、線の中央から左右への広がり（線より狭くはしない）。
  func reach(hitWidth: CGFloat) -> CGFloat { max(hitWidth, right - left) / 2 }
}
