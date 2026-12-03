import AppKit
import OrbeEditorCore

/// `SurfaceStack` の Metal 実装（main 側）。区画の列と配置を持ち、自分の置き場（→ `SurfacePlace`）に載せた面・絵・空きを
/// 上から積む。区画の上端は値として持たず、区画の高さ（見出しの高さ + 中身の高さ。面は縦の並びの高さ、左右の面は高い方、
/// 絵は絵の高さ、空きは並びが覚えた高さ）から、描画スレッドと同じ式（→ `StackGeometry`）で導く。
///
/// 載っている面の上端の余白は、その区画の見出しの高さ。面の中の縦の位置は「並びの位置 − 区画の上端」で決まり、
/// 面は見出しの帯の下から見せ、描く。上端に留まった見出しは、その区画の面の最初に見える行のすぐ上に来る。
@MainActor
final class MetalSurfaceStack: SurfaceStack {
  /// 区画 1 つ（空きの高さは置いたときに決める）。
  struct Section {
    let id: AnyHashable
    let header: Header?
    let body: Body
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
  weak var delegate: SurfaceStackDelegate?
  var sections: [Section] = []
  var layout = StackLayout()
  /// 区画の id と、載っている面と、並びが描く絵から、区画の番号を引く表。
  var indexByID: [AnyHashable: Int] = [:]
  var indexBySurface: [ObjectIdentifier: Int] = [:]
  var indexByZone: [ObjectIdentifier: Int] = [:]
  /// 載っている面（区画の順。左右の面は左・右の順）。
  var mounted: [MetalTextSurface] = []
  /// 区画の列か、倍率か、絵の高さが変わるたびに進む版（区画の上端の覚えを捨てる）。
  var sectionsRevision = 0
  private var cachedGeometry: (key: [Int], geometry: StackGeometry)?
  /// 最後に出した区画の列と上端（見えている先頭を保つずらしの起点）と範囲。
  private(set) var committed: CommittedSections?
  private(set) var committedLimits: LimitsUpdate?
  /// 出す前の、並びに置いた位置。
  var pendingPosition: SIMD2<Double>?
  /// キーと IME の行き先の面。
  weak var key: MetalTextSurface?
  /// 区画の id ごとの、中身を持っていたときの最後の高さ（空きの高さ）。
  var lastHeights: [AnyHashable: Double] = [:]
  /// 描いた見出しの絵（区画の id で引く。近くの区画の分だけ）と、絵を材料に写す係。
  var headers: [AnyHashable: ZoneEntry] = [:]
  let painter = ZonePainter()
  /// 最後に知らせた、見えている区画と近くの区画。
  var announced: (visible: [AnyHashable], nearby: [AnyHashable]) = ([], [])
  /// 押している並びのもの（見出しと絵の押せる場所・境・つまみ）と、ポインタの下の押せる場所。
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

  init(style: TextSurfaceStyle) {
    self.style = style
    _ = place
  }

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

  /// キーの行き先を面 `surface` にする（載っていない面なら行き先を無くす）。前の面の変換を確定し、並びの view に焦点が
  /// あれば、前の面から焦点を外して次の面に移す。変われば載せる側へ知らせる。
  func makeKey(_ surface: MetalTextSurface?) {
    let next = surface.flatMap { indexBySurface[ObjectIdentifier($0)] != nil ? $0 : nil }
    guard next !== key else { return }
    let previous = key
    previous?.primarySite?.editor.finishComposition(.commit)
    key = next
    let focused = place.isFocused
    if place.isFirstResponder {
      previous?.inputScope { previous?.primarySite?.editor.focusDidLeave() }
      previous?.focusDidChange(false)
      next?.focusDidChange(true)
    }
    previous?.updateFocus(false)
    next?.updateFocus(focused)
    delegate?.stackDidChangeKeySurface(self)
  }

  func close() {
    guard !isClosed else { return }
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
    if scale != self.scale { sectionsRevision += 1 }
    (self.size, self.scale, self.space, self.visible) = (size, scale, space, visible)
    for surface in mounted { resize(surface, force: true) }
    if widened { widthDidChange() }
    if looks { appearanceDidChange() }
    listDirty = true
    invalidate()
  }

