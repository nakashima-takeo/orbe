public enum TextReveal: Equatable, Sendable {
  case center
  case centerIfOutside
  case minimal

  public func firstLine(showing span: Range<Double>, first: Double, visible: Double) -> Double {
    let top = span.lowerBound
    let bottom = span.upperBound
    let centered = top + 0.5 - visible / 2
    func minimal(from first: Double) -> Double {
      if top < first || bottom - top > visible { return top }
      if bottom > first + visible { return bottom - visible }
      return first
    }
    switch self {
    case .center:
      return minimal(from: centered)
    case .centerIfOutside:
      return minimal(from: top < first || top >= first + visible ? centered : first)
    case .minimal:
      return minimal(from: first)
    }
  }
}
