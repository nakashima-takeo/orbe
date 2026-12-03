import AppKit
import OrbeEditorCore

/// 面の並びの 1 コマの元——置き場の鍵の中で、置き場の材料・このコマの位置・載っている全部の面の高さを読み、見えている区画の
/// 面の材料を引き取って、面・絵だけの区画・境の線・見出し・つまみを、view の座標に置く。
extension Renderer {
  /// 並びの 1 コマに描く面 1 つ——面の描画スレッド側の持ち物（→ `SurfaceSlot`）・引き取った材料・区画の上端（pt）・
  /// 描く矩形の左端（pt）・切り取る縦の範囲（pt。view の座標）。面の中の縦の位置は、並びの位置から区画の上端を引いた
  /// もので、面は見出しの高さを上端の余白にして、その下から描く。
  struct StackedSurface {
    let slot: SurfaceSlot
    let material: FrameMaterial
    let top: Double
    let x: Double
    let clip: ClosedRange<Double>
  }

  /// 並びの 1 コマに描く絵だけの区画の絵——材料・上端と切り取る縦の範囲（view の pt）。
  struct StackedPicture {
    let picture: ZoneMaterial
    let top: Double
    let clip: ClosedRange<Double>
  }

  /// 並びの 1 コマに描く見出し——絵の材料（まだ問うていなければ nil）・描く上端（view の pt）・高さ・区画の下端（view の
  /// pt）・影を出すか・上端に留まっているか。
  struct StackedHeader {
    let picture: ZoneMaterial?
    let y: Double
    let height: Double
    let bottom: Double
    let shadow: Bool
    let stuck: Bool
  }

  /// 置き場の鍵の中で組んだ 1 コマの元——置き場の材料・位置・面・絵だけの区画・境の線（縦の範囲）・見出し（留まっていない
  /// もの → 留まっているもの）・つまみ。
  struct StackFrame {
    let material: PlaceMaterial
    let scroll: ScrollBox.Frame
    var surfaces: [StackedSurface] = []
    var pictures: [StackedPicture] = []
    var dividers: [Range<Double>] = []
    var headers: [StackedHeader] = []
    var thumb: CGRect?

    init(material: PlaceMaterial, scroll: ScrollBox.Frame) {
      self.material = material
      self.scroll = scroll
    }

    /// 境を強調するか——境を引いている間と、ポインタが境の当たり（つまみの外）に載っている間。当たりは、main の当たりの
    /// 判定（→ `MetalSurfaceStack.hit(at:)`）と同じく、境の線の縦の範囲で、線の中央から左右へ当たりの広がりまで。
    var dividerHighlighted: Bool {
      if material.dividerDragging { return true }
      guard let pointer = material.thumb.pointer, thumb?.contains(pointer) != true else {
        return false
      }
      let center = (material.split.left + material.split.right) / 2
      guard abs(Double(pointer.x) - center) <= material.dividerReach else { return false }
      return dividers.contains { $0.contains(Double(pointer.y)) }
    }
  }

  /// 置き場の鍵の中で、コマの元を組む。`frame` はこのコマの位置を読む（材料の版と対の位置）。
  func assemble(
    _ place: PlaceSlot, _ box: PlaceBox, frame: (PlaceMaterial) -> ScrollBox.Frame
  ) -> StackFrame {
    box.read { material in
      var assembled = StackFrame(material: material, scroll: frame(material))
      let geometry = stackGeometry(material)
      let y = assembled.scroll.position.y
      for index in geometry.sections(from: y, to: y + Double(material.size.height)) {
        add(index, geometry, place, to: &assembled)
      }
      assembled.headers.sort { !$0.stuck && $1.stuck }
      assembled.thumb = material.palette.flatMap { palette in
        StackThumb.make(
          size: material.size, width: CGFloat(palette.thumbWidth), position: y,
          maximum: assembled.scroll.limits.maximum.y)?.rect
      }
      return assembled
    }
  }

  /// 区画の上端——区画の高さ（見出しの高さと中身の高さの和。面は縦の並びの高さ、左右の面は高い方）を上から足して出す。
  private func stackGeometry(_ material: PlaceMaterial) -> StackGeometry {
    let height = { (id: Int) in self.slot(id).map(Self.contentHeight) ?? 0 }
    return StackGeometry(
      heights: material.sections.lazy.map { section in
        let body =
          switch section.body {
          case .none: 0.0
          case .picture(let height), .space(let height): height
          case .surface(let id): height(id)
          case .pair(let left, let right): max(height(left), height(right))
          }
        return (section.header?.height ?? 0) + body
      }, scale: Double(material.scale))
  }

  /// 見えている区画 `index` を、コマの元に足す。見出しは、区画の上端と見えている上端の大きい方に置き、区画の下端より下へは
  /// 出さない（次の区画の見出しに押し出される）。区画の中身は、区画の中身の上端と見出しの下端の大きい方から、区画の下端
  /// （最後の区画は並びの下端）までに切り取る。
  private func add(
    _ index: Int, _ geometry: StackGeometry, _ place: PlaceSlot, to frame: inout StackFrame
  ) {
    let material = frame.material
    let section = material.sections[index]
    let y = frame.scroll.position.y
    let height = Double(material.size.height)
    let top = geometry.tops[index] - y
    let bottom = index == material.sections.count - 1 ? height : geometry.tops[index + 1] - y
    let headerHeight = section.header?.height ?? 0
    let headerTop = min(max(top, 0), bottom - headerHeight)
    if let header = section.header {
      let stuck = headerTop > top
      frame.headers.append(
        StackedHeader(
          picture: material.headers[index], y: headerTop, height: header.height, bottom: bottom,
          shadow: header.shadow == .always || stuck, stuck: stuck))
    }
    let clipTop = max(0, top + headerHeight, headerTop + headerHeight)
    let clip = clipTop...max(clipTop, min(height, bottom))
    func mount(_ id: Int, _ x: Double) {
      guard let slot = slot(id) else { return }
      let taken = slot.material.take()
      slot.receive(taken)
      place.keystrokes += taken.keystrokes
      frame.surfaces.append(
        StackedSurface(slot: slot, material: taken, top: geometry.tops[index], x: x, clip: clip))
    }
    switch section.body {
    case .surface(let id):
      mount(id, 0)
    case .pair(let left, let right):
      mount(left, 0)
      mount(right, material.split.right)
      if clip.upperBound > clip.lowerBound {
        frame.dividers.append(clip.lowerBound..<clip.upperBound)
      }
    case .picture:
      if let picture = material.pictures[index] {
        frame.pictures.append(StackedPicture(picture: picture, top: top + headerHeight, clip: clip))
      }
    case .none, .space:
      break
    }
  }

  /// 面の区画の高さ（縦の並びの全体の高さ）。
  private static func contentHeight(_ slot: SurfaceSlot) -> Double {
    let material = slot.material.read()
    return material.rows.totalHeight(lineCount: material.content?.text.lineCount ?? 1)
  }
}
