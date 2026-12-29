import Foundation

public struct ScrollbarGeometry: Equatable, Sendable {
  public static let minimumSliderLength: CGFloat = 20

  public let position: CGFloat
  public let visible: CGFloat
  public let total: CGFloat
  public let isNeeded: Bool
  public let sliderLength: CGFloat
  public let sliderPosition: CGFloat
  private let ratio: CGFloat

  public init(visible: CGFloat, total: CGFloat, position: CGFloat, trackLength: CGFloat) {
    self.position = position
    self.visible = visible
    self.total = total
    isNeeded = total > visible && trackLength > 0
    guard isNeeded else {
      sliderLength = max(0, trackLength)
      sliderPosition = 0
      ratio = 0
      return
    }
    let length = max(Self.minimumSliderLength, floor(trackLength * visible / total)).rounded()
    sliderLength = length
    ratio = (trackLength - length) / (total - visible)
    sliderPosition = (position * ratio).rounded()
  }

  public init(contentLines: CGFloat, firstLine: CGFloat, visibleLines: CGFloat, height: CGFloat) {
    self.init(
      visible: visibleLines, total: max(1, contentLines) + max(0, visibleLines - 1),
      position: firstLine, trackLength: height)
  }

  public var maxPosition: CGFloat { max(0, total - visible) }

  public func sliderContains(_ coordinate: CGFloat) -> Bool {
    isNeeded && coordinate >= sliderPosition && coordinate < sliderPosition + sliderLength
  }

  public func position(afterDragging delta: CGFloat) -> CGFloat {
    clamp((sliderPosition + delta) / ratio)
  }

  public func position(centeringSliderAt coordinate: CGFloat) -> CGFloat {
    clamp((coordinate - sliderLength / 2) / ratio)
  }

  private func clamp(_ value: CGFloat) -> CGFloat {
    guard isNeeded, ratio > 0 else { return 0 }
    return min(max(0, value), maxPosition)
  }
}
