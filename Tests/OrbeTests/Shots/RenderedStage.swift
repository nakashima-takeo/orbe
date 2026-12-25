import AppKit
import OrbeEditorCore
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 整形表示の flow の舞台。本物の殻のページと面で `guide.md` を開いた pane を、窓に出さずに撮る。
@MainActor
final class RenderedStage {
  let group: TabGroup
  let window: OrbeWindowFake
  let directory: URL
  var pane: EditorPaneView { group.view.editor }
  /// WebKit の面は窓に出していないと画面のキャプチャに載らないので、WebKit が作ったスナップショットを重ねてから撮る。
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
    group = TabGroup(
      key: directory.path,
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
    group.view.frame = NSRect(origin: .zero, size: size)
    window.contentView = group.view
    group.view.show(.editor, animated: false)
    group.editor.selectScreen(.files)
    try group.editor.open(directory.appendingPathComponent("guide.md"), as: .pinned)
    overlay.imageScaling = .scaleAxesIndependently
    settle()
  }

  func tearDown() {
    pane.teardownLinkHover()
    window.contentView = nil
  }

  /// 名前 `name`・本文 `text` のファイルを作って開く。
  @discardableResult
  func open(_ name: String, _ text: String) throws -> EditorDocument {
    let file = directory.appendingPathComponent(name)
    try text.write(to: file, atomically: true, encoding: .utf8)
    return try group.editor.open(file, as: .pinned)
  }

  func resize(to size: NSSize) {
    window.setContentSize(size)
    group.view.frame = NSRect(origin: .zero, size: size)
  }

  /// `selector` の要素にポインタを載せ、行き先のプレビューが出るまで待つ。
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

  /// 整形表示の中身が見えるまで（コード表示なら面が描き終えるまで）待つ。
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

  /// 整形表示の中の、Orbe のスクリプトの領域でスクリプトを走らせる。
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
      group.view.appearance = appearance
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
    // 見えていない窓では、直前の強調が 1 枚目に載らないことがある。1 枚目を撮ると描き直され、2 枚目には必ず載る。
    for _ in 0..<2 {
      var image: NSImage?
      web.takeSnapshot(with: nil) { found, _ in image = found }
      pumpMain(until: { image != nil }, "WebKit のスナップショット")
      overlay.image = image
    }
    overlay.frame = view.bounds
    view.addSubview(overlay)
  }

  /// 手元の画像の見本。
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
