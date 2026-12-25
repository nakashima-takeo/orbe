import AppKit
import OrbeEditorCore

enum StackHit {
  case surface(MetalTextSurface)
  case header(Int, CGPoint)
  case picture(Int, CGPoint)
  case pairFold(MetalTextSurface, Int)
  case pairGutterButton(MetalTextSurface, Int)
  case pairRowBand
  case divider
  case thumb(StackThumb.Axis)
  case none

  var surface: MetalTextSurface? {
    if case .surface(let surface) = self { return surface }
    return nil
  }
}

struct StackButton: Equatable {
  let zone: SurfaceZone
  let id: AnyHashable

  static func == (lhs: StackButton, rhs: StackButton) -> Bool {
    lhs.zone === rhs.zone && lhs.id == rhs.id
  }
}

struct StackButtonPress {
  let zone: ObjectIdentifier
  let id: AnyHashable
  let down: CGPoint
  let text: (AnyHashable, Int)?
}

enum StackPress {
  case button(StackButtonPress)
  case text
  case pairFold(MetalTextSurface, Int, Range<Int>)
  case pairGutterButton(MetalTextSurface, Int, rowsVersion: Int)
  case divider(grab: CGFloat)
  case thumb(StackThumb.Axis, ScrollbarGeometry, from: CGFloat)
  case idle

  var thumbAxis: StackThumb.Axis? {
    if case .thumb(let axis, _, _) = self { return axis }
    return nil
  }

  var isDivider: Bool {
    if case .divider = self { return true }
    return false
  }
}
