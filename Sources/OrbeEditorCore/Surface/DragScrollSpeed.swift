import CoreGraphics

public enum DragScrollSpeed {
  public static func speed(outside: CGFloat, visible: CGFloat) -> CGFloat {
    outside <= 1.5
      ? max(30, visible * (1 + outside))
      : outside <= 3 ? max(60, visible * (2 + outside)) : max(200, visible * (7 + outside))
  }
}
