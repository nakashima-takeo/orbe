import AppKit
import OrbeEditorCore
import simd

/// 並びのつまみ——縦は右端に縦のスクロールバーの幅で、横は下端に横のスクロールバーの高さで（右端の縦のつまみの列を除いた
/// 幅を動く）、並びの見えている大きさに対する比例で置く。横は、横に送る面（折り返さない面）の行が並びの幅を超えるときだけ
/// 出る。
enum StackThumb {
  enum Axis: CaseIterable {
    case vertical, horizontal

    /// この向きのつまみを引いている操作の状態。
    var drag: OverviewInput.Drag {
      switch self {
      case .vertical: .vertical
      case .horizontal: .horizontal
      }
    }

    /// 点のこの向きの座標。
    func coordinate(of point: CGPoint) -> CGFloat {
      switch self {
      case .vertical: point.y
      case .horizontal: point.x
      }
    }
  }

  /// 大きさ `size` の並びの、向き `axis` のつまみ（その向きにスクロールできなければ nil）。`thickness` は縦のつまみの幅と
  /// 横のつまみの高さ、`position` は並びの位置、`maximum` は位置の上限。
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
