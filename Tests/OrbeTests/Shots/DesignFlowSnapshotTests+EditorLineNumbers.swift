import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorLineSelect() throws {
    let scene = try codeScene()
    defer { scene.cleanup() }
    let surface = try engine(scene.document)
    let view = surface.placeView
    let config = surface.config
    pumpMain(until: { scene.isReady }, "index 版が届く")
    func mouse(_ type: NSEvent.EventType, row: CGFloat, _ flags: NSEvent.ModifierFlags = [])
      -> NSEvent
    {
      let point = NSPoint(x: 20, y: config.topInset + (row - 0.5) * config.lineHeight)
      return NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: flags, timestamp: 0,
        windowNumber: view.window?.windowNumber ?? 0, context: nil, eventNumber: 0,
        clickCount: 1, pressure: 1)!
    }
    try hostedFlow(
      "editor_line_select", scene.pane,
      steps: [
        ("open", {}),
        (
          "click_line_3",
          {
            view.mouseDown(with: mouse(.leftMouseDown, row: 3))
            view.mouseUp(with: mouse(.leftMouseUp, row: 3))
          }
        ),
        (
          "drag_down_to_line_7",
          {
            view.mouseDown(with: mouse(.leftMouseDown, row: 3))
            view.mouseDragged(with: mouse(.leftMouseDragged, row: 7))
            view.mouseUp(with: mouse(.leftMouseUp, row: 7))
          }
        ),
        (
          "drag_up_to_line_2",
          {
            view.mouseDown(with: mouse(.leftMouseDown, row: 6))
            view.mouseDragged(with: mouse(.leftMouseDragged, row: 2))
            view.mouseUp(with: mouse(.leftMouseUp, row: 2))
          }
        ),
        (
          "shift_click_line_11",
          {
            view.mouseDown(with: mouse(.leftMouseDown, row: 11, .shift))
            view.mouseUp(with: mouse(.leftMouseUp, row: 11, .shift))
          }
        ),
      ])
  }
}
