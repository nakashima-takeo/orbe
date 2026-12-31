import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

@MainActor
final class RenderedStage {
  let faces: GroupFaces
  let window: OrbeWindowFake
  let directory: URL
  var pane: EditorPaneView { faces.view.editor }
  private let overlay = NSImageView()

  init(size: NSSize) throws {
    directory = TestScratch.caseDir.appendingPathComponent("rendered", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let source = URL(fileURLWithPath: #filePath)
    let root = source.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    try Self.guide.write(
      to: directory.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
    try Self.picture().write(to: directory.appendingPathComponent("layers.png"))
    let queriesRoot = Bundle(for: DesignFlowSnapshotTests.self).bundleURL
      .deletingLastPathComponent()
    let view = try XCTUnwrap(RenderedView(root: root.appendingPathComponent("app")))
    faces = GroupFaces(
      group: TabGroup(key: directory.path),
      editorSurfaces: EditorSurfaces(
        queriesRoot: queriesRoot, language: { .ja }, rendered: view))
    window = OrbeWindowFake(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isKey = true
    pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    pane.sidebar.setOpen(false)
    faces.view.frame = NSRect(origin: .zero, size: size)
    window.contentView = faces.view
    faces.view.show(.editor, animated: false)
    faces.editor.selectScreen(.files)
    try faces.editor.open(directory.appendingPathComponent("guide.md"), as: .pinned)
    overlay.imageScaling = .scaleAxesIndependently
    settle()
  }

  func tearDown() {
    pane.teardownLinkHover()
    window.contentView = nil
  }

  @discardableResult
  func open(_ name: String, _ text: String) throws -> EditorDocument {
    let file = directory.appendingPathComponent(name)
    try text.write(to: file, atomically: true, encoding: .utf8)
    return try faces.editor.open(file, as: .pinned)
  }

  func resize(to size: NSSize) {
    window.setContentSize(size)
    faces.view.frame = NSRect(origin: .zero, size: size)
  }

  func hover(_ selector: String) throws {
    try run(
      """
      const element = document.querySelector("\(selector)");
      const box = element.getBoundingClientRect();
      element.dispatchEvent(new MouseEvent("mouseover", {
        bubbles: true, clientX: box.left + 4, clientY: box.top + 4,
      }));
      """)
    pumpMain(until: { self.pane.linkHover?.model.display != nil }, "行き先のプレビュー")
  }

  func settle() {
    pane.layoutSubtreeIfNeeded()
    if let rendered = pane.rendered {
      pumpMain(until: { rendered.isShown && rendered.view.responder.alphaValue == 1 }, "整形表示")
    } else {
      _ = pane.document?.waitUntilCaughtUp()
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    pane.layoutSubtreeIfNeeded()
  }

  @discardableResult
  func run(_ script: String) throws -> Any? {
    let web = try XCTUnwrap(pane.rendered?.view.responder as? WKWebView)
    var result: Result<Any, any Error>?
    web.callAsyncJavaScript(script, arguments: [:], in: nil, in: RenderedPage.world) {
      result = $0
    }
    pumpMain(until: { result != nil }, script)
    return try result?.get()
  }

  func capture(_ flow: String, _ index: Int, _ label: String, dir: URL) throws {
    for dark in [true, false] {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = appearance
      faces.view.appearance = appearance
      settle()
      try placeOverlay()
      let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
      pane.cacheDisplay(in: pane.bounds, to: rep)
      overlay.removeFromSuperview()
      let file = dir.appendingPathComponent(
        String(format: "%@_%02d_%@%@.png", flow, index, label, dark ? "" : "_light"))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
      print("[flow] wrote \(file.path)")
    }
  }

  private func placeOverlay() throws {
    guard let view = pane.rendered?.view, let web = view.responder as? WKWebView else { return }
    for _ in 0..<2 {
      var image: NSImage?
      web.takeSnapshot(with: nil) { found, _ in image = found }
      pumpMain(until: { image != nil }, "WebKit のスナップショット")
      overlay.image = image
    }
    overlay.frame = view.bounds
    view.addSubview(overlay)
  }

  private static func picture() throws -> Data {
    let size = NSSize(width: 480, height: 140)
    let image = NSImage(size: size, flipped: false) { rect in
      NSColor(srgbRed: 0.42, green: 0.32, blue: 0.82, alpha: 1).setFill()
      NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
      NSColor(white: 1, alpha: 0.85).setFill()
      for index in 0..<4 {
        NSBezierPath(
          roundedRect: NSRect(x: 24 + index * 112, y: 30, width: 96, height: 80), xRadius: 8,
          yRadius: 8
        ).fill()
      }
      return true
    }
    let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
  }
}
