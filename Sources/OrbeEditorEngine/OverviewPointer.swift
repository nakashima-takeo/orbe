import AppKit
import OrbeEditorCore

@MainActor
final class OverviewPointer {
  weak var place: SurfacePlace?

  var surface: MetalTextSurface? { place?.overviewSurface }

  enum Area {
    case minimap, vertical, horizontal
  }

  private enum Drag {
    case minimap(startY: CGFloat, placement: MinimapLayout)
    case vertical(start: CGFloat, geometry: ScrollbarGeometry)
    case horizontal(start: CGFloat, geometry: ScrollbarGeometry)
  }

  private var drag: Drag?
  private var input = OverviewInput()

  func area(at point: CGPoint) -> Area? {
    surface?.overviewArea(at: point)
  }

  func mouseDown(at point: CGPoint) -> Bool {
    guard let surface, let area = area(at: point) else { return false }
    place?.stack.stopGlide()
    let layout = surface.surfaceLayout
    switch area {
    case .minimap:
      guard let placement = surface.placementBox.read() else { return true }
      let y = point.y - layout.minimap.minY
      if placement.sliderContains(y: y) {
        drag = .minimap(startY: y, placement: placement)
      } else {
        surface.scroll(
          toFirstLine: CGFloat(placement.line(atY: y)) - surface.viewportLines.visible / 2)
      }
    case .vertical:
      var geometry = verticalGeometry(layout)
      guard geometry.isNeeded else { return true }
      let y = point.y - layout.verticalScrollbar.minY
      if !geometry.sliderContains(y) {
        surface.scroll(toFirstLine: geometry.position(centeringSliderAt: y))
        geometry = verticalGeometry(layout)
      }
      drag = .vertical(start: y, geometry: geometry)
    case .horizontal:
      var geometry = horizontalGeometry(layout)
      guard geometry.isNeeded else { return true }
      let x = point.x - layout.horizontalScrollbar.minX
      if !geometry.sliderContains(x) {
        surface.scroll(toX: geometry.position(centeringSliderAt: x))
        geometry = horizontalGeometry(layout)
      }
      drag = .horizontal(start: x, geometry: geometry)
    }
    update(point: point)
    return true
  }

  func mouseDragged(to point: CGPoint) -> Bool {
    guard let surface, let drag else { return false }
    let layout = surface.surfaceLayout
    switch drag {
    case .minimap(let start, let placement):
      let y = point.y - layout.minimap.minY
      surface.scroll(toFirstLine: placement.firstLine(afterDragging: y - start))
    case .vertical(let start, let geometry):
      let y = point.y - layout.verticalScrollbar.minY
      surface.scroll(toFirstLine: geometry.position(afterDragging: y - start))
    case .horizontal(let start, let geometry):
      let x = point.x - layout.horizontalScrollbar.minX
      surface.scroll(toX: geometry.position(afterDragging: x - start))
    }
    update(point: point)
    return true
  }

  func mouseUp(at point: CGPoint) -> Bool {
    guard drag != nil else { return false }
    drag = nil
    update(point: point)
    return true
  }

  func pointerMoved(to point: CGPoint, inside: Bool) {
    input.hovering = inside
    update(point: inside ? point : nil)
  }

  func cancel() {
    drag = nil
    input.hovering = false
    update(point: nil)
  }

  private func update(point: CGPoint?) {
    input.pointer = point.flatMap { area(at: $0) != nil ? $0 : nil }
    input.drag =
      switch drag {
      case .minimap: .minimap
      case .vertical: .vertical
      case .horizontal: .horizontal
      case nil: nil
      }
    write()
  }

  private var written: OverviewInput?
  private weak var writtenSurface: MetalTextSurface?

  private func write() {
    guard let surface else { return }
    if writtenSurface !== surface {
      written = nil
      writtenSurface = surface
    }
    guard input != written else { return }
    written = input
    let input = input
    surface.write { $0.overview = input }
  }

  private func verticalGeometry(_ layout: SurfaceLayout) -> ScrollbarGeometry {
    guard let surface else {
      return ScrollbarGeometry(visible: 0, total: 0, position: 0, trackLength: 0)
    }
    let lines = surface.viewportLines
    return ScrollbarGeometry(
      contentLines: surface.contentLines, firstLine: lines.first, visibleLines: lines.visible,
      height: layout.verticalScrollbar.height)
  }

  private func horizontalGeometry(_ layout: SurfaceLayout) -> ScrollbarGeometry {
    guard let surface else {
      return ScrollbarGeometry(visible: 0, total: 0, position: 0, trackLength: 0)
    }
    let (position, limits) = surface.scrollState()
    return ScrollbarGeometry(
      visible: limits.viewport.x, total: limits.viewport.x + limits.maximum.x,
      position: min(max(0, position.x), limits.maximum.x),
      trackLength: layout.horizontalScrollbar.width)
  }
}
