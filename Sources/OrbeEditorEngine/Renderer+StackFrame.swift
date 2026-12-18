import AppKit
import OrbeEditorCore

/// 面の並びの 1 コマの元——置き場の鍵の中で、置き場の材料と区画の列の変化・このコマの位置・面を持つ区画の面の高さを読み、
/// 見えている区画の面の材料を引き取って、面・絵だけの区画・境の線・見出し・つまみを、view の座標に置く。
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

  /// 並びの 1 コマに描く絵だけの区画の絵——区画の番号・材料・上端と切り取る縦の範囲（view の pt）。
  struct StackedPicture {
    let index: Int
    let picture: ZoneMaterial
    let top: Double
    let clip: ClosedRange<Double>
  }

  /// 並びの 1 コマに描く見出し——区画の番号・絵の材料（まだ問うていなければ nil）・描く上端（view の pt）・高さ・区画の
  /// 下端（view の pt。並びの下端までに切る）・影を出すか・上端に留まっているか。
  struct StackedHeader {
    let index: Int
    let picture: ZoneMaterial?
    let y: Double
    let height: Double
    let bottom: Double
    let shadow: Bool
    let stuck: Bool
  }

  /// 並列区画（`.pair`）の跨ぎ帯・中央操作ガターを描くための元——左面の材料・書体設定（行高など）・区画の上端
  /// （pt）・区画の中身の切り取り縦範囲（view の pt）・左右の面と境の線を合わせた幅（pt）。
  struct StackedPairOverlay {
    let material: FrameMaterial
    let config: SurfaceConfig
    let top: Double
    let clip: ClosedRange<Double>
    let pairWidth: Double
  }

  /// 置き場の鍵の中で組んだ 1 コマの元——置き場の材料・位置・横の範囲の基準を取り直した測定の回数・面・絵だけの区画・境の線
  /// （縦の範囲）・並列区画の跨ぎ帯と中央操作ガター・見出し（留まっていないもの → 留まっているもの）・縦横のつまみ。
  struct StackFrame {
    let material: PlaceMaterial
    var scroll: ScrollBox.Frame
    let baselines: Int
    var surfaces: [StackedSurface] = []
    var pictures: [StackedPicture] = []
    var dividers: [Range<Double>] = []
    var pairOverlays: [StackedPairOverlay] = []
    var headers: [StackedHeader] = []
    var thumbs: [(axis: StackThumb.Axis, rect: CGRect)] = []

    init(material: PlaceMaterial, scroll: ScrollBox.Frame, baselines: Int) {
      self.material = material
      self.scroll = scroll
      self.baselines = baselines
    }
  }

  /// 置き場の鍵の中で、区画の列の変化を引き取り、コマの元を組む。`frame` はこのコマの位置を読む（材料の版と対の位置）。
  func assemble(
    _ place: PlaceSlot, frame: (PlaceMaterial) -> ScrollBox.Frame
  ) -> StackFrame {
    place.box.take { material in
      place.receive(&material)
      var assembled = StackFrame(
        material: material, scroll: frame(material), baselines: place.scroll.baselines)
      let geometry = stackGeometry(place, scale: Double(material.scale))
      let y = assembled.scroll.position.y
      // 文書の形の区画は、端を越えて引いている間も見えているものとして描く。
      let shown =
        material.overview == .document
        ? 0..<geometry.count : geometry.sections(from: y, to: y + Double(material.size.height))
      for index in shown {
        add(index, geometry, place, to: &assembled)
      }
      assembled.headers.sort { !$0.stuck && $1.stuck }
      assembled.thumbs = Self.thumbs(assembled)
      return assembled
    }
  }

  /// コマの位置と範囲での縦横のつまみ（→ `StackThumb`。文書の形では無い）。
  static func thumbs(_ frame: StackFrame) -> [(axis: StackThumb.Axis, rect: CGRect)] {
    guard frame.material.overview == .thumbs, let palette = frame.material.palette else {
      return []
    }
    return StackThumb.Axis.allCases.compactMap { axis in
      StackThumb.make(
        axis, size: frame.material.size, thickness: palette.thumbThickness,
        position: frame.scroll.position, maximum: frame.scroll.limits.maximum
      ).map { (axis, $0.rect) }
    }
  }

  /// 置き場の材料を読み、区画の列の変化を引き取る（置き場の鍵の中で）。
  func receive(_ place: PlaceSlot) -> PlaceMaterial {
    place.box.take { material in
      place.receive(&material)
      return material
    }
  }

  /// 区画の上端と高さ——引き取った列の上端と高さに、面を持つ区画の今の高さ（帯の高さと面の縦の並びの高さ。左右の面は高い方）
  /// を当てる（面を持つ区画の数に比例し、区画の数に依らない）。列を丸ごと置き換えた後と倍率が変わった後は、全部を測る。
  private func stackGeometry(_ place: PlaceSlot, scale: Double) -> StackGeometry {
    let height = { (section: PlaceSection) in
      section.height { id in self.slot(id).map(Self.contentHeight) ?? 0 }
    }
    if var geometry = place.geometry.take(), geometry.scale == scale {
      for index in place.surfaceIndices {
        geometry.setHeight(height(place.sections[index]), of: index)
      }
      place.geometry = geometry
      return geometry
    }
    let geometry = StackGeometry(heights: place.sections.lazy.map(height), scale: scale)
    place.geometry = geometry
    return geometry
  }

  /// 見えている区画 `index` を、コマの元に足す。見出しと中身の置き方は main の当たりの判定と同じ式（→
  /// `StackGeometry.placement`）で出し、区画の中身は、中身を見せる上端から区画の下端（最後の区画は並びの下端）までに切り取る。
  /// 文書の形の面は切り取らず、view の全体に描く（俯瞰の列と上端の影は view の上端から描き、行を上端の余白で隠すのは面）。
  private func add(
    _ index: Int, _ geometry: StackGeometry, _ place: PlaceSlot, to frame: inout StackFrame
  ) {
    let material = frame.material
    let section = place.sections[index]
    let height = Double(material.size.height)
    let band = section.band
    let placed = geometry.placement(of: index, header: band, position: frame.scroll.position.y)
    let bottom = min(height, placed.bottom)
    if let shadow = section.header {
      frame.headers.append(
        StackedHeader(
          index: index, picture: material.headers[index], y: placed.headerTop, height: band,
          bottom: bottom, shadow: shadow == .always || placed.stuck, stuck: placed.stuck))
    }
    let clip =
      material.overview == .document ? 0...height : placed.bodyTop...max(placed.bodyTop, bottom)
    @discardableResult
    func mount(_ id: Int, _ x: Double) -> FrameMaterial? {
      guard let slot = slot(id) else { return nil }
      let taken = slot.material.take()
      slot.receive(taken)
      place.keystrokes += taken.keystrokes
      frame.surfaces.append(
        StackedSurface(slot: slot, material: taken, top: geometry.top(index), x: x, clip: clip))
      return taken
    }
    switch section.body {
    case .surface(let id):
      mount(id, 0)
    case .pair(let left, let right):
      let leftSlot = slot(left)
      let leftTaken = mount(left, 0)
      let rightTaken = mount(right, material.split.right)
      if clip.upperBound > clip.lowerBound {
        frame.dividers.append(clip.lowerBound..<clip.upperBound)
        if let leftSlot, let leftTaken, let rightTaken,
          material.dividerStyle == .gutter || leftTaken.rows.hasBands || leftTaken.rows.hasRowBands
        {
          let pairWidth = material.split.right + Double(rightTaken.size.width)
          frame.pairOverlays.append(
            StackedPairOverlay(
              material: leftTaken, config: leftSlot.config, top: geometry.top(index), clip: clip,
              pairWidth: pairWidth))
        }
      }
    case .picture:
      if let picture = material.pictures[index] {
        frame.pictures.append(
          StackedPicture(index: index, picture: picture, top: placed.top + band, clip: clip))
      }
    case .none, .space:
      break
    }
  }

  /// 面の区画の高さ（縦の並びの全体の高さ）。
  private static func contentHeight(_ slot: SurfaceSlot) -> Double {
    slot.material.read { $0.rows.totalHeight(lineCount: $0.content?.text.lineCount ?? 1) }
  }
}
