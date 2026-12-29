import AppKit

public class TextSurfaceInputView: NSView {
  private var offering = false
  private var commandArrived = false

  var composing: Bool { false }

  public func offerKeyEquivalentToInputMethod(_ event: NSEvent) -> Bool {
    guard composing, let context = inputContext else { return false }
    offering = true
    commandArrived = false
    defer { offering = false }
    _ = context.handleEvent(event)
    return !commandArrived
  }

  override public func doCommand(by selector: Selector) {
    guard !offering else {
      commandArrived = true
      return
    }
    super.doCommand(by: selector)
  }
}
