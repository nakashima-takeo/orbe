import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorDiffList() throws {
    let stage = try ListStage(
      queries: Bundle(for: Self.self).bundleURL.deletingLastPathComponent())
    defer { stage.close() }
    let keys = stage.scene.listedKeys
    try stage.shoot(
      "editor_diff_list", to: previewDir("flows"),
      steps: [
        ("opened", { try stage.open() }),
        ("header_pushed", { try stage.pushHeader(of: keys[1], by: 14) }),
        (
          "collapsed",
          {
            try stage.scroll(toTop: 0)
            try stage.list().setCollapsed(true, of: keys[1])
            try stage.settle()
          }
        ),
        (
          "reopened",
          {
            try stage.list().setCollapsed(false, of: keys[1])
            try stage.settle()
          }
        ),
        (
          "revealed",
          {
            let list = try stage.list()
            list.setCollapsed(true, of: keys[1])
            list.reveal(.line(DiffLine(version: .new, line: 8)), in: keys[1])
            try stage.settle()
          }
        ),
        ("side", { try stage.selectSide() }),
        (
          "side_divider",
          {
            let pane = stage.scene.pane
            pane.moveDiffDivider(toLeft: (pane.bodyRect.width * 0.35).rounded())
            try stage.settle()
          }
        ),
      ])
  }
}

@MainActor
private final class ListStage {
  let scene: EditorDiffFixtures.Scene
  let window: NSWindow
  private var pane: EditorPaneView { scene.pane }

  init(queries: URL) throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    scene = try EditorDiffFixtures.scene(queriesRoot: queries, in: TestScratch.caseDir)
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 560), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = scene.pane
    scene.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    scene.pane.layoutSubtreeIfNeeded()
    let pane = scene.pane
    pumpMain(until: { pane.tree.status != nil }, "git の状態が届く")
  }

  func close() {
    window.contentView = nil
    scene.cleanup()
  }

  func list() throws -> EditorDiffList { try XCTUnwrap(pane.diffList) }

  private func stack() throws -> MetalSurfaceStack {
    try XCTUnwrap(try list().stack as? MetalSurfaceStack)
  }

  func open() throws {
    try scene.openList()
    pane.layoutSubtreeIfNeeded()
    try settle()
  }

  func pushHeader(of key: EditorDiff.Key, by offset: Double) throws {
    let stack = try stack()
    guard let index = stack.index(of: AnyHashable(key)) else { return XCTFail("区画が無い") }
    try scroll(toTop: stack.geometry.top(index) - offset)
  }

  func scroll(toTop y: Double) throws {
    let stack = try stack()
    stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, y)))
    stack.place.scrollDidAdvance()
    try settle()
  }

  func selectSide() throws {
    let width =
      Theme.Layout.editorDiffSideWidth + Theme.Layout.editorSidebar + Theme.Stroke.hairline
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    pane.layoutSubtreeIfNeeded()
    let list = try list()
    pumpMain(
      until: {
        list.prepared.values.allSatisfy { $0.content != .ready || $0.shownSurfaces.count == 2 }
      }, "全部の区画が並列")
    try settle()
  }

  func settle() throws {
    let list = try list()
    let visible = {
      list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        .filter { !list.isCollapsed($0) }
    }
    pumpMain(
      until: {
        !list.preparingScheduled
          && visible().allSatisfy { list.diff(of: $0).map { $0.content != .loading } ?? false }
      }, "見えている区画の差分が届く")
    for diff in list.prepared.values {
      diff.old?.waitUntilCaughtUp()
      diff.newRevision?.waitUntilCaughtUp()
      diff.document?.waitUntilCaughtUp()
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
  }

  func shoot(
    _ name: String, to directory: URL, steps: [(label: String, action: () throws -> Void)]
  ) throws {
    for (index, step) in steps.enumerated() {
      try step.action()
      pane.layoutSubtreeIfNeeded()
      try stack().place.flush()
      let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
      pane.cacheDisplay(in: pane.bounds, to: rep)
      let url = directory.appendingPathComponent(
        String(format: "%@_%02d_%@.png", name, index, step.label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }
}
