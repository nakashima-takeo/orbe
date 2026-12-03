import AppKit
import OrbeEditorCore

/// `SurfaceStack` の Metal 実装（main 側）。区画の列を持ち、自分の置き場（→ `SurfacePlace`）に載せた面と空きを上から
/// 積む。区画の上端は値として持たず、区画の高さ（面は縦の並びの高さ、空きは並びが覚えた高さ）から、描画スレッドと
/// 同じ式（→ `StackGeometry`）で導く。
@MainActor
final class MetalSurfaceStack: SurfaceStack {
  /// 区画 1 つ（空きの高さは置いたときに決める）。
  struct Section {
    let id: AnyHashable
    let body: Body
  }

  enum Body {
    case surface(MetalTextSurface)
    case space(Double)
  }

  private(set) var sections: [Section] = []
  /// 区画の id と、載っている面から、区画の番号を引く表。
  private(set) var indexByID: [AnyHashable: Int] = [:]
  private var indexBySurface: [ObjectIdentifier: Int] = [:]
  /// 載っている面（区画の順）。
  private(set) var mounted: [MetalTextSurface] = []
  /// 区画の列か倍率が変わるたびに進む版（区画の上端の覚えを捨てる）。
  private var sectionsRevision = 0
  private var cachedGeometry: (key: [Int], geometry: StackGeometry)?
  /// 最後に出した区画の列と上端（見えている先頭を保つずらしの起点）と範囲。
  private(set) var committed: CommittedSections?
  private(set) var committedLimits: LimitsUpdate?
  /// 出す前の、並びに置いた位置。
  var pendingPosition: SIMD2<Double>?
  /// キーと IME の行き先の面。
  private weak var key: MetalTextSurface?
  /// 区画の id ごとの、中身を持っていたときの最後の高さ（空きの高さ）。
  private var lastHeights: [AnyHashable: Double] = [:]
  /// 並びの view の大きさ（pt）・倍率・描く色空間・見えているか。
  private(set) var size = CGSize.zero
  private(set) var scale: CGFloat = 2
  private(set) var space = FrameMaterial.defaultSpace
  private(set) var visible = false
  /// 区画の列か大きさが変わり、まだ置き場の材料へ書いていない。
  private(set) var isDirty = false
  private var isClosed = false
  private(set) lazy var place = SurfacePlace(stack: self)

  init() {
    _ = place
  }

  var view: NSView { place.view }
  var responder: NSView { place.view }

