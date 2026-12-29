import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testEditorSidebarScrollbar() throws {
    let queriesRoot = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let scene = try EditorShellFixtures.scene(queriesRoot: queriesRoot, in: TestScratch.caseDir)
    defer { scene.cleanup() }
    scene.warmUp()
    pumpMain(until: { scene.isReady }, "git バッジが揃う")
    let pane = scene.pane
    let deep = try XCTUnwrap(
      scene.group.editor.documents.first { $0.url.lastPathComponent == "FileTree.swift" })
    scene.warmUp(size: NSSize(width: 1100, height: 240))
    pane.window?.appearance = NSAppearance(named: .darkAqua)
    let settle = { RunLoop.main.run(until: Date().addingTimeInterval(1.6)) }
    let steps: [(label: String, action: () -> Void)] = [
      (
        "tree_rest",
        {
          scene.group.editor.activate(deep)
          settle()
        }
      ),
      ("tree_scrolled", { self.scrollTree(pane, to: 40) }),
      (
        "tree_pointer_on_thumb",
        {
          self.pointer(pane, onTreeThumb: true)
          settle()
        }
      ),
      (
        "tree_faded",
        {
          self.pointer(pane, onTreeThumb: false)
          settle()
        }
      ),
      ("tree_end", { self.scrollTreeToEnd(pane) }),
      (
        "search_rest",
        {
          scene.search(SearchQuery(pattern: "self"))
          pumpMain(until: { scene.isSearchDone }, "検索が終わる")
          settle()
        }
      ),
      ("search_scrolled", { self.scroll(pane.searchResults, to: 120) }),
      ("search_end", { pane.searchResults.list.scrollToEndOfDocument(nil) }),
      (
        "search_end_light",
        {
          pane.window?.appearance = NSAppearance(named: .aqua)
          self.scroll(pane.searchResults, to: 0)
          pane.searchResults.list.scrollToEndOfDocument(nil)
        }
      ),
      ("search_faded", settle),
    ]
    try shootInWindow(pane, "editor_sidebar_scrollbar", steps: steps)
  }

  private func shootInWindow(
    _ pane: EditorPaneView, _ name: String, steps: [(label: String, action: () -> Void)]
  ) throws {
    for (idx, step) in steps.enumerated() {
      step.action()
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
      let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
      pane.cacheDisplay(in: pane.bounds, to: rep)
      let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
      let url = previewDir("flows").appendingPathComponent(
        String(format: "%@_%02d_%@.png", name, idx, step.label))
      try data.write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }

  private func scroll(_ scroll: NSScrollView, to y: CGFloat) {
    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  private func scrollTree(_ pane: EditorPaneView, to y: CGFloat) {
    if let tree = scrollView(in: pane.sideHost) { scroll(tree, to: y) }
  }

  private func scrollTreeToEnd(_ pane: EditorPaneView) {
    guard let tree = scrollView(in: pane.sideHost), let document = tree.documentView else { return }
    scroll(tree, to: document.frame.height - tree.documentVisibleRect.height)
  }

  private func pointer(_ pane: EditorPaneView, onTreeThumb inside: Bool) {
    guard let thumb = treeThumbFrame(pane) else { return }
    let center = pane.convert(NSPoint(x: thumb.midX, y: thumb.midY), from: nil)
    if inside {
      movePointer(pane, to: center, over: pane.sideHost)
    } else {
      movePointerOut(pane, from: center, over: pane.sideHost)
    }
  }
}
