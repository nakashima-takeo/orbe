public struct ScrollbarVisibility: Equatable, Sendable {
  public enum Display: Equatable, Sendable {
    case hidden
    case shown(until: Double?)

    public var isShown: Bool {
      if case .shown = self { true } else { false }
    }

    public var hidesAt: Double? {
      if case .shown(let deadline) = self { deadline } else { nil }
    }
  }

  public private(set) var hovering = false
  public private(set) var dragging = false
  private var lastChange = -Double.infinity
  private var lastRelease = -Double.infinity

  public init() {}

  public mutating func hover(_ hovering: Bool, at time: Double) {
    if self.hovering && !hovering { lastRelease = time }
    self.hovering = hovering
  }

  public mutating func drag(_ dragging: Bool, at time: Double) {
    if self.dragging && !dragging { lastRelease = time }
    self.dragging = dragging
  }

  public mutating func noteChange(at time: Double) {
    lastChange = time
  }

  public func display(at time: Double, hideDelay: Double) -> Display {
    if hovering || dragging { return .shown(until: nil) }
    let deadline = lastChange + hideDelay
    if lastChange > lastRelease && time < deadline { return .shown(until: deadline) }
    return .hidden
  }
}
