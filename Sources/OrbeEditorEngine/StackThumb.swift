import AppKit
import OrbeEditorCore
import simd

enum StackThumb {
  enum Axis: CaseIterable {
    case vertical, horizontal

    var drag: OverviewInput.Drag {
      switch self {
      case .vertical: .vertical
      case .horizontal: .horizontal
      }
    }

    func coordinate(of point: CGPoint) -> CGFloat {
      switch self {
      case .vertical: point.y
      case .horizontal: point.x
      }
    }
  }

  static func make(
    _ axis: Axis, size: CGSize, thickness: (vertical: CGFloat, horizontal: CGFloat),
    position: SIMD2<Double>, maximum: SIMD2<Double>
  ) -> (geometry: ScrollbarGeometry, rect: CGRect)? {
    let (visible, track, limit, at, across) =
      switch axis {
      case .vertical:
        (size.height, size.height, maximum.y, position.y, thickness.vertical)
      case .horizontal:
        (size.width, size.width - thickness.vertical, maximum.x, position.x, thickness.horizontal)
      }
    guard limit > 0, visible > 0, track > 0, across > 0 else { return nil }
    let geometry = ScrollbarGeometry(
      visible: visible, total: CGFloat(limit) + visible,
      position: CGFloat(min(max(0, at), limit)), trackLength: track)
    guard geometry.isNeeded else { return nil }
    let rect =
      switch axis {
      case .vertical:
        CGRect(
          x: size.width - across, y: geometry.sliderPosition, width: across,
          height: geometry.sliderLength)
      case .horizontal:
        CGRect(
          x: geometry.sliderPosition, y: size.height - across, width: geometry.sliderLength,
          height: across)
      }
    return (geometry, rect)
  }
}
