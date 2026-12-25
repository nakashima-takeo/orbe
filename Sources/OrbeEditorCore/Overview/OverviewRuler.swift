import Foundation

public struct OverviewRuler: Equatable, Sendable {
  public static let minimumMarkHeight: CGFloat = 6
  public static let caretHeight: CGFloat = 2
  public static let approximateFindMatchCount = 1000

  public enum Lane: Sendable {
    case left
    case center
    case full
  }

  public struct Span: Equatable, Sendable {
    public let y1: Int
    public let y2: Int

    public init(y1: Int, y2: Int) {
      self.y1 = y1
      self.y2 = y2
    }
  }

  public let canvasHeight: Int
  public let scrollLines: CGFloat
  public let scale: CGFloat

  public init(contentLines: CGFloat, visibleLines: CGFloat, height: CGFloat, scale: CGFloat) {
    canvasHeight = Int(max(0, height * scale))
    scrollLines = max(1, contentLines) + max(0, visibleLines - 1)
    self.scale = scale
  }

  public static func lane(_ lane: Lane, width: CGFloat, scale: CGFloat) -> (x: Int, width: Int) {
    let remaining = Int(width * scale) - 1
    let side = remaining / 3
    let center = remaining - side * 2
    switch lane {
    case .left: return (1, side)
    case .center: return (1 + side, center)
    case .full: return (1, remaining)
    }
  }

  public func spans(_ ranges: [Range<CGFloat>]) -> [Span] {
    guard canvasHeight > 0 else { return [] }
    let minimum = Int(Self.minimumMarkHeight * scale)
    let half = minimum / 2
    var result: [Span] = []
    for range in ranges {
      var y1 = y(at: range.lowerBound)
      var y2 = y(at: range.upperBound)
      if y2 - y1 < minimum {
        var center = (y1 + y2) / 2
        if center < half {
          center = half
        } else if center + half > canvasHeight {
          center = canvasHeight - half
        }
        y1 = center - half
        y2 = center + half
      }
      if let last = result.last, y1 <= last.y2 + 1 {
        result[result.count - 1] = Span(y1: last.y1, y2: max(last.y2, y2))
      } else {
        result.append(Span(y1: y1, y2: y2))
      }
    }
    return result
  }

  public func carets(at tops: some Sequence<CGFloat>) -> [Span] {
    var result: [Span] = []
    for top in tops {
      let span = caret(at: top)
      if let last = result.last, span.y1 <= last.y2 + 1 {
        result[result.count - 1] = Span(y1: last.y1, y2: max(last.y2, span.y2))
      } else {
        result.append(span)
      }
    }
    return result
  }

  public func caret(at top: CGFloat) -> Span {
    let height = Int(Self.caretHeight * scale)
    let half = height / 2
    var center = y(at: top)
    if center < half {
      center = half
    } else if center + half > canvasHeight {
      center = canvasHeight - half
    }
    return Span(y1: center - half, y2: center - half + height)
  }

  private func y(at position: CGFloat) -> Int {
    Int(floor(position * CGFloat(canvasHeight) / scrollLines))
  }

  public static func approximate(_ rows: [ClosedRange<Int>], lineCount: Int, height: CGFloat)
    -> [ClosedRange<Int>]
  {
    guard var current = rows.first else { return [] }
    let perLine = height / CGFloat(max(1, lineCount))
    let delta = perLine > 0 ? max(2, Int(ceil(3 / perLine))) : 2
    var result: [ClosedRange<Int>] = []
    for row in rows.dropFirst() {
      if current.upperBound + delta >= row.lowerBound {
        current = current.lowerBound...max(current.upperBound, row.upperBound)
      } else {
        result.append(current)
        current = row
      }
    }
    result.append(current)
    return result
  }
}