  func setSections(_ list: [StackSection]) {
    guard !isClosed else { return }
    precondition(Set(list.map(\.id)).count == list.count, "区画の id は列の中で一意")
    for section in sections {
      if case .surface(let surface) = section.body { lastHeights[section.id] = height(of: surface) }
    }
    let next = list.map { section in
      switch section.body {
      case .surface(let surface):
        guard let surface = surface as? MetalTextSurface else {
          preconditionFailure("並びに載せる面は、makeMetalTextSurface で作った面")
        }
        return Section(id: section.id, body: .surface(surface))
      case .space(let estimate):
        return Section(id: section.id, body: .space(lastHeights[section.id] ?? Double(estimate)))
      }
    }
    let surfaces = next.compactMap(\.surface)
    let kept = Set(surfaces.map(ObjectIdentifier.init))
    let before = Set(mounted.map(ObjectIdentifier.init))
    if let key, !kept.contains(ObjectIdentifier(key)) { makeKey(nil) }
    for surface in mounted where !kept.contains(ObjectIdentifier(surface)) {
      surface.move(to: nil)
    }
    sections = next
    mounted = surfaces
    indexByID = Dictionary(uniqueKeysWithValues: next.enumerated().map { ($1.id, $0) })
    indexBySurface = Dictionary(
      uniqueKeysWithValues: next.enumerated().compactMap { index, section in
        section.surface.map { (ObjectIdentifier($0), index) }
      })
    sectionsRevision += 1
    for surface in surfaces where !before.contains(ObjectIdentifier(surface)) {
      surface.move(to: place)
      surface.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
      surface.updateFocus(false)
    }
    invalidate()
  }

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
  /// あれば、前の面から焦点を外して次の面に移す。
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
  }

  /// 点（並びの view の座標）の下の区画の面（区画の中身が面でなければ nil。最後の区画は並びの下端まで）。
  func surface(at point: CGPoint) -> MetalTextSurface? {
    guard !sections.isEmpty else { return nil }
    let y = Double(point.y) + place.scroll.peek(at: CACurrentMediaTime()).position.y
    let index = min(geometry.sections(from: y, to: y).lowerBound, sections.count - 1)
    return sections[index].surface
  }

  func close() {
    guard !isClosed else { return }
    setSections([])
    isClosed = true
  }

  /// 並びの view の大きさ・倍率・描く色空間・見えているかが変わった。載っている面へ同じ値を渡す。
  func viewStateDidChange(size: CGSize, scale: CGFloat, space: CGColorSpace, visible: Bool) {
    guard
      size != self.size || scale != self.scale || space != self.space || visible != self.visible
    else { return }
    if scale != self.scale { sectionsRevision += 1 }
    (self.size, self.scale, self.space, self.visible) = (size, scale, space, visible)
    for surface in mounted {
      surface.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
    }
    invalidate()
  }

  private func invalidate() {
    isDirty = true
    place.flushLater()
  }

  // MARK: - 高さ

  /// 面の区画の高さ（縦の並びの全体の高さ。閉じた面は 0）。
  func height(of surface: MetalTextSurface) -> Double {
    guard !surface.isClosed else { return 0 }
    return surface.rows.totalHeight(lineCount: surface.currentContent?.text.lineCount ?? 1)
  }

  /// 今の区画の上端と高さ（区画の列・倍率・載っている面の縦の並びと行の数が変わらない間は、覚えたものを使う）。
  var geometry: StackGeometry {
    var key = [sectionsRevision]
    key.reserveCapacity(1 + mounted.count * 2)
    for surface in mounted {
      key.append(surface.isClosed ? -1 : surface.rows.version)
      key.append(surface.currentContent?.text.lineCount ?? 1)
    }
    if let cachedGeometry, cachedGeometry.key == key { return cachedGeometry.geometry }
    let geometry = StackGeometry(
      heights: sections.lazy.map { section in
        switch section.body {
        case .surface(let surface): self.height(of: surface)
        case .space(let height): height
        }
      }, scale: Double(scale))
    cachedGeometry = (key, geometry)
    return geometry
  }

  /// 範囲の値——縦の端は、最後の区画が面ならその最後の項目の上端が見えている上端に来る位置（末尾の余白）、それ以外なら
  /// 並びの下端が見えている下端に来る位置。
  func limits() -> LimitsUpdate {
    let geometry = geometry
    let height = Double(size.height)
    var lastTop = geometry.total - height
    if let last = sections.last, case .surface(let surface) = last.body, !surface.isClosed {
      let lineCount = surface.currentContent?.text.lineCount ?? 1
      lastTop = geometry.tops[sections.count - 1] + surface.rows.lastTop(lineCount: lineCount)
    }
    let lineHeight = mounted.first.map { Double($0.config.lineHeight) } ?? 1
    let cell = mounted.first.map { Double($0.config.cell) } ?? 7
    return LimitsUpdate(
      lastTop: lastTop, lineHeight: lineHeight,
      viewport: SIMD2(Double(size.width), height), cell: cell,
      wraps: mounted.allSatisfy { $0.rows.wrapping != nil })
  }

  /// 区画の上端（面が載っていなければ nil）。
  func top(of surface: MetalTextSurface) -> Double? {
    indexBySurface[ObjectIdentifier(surface)].map { geometry.tops[$0] }
  }

  /// 出した——出した区画の列と範囲を覚え、置いた位置を手放し、置き場の材料へ書く区画の列と大きさを返す（変わって
  /// いなければ nil）。
  func didFlush(limits: LimitsUpdate) -> (@Sendable (inout PlaceMaterial) -> Void)? {
    if committed?.revision != sectionsRevision || committed?.geometry.tops != geometry.tops {
      committed = CommittedSections(
        revision: sectionsRevision, ids: sections.map(\.id),
        surfaces: sections.map { $0.surface.map(ObjectIdentifier.init) }, geometry: geometry)
    }
    committedLimits = limits
    pendingPosition = nil
    guard isDirty else { return nil }
    isDirty = false
    let list = sections.map { section -> PlaceSection in
      switch section.body {
      case .surface(let surface): .surface(surface.id)
      case .space(let height): .space(height)
      }
    }
    let (size, scale, space, visible) = (size, scale, space, visible)
    return { material in
      material.sections = list
      material.size = size
      material.scale = scale
      material.space = space
      material.visible = visible
    }
  }
}

extension MetalSurfaceStack.Section {
  var surface: MetalTextSurface? {
    if case .surface(let surface) = body { return surface }
    return nil
  }
}
