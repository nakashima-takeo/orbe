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
  /// 載っている面（区画の順）。
  private(set) var mounted: [MetalTextSurface] = []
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
    for surface in mounted where !kept.contains(ObjectIdentifier(surface)) {
      surface.move(to: nil)
    }
    sections = next
    mounted = surfaces
    for surface in surfaces where !before.contains(ObjectIdentifier(surface)) {
      surface.move(to: place)
      surface.viewStateDidChange(size: size, scale: scale, space: space, visible: visible)
    }
    invalidate()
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

  /// 今の区画の上端と高さ。
  var geometry: StackGeometry {
    StackGeometry(
      heights: sections.lazy.map { section in
        switch section.body {
        case .surface(let surface): self.height(of: surface)
        case .space(let height): height
        }
      }, scale: Double(scale))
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
    sections.firstIndex { $0.surface === surface }.map { geometry.tops[$0] }
  }

  /// 載っている面 `surface` から見た今の位置と範囲——縦の位置は並びの位置から区画の上端を引いたもの（面の範囲に収めない。
  /// 面が見えている範囲より下に在れば負）、横の位置は並びの横の位置（折り返す面は 0）、範囲は面自身の範囲（見えている大きさは
  /// 並びの view の大きさ）。
  func scrollState(of surface: MetalTextSurface, at t: Double) -> (
    position: SIMD2<Double>, limits: ScrollPhysics.Limits
  ) {
    let shown = place.scroll.peek(at: t, shift: 0, limits: nil, place: nil).position
    var limits = ScrollPhysics.Limits()
    (surface.pending.limits ?? surface.stackedLimits)?.apply(to: &limits)
    let top = top(of: surface) ?? 0
    return (SIMD2(limits.wraps ? 0 : shown.x, shown.y - top), limits)
  }

  /// 置き場の材料へ書く区画の列と大きさ（変わっていなければ nil）。
  func takeMaterialWrite() -> (@Sendable (inout PlaceMaterial) -> Void)? {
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
