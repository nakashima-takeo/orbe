import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func codeScene() throws -> EditorCodeFixtures.Scene {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では文書を開けない")
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    return try EditorCodeFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
  }

  func hostedFlow(
    _ name: String, _ view: NSView, size: NSSize = NSSize(width: 1200, height: 480),
    steps: [(label: String, action: () -> Void)]
  ) throws {
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = view
    defer { window.contentView = nil }
    let dir = previewDir("flows")
    for (index, step) in steps.enumerated() {
      step.action()
      view.layoutSubtreeIfNeeded()
      let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: rep)
      let url = dir.appendingPathComponent(
        String(format: "%@_%02d_%@.png", name, index, step.label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  func testEditorMinimapWidth() throws {
    let (scene, _) = try longScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    let resize = { (width: CGFloat) in
      pane.window?.setContentSize(NSSize(width: width, height: 480))
    }
    try hostedFlow(
      "editor_minimap_width", scene.pane,
      steps: settled(
        pane,
        [
          ("w1200", {}),
          ("w1080", { resize(1080) }),
          ("w1081", { resize(1081) }),
        ]))
  }

  func settleFades(_ pane: EditorPaneView) {
    settleFades(pane.document?.surface as? MetalTextSurface)
  }

  func settleFades(_ surface: MetalTextSurface?) {
    _ = surface?.snapshot()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
  }

  func longScene() throws -> (EditorCodeFixtures.Scene, EditorDocument) {
    let scene = try codeScene()
    let long = try scene.group.editor.open(
      scene.directory.appendingPathComponent("Long.swift"), as: .pinned)
    pumpMain(
      until: { scene.isReady && long.baseline != nil && long.waitUntilCaughtUp(timeout: 0) },
      "index 版が届き、裏の仕事が追いつく")
    return (scene, long)
  }

  func settled(_ pane: EditorPaneView, _ steps: [(label: String, action: () -> Void)])
    -> [(label: String, action: () -> Void)]
  {
    steps.map { step in
      (
        step.label,
        {
          step.action()
          self.catchUp(pane)
          self.settleFades(pane)
        }
      )
    }
  }

  func testEditorOverview() throws {
    let (scene, long) = try longScene()
    defer { scene.cleanup() }
    let surface = try engine(long)
    let view = surface.placeView
    let pointer = surface.placed.view.overview
    let layout = { surface.surfaceLayout }
    func sliderMid() -> NSPoint {
      let placement = surface.placementBox.read()!
      return NSPoint(
        x: layout().minimap.midX, y: placement.sliderTop + placement.sliderHeight / 2)
    }
    var grab = NSPoint.zero
    let bar = { (y: CGFloat) in NSPoint(x: layout().verticalScrollbar.minX + 7, y: y) }
    try hostedFlow(
      "editor_overview", scene.pane,
      steps: settled(
        scene.pane,
        [
          ("open", { _ = surface.snapshot() }),
          (
            "minimap_hover",
            { surface.inputScope { pointer.pointerMoved(to: sliderMid(), inside: true) } }
          ),
          (
            "slider_drag",
            {
              grab = sliderMid()
              view.mouseDown(with: view.mouseEvent(.leftMouseDown, at: grab))
              view.mouseDragged(with: view.mouseEvent(.leftMouseDragged, at: grab.offset(dy: 60)))
            }
          ),
          (
            "minimap_click",
            {
              view.mouseUp(with: view.mouseEvent(.leftMouseUp, at: grab.offset(dy: 60)))
              let at = NSPoint(x: layout().minimap.minX + 30, y: 30)
              view.mouseDown(with: view.mouseEvent(.leftMouseDown, at: at))
              view.mouseUp(with: view.mouseEvent(.leftMouseUp, at: at))
              let body = NSPoint(x: layout().text.midX, y: 30)
              surface.inputScope { pointer.pointerMoved(to: body, inside: true) }
            }
          ),
          (
            "scrollbar_track",
            {
              surface.inputScope { pointer.pointerMoved(to: bar(300), inside: true) }
              view.mouseDown(with: view.mouseEvent(.leftMouseDown, at: bar(300)))
            }
          ),
          (
            "scrollbar_drag",
            {
              view.mouseDragged(with: view.mouseEvent(.leftMouseDragged, at: bar(360)))
              view.mouseUp(with: view.mouseEvent(.leftMouseUp, at: bar(360)))
            }
          ),
          ("scroll_end", { surface.scroll(toFirstLine: CGFloat(long.text.lineCount - 1)) }),
        ]))
  }

  func testEditorFind() throws {
    let (scene, _) = try longScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    try hostedFlow(
      "editor_find", scene.pane,
      steps: settled(
        pane,
        [
          ("open", {}),
          ("cmd_f", { pane.showSearch() }),
          (
            "typed",
            {
              pane.findField.model?.needle = "starts"
              pane.search.setNeedle("starts")
            }
          ),
          ("enter", { pane.search.next() }),
          ("esc", { pane.closeSearch() }),
        ]))
  }

  func testEditorOccurrences() throws {
    let (scene, long) = try longScene()
    defer { scene.cleanup() }
    let pane = scene.pane
    pane.occurrences.wordDelay.schedule = { _, fire in fire() }
    let text = bodyText(long) as NSString
    let word = text.range(of: "offset")
    let field = text.range(of: ": Int")
    try hostedFlow(
      "editor_occurrences", scene.pane,
      steps: settled(
        pane,
        [
          (
            "caret_on_word",
            {
              pane.occurrences.focusDidChange(surfaceFocused: true, insideFace: true)
              long.surface.selectedRange = NSRange(location: word.location + 2, length: 0)
            }
          ),
          (
            "selection",
            {
              long.surface.selectedRange = field
            }
          ),
          (
            "multi_line_selection",
            {
              let rope = long.text
              let start = rope.lineStart(5) + 6
              long.surface.selectedRange = NSRange(
                location: start, length: rope.lineStart(20) + 10 - start)
            }
          ),
        ]))
  }
}

extension NSPoint {
  fileprivate func offset(dx: CGFloat = 0, dy: CGFloat = 0) -> NSPoint {
    NSPoint(x: x + dx, y: y + dy)
  }
}