  /// 面 `surface` へ、区画の中の幅と並びの高さ・倍率・色空間・見えているかを渡す（`force` でなければ、面の大きさが
  /// 変わるときだけ）。
  func resize(_ surface: MetalTextSurface, force: Bool) {
    let next = CGSize(width: frame(of: surface).width, height: size.height)
    guard force || next != surface.size else { return }
    surface.viewStateDidChange(size: next, scale: scale, space: space, visible: visible)
  }

  /// 面 `surface` の描く矩形の左端と幅（面 1 枚の区画は並びの幅、左右の面の区画は左が配置の左の幅、右が残りから境の線の
  /// 幅を引いた幅）。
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
    return StackSplit(left: left, right: right, rightWidth: max(0, size.width - right))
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

  /// 今の区画の上端と高さ（区画の列・倍率・絵の高さ・載っている面の縦の並びと行の数が変わらない間は、覚えたものを使う）。
  var geometry: StackGeometry {
    var key = [sectionsRevision]
    key.reserveCapacity(1 + mounted.count * 2)
    for surface in mounted {
      key.append(surface.isClosed ? -1 : surface.rows.version)
      key.append(surface.currentContent?.text.lineCount ?? 1)
    }
    if let cachedGeometry, cachedGeometry.key == key { return cachedGeometry.geometry }
    let geometry = StackGeometry(
      heights: sections.indices.lazy.map { index in
        (self.sections[index].header?.height ?? 0) + self.bodyHeight(of: index)
      }, scale: Double(scale))
    cachedGeometry = (key, geometry)
    return geometry
  }

  /// 範囲の値——縦の端は、最後の区画の中身が面なら、その最後の項目の上端が、上端に留まった見出しのすぐ下に来る位置（末尾の
  /// 余白）、それ以外なら並びの下端が見えている下端に来る位置。
  func limits() -> LimitsUpdate {
    let geometry = geometry
    let height = Double(size.height)
    var lastTop = geometry.total - height
    if let last = sections.last, let surface = last.anchorSurface, !surface.isClosed {
      let lineCount = surface.currentContent?.text.lineCount ?? 1
      lastTop = geometry.tops[sections.count - 1] + surface.rows.lastTop(lineCount: lineCount)
    }
    let cell = mounted.first.map { Double($0.config.cell) } ?? 7
    return LimitsUpdate(
      lastTop: lastTop, lineHeight: Double(style.lineHeight),
      viewport: SIMD2(Double(size.width), height), cell: cell,
      wraps: mounted.allSatisfy { $0.rows.wrapping != nil })
  }

  /// 区画の上端（面が載っていなければ nil）。
  func top(of surface: MetalTextSurface) -> Double? {
    indexBySurface[ObjectIdentifier(surface)].map { geometry.tops[$0] }
  }

  /// 出した——出した区画の列と範囲を覚え、置いた位置を手放し、置き場の材料へ書く変化を返す（変わっていなければ nil）。
  func didFlush(limits: LimitsUpdate) -> (@Sendable (inout PlaceMaterial) -> Void)? {
    if committed?.revision != sectionsRevision || committed?.geometry.tops != geometry.tops {
      committed = CommittedSections(
        revision: sectionsRevision, ids: sections.map(\.id),
        surfaces: sections.map { $0.anchorSurface.map(ObjectIdentifier.init) },
        geometry: geometry)
    }
    committedLimits = limits
    pendingPosition = nil
    guard isDirty else { return nil }
    isDirty = false
    let list = listDirty ? placeSections() : nil
    listDirty = false
    let split = split
    let (size, scale, space, visible) = (size, scale, space, visible)
    let pictures = pictureMaterials()
    let headers = headerMaterials()
    let palette = StackPalette(style: style, divider: layout.divider, place.appearance, space)
    let thumb = thumbInput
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
      material.palette = palette
      material.thumb = thumb
    }
  }

  /// 描画スレッドへ渡す区画の列。
  private func placeSections() -> [PlaceSection] {
    sections.map { section in
      let body: PlaceSection.Body =
        switch section.body {
        case .none: .none
        case .picture(let entry): .picture(Double(max(0, entry.picture.height)))
        case .surface(let surface): .surface(surface.id)
        case .pair(let left, let right): .pair(left.id, right.id)
        case .space(let height): .space(height)
        }
      return PlaceSection(
        header: section.header.map { PlaceSection.Header(height: $0.height, shadow: $0.shadow) },
        body: body)
    }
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
