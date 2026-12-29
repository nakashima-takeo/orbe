import AppKit

public final class PointerWindow: NSWindow {
  public var pointer = NSPoint.zero
  public var answersAsKey = false

  override public var mouseLocationOutsideOfEventStream: NSPoint { pointer }
  override public var isKeyWindow: Bool { answersAsKey || super.isKeyWindow }
}
