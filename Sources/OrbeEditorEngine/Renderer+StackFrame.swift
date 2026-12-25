import AppKit
import OrbeEditorCore

extension Renderer {
  struct StackedSurface {
    let slot: SurfaceSlot
    let material: FrameMaterial
    let top: Double
    let x: Double
    let clip: ClosedRange<Double>
  }

  struct StackedPicture {
    let index: Int
    let picture: ZoneMaterial
    let top: Double
    let clip: ClosedRange<Double>
  }

  struct StackedHeader {
    let index: Int
    let picture: ZoneMaterial?
    let y: Double
    let height: Double
    let bottom: Double
    let shadow: Bool
    let stuck: Bool
  }

  struct StackedPairOverlay {
    let material: FrameMaterial
    let config: SurfaceConfig
    let top: Double
    let clip: ClosedRange<Double>
    let pairWidth: Double
  }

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

  func assemble(
    _ place: PlaceSlot, frame: (PlaceMaterial) -> ScrollBox.Frame
  ) -> StackFrame {
    place.box.take { material in
      place.receive(&material)
      var assembled = StackFrame(
        material: material, scroll: frame(material), baselines: place.scroll.baselines)
      let geometry = stackGeometry(place, scale: Double(material.scale))
      let y = assembled.scroll.position.y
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

  func receive(_ place: PlaceSlot) -> PlaceMaterial {
    place.box.take { material in
      place.receive(&material)
      return material
    }
  }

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

  private static func contentHeight(_ slot: SurfaceSlot) -> Double {
    slot.material.read { $0.rows.totalHeight(lineCount: $0.content?.text.lineCount ?? 1) }
  }
}
