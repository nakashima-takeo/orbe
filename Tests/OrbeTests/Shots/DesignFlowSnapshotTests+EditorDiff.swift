import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension DesignFlowSnapshotTests {
  func testEditorDiff() throws {
    let stage = try DiffStage(queries: queriesRoot)
    defer { stage.close() }
    try stage.shoot(
      "editor_diff", to: previewDir("flows"),
      steps: [
        ("working_inline", { try stage.open("Sources/HookBuffer.swift", .workingTree) }),
        ("working_side", { stage.select(.side) }),
        ("working_side_light", { stage.window.appearance = NSAppearance(named: .aqua) }),
        ("working_inline_light", { stage.select(.inline) }),
        ("working_fold_opened_light", { try stage.pressFirstFold() }),
        (
          "long_lines_wrapped",
          {
            stage.window.appearance = NSAppearance(named: .darkAqua)
            try stage.open("docs/design.md", .workingTree)
          }
        ),
        ("long_lines_side", { stage.select(.side) }),
        ("long_lines_side_light", { stage.window.appearance = NSAppearance(named: .aqua) }),
        (
          "staged_inline",
          {
            stage.window.appearance = NSAppearance(named: .darkAqua)
            stage.select(.inline)
            try stage.open("docs/guide.md", .staged)
          }
        ),
        ("staged_side", { stage.select(.side) }),
        (
          "many_deletions",
          {
            stage.select(.inline)
            try stage.open("Sources/Legacy.swift", .workingTree)
          }
        ),
        ("not_text", { try stage.open("icon.bin", .staged) }),
        ("new_file_inline", { try stage.open("Sources/HookClock.swift", .workingTree) }),
        ("new_file_side", { stage.select(.side) }),
        ("deleted_file_side", { try stage.open("Sources/RetiredHooks.swift", .workingTree) }),
        ("deleted_file_inline", { stage.select(.inline) }),
        (
          "deleted_long_file_inline", { try stage.open("Sources/RetiredTable.swift", .workingTree) }
        ),
        (
          "staged_new_file_side_light",
          {
            stage.window.appearance = NSAppearance(named: .aqua)
            stage.select(.side)
            try stage.open("docs/todo.md", .staged)
          }
        ),
        (
          "dirty_then_other_diff",
          {
            stage.window.appearance = NSAppearance(named: .darkAqua)
            stage.select(.inline)
            try stage.dirtyThenOpenAnother()
          }
        ),
      ])
  }

  func testEditorDiffDivider() throws {
    let stage = try DiffStage(queries: queriesRoot)
    defer { stage.close() }
    try stage.shoot(
      "editor_diff_divider", to: previewDir("flows"),
      steps: [
        (
          "side",
          {
            try stage.open("Sources/HookBuffer.swift", .workingTree)
            stage.select(.side)
          }
        ),
        ("hover", { try stage.hoverDivider(true) }),
        ("left", { try stage.hoverDivider(false) }),
        (
          "dragged",
          {
            let pane = stage.scene.pane
            pane.moveDiffDivider(toLeft: pane.bodyRect.width * 0.65)
          }
        ),
      ])
  }

  func testEditorDiffCharacters() throws {
    let stage = try DiffStage(
      queries: queriesRoot, scene: EditorDiffFixtures.charactersScene(queriesRoot:in:),
      height: 720)
    defer { stage.close() }
    let dark = { stage.window.appearance = NSAppearance(named: .darkAqua) }
    let light = { stage.window.appearance = NSAppearance(named: .aqua) }
    try stage.shoot(
      "editor_diff_characters", to: previewDir("flows"),
      steps: [
        (
          "working",
          {
            try stage.open("Sources/HookBuffer.swift", .workingTree)
            stage.select(.side)
          }
        ),
        ("working_light", light),
        (
          "overlap",
          {
            dark()
            try stage.open("Sources/HookPolicy.swift", .allChanges)
          }
        ),
        ("overlap_light", light),
        (
          "long_lines",
          {
            dark()
            try stage.open("docs/design.md", .workingTree)
          }
        ),
        ("long_lines_light", light),
      ])
  }

  func testEditorDiffSingleLine() throws {
    let stage = try DiffStage(
      queries: queriesRoot, scene: EditorDiffFixtures.charactersScene(queriesRoot:in:),
      height: 720)
    defer { stage.close() }
    let dark = { stage.window.appearance = NSAppearance(named: .darkAqua) }
    let light = { stage.window.appearance = NSAppearance(named: .aqua) }
    try stage.shoot(
      "editor_diff_single_line", to: previewDir("flows"),
      steps: [
        ("working", { try stage.open("Sources/HookBuffer.swift", .workingTree) }),
        ("working_light", light),
        (
          "overlap",
          {
            dark()
            try stage.open("Sources/HookPolicy.swift", .allChanges)
          }
        ),
        ("overlap_light", light),
        (
          "long_lines",
          {
            dark()
            try stage.open("docs/design.md", .workingTree)
          }
        ),
        ("long_lines_light", light),
        (
          "selected",
          {
            dark()
            try stage.open("Sources/HookBuffer.swift", .workingTree)
            try stage.selectLine(1)
          }
        ),
        ("typed", { try stage.type(" // 1", atEndOf: "final class HookBuffer {") }),
        ("split", { try stage.replace("final class HookBuffer { // 1", with: "enum Ring {") }),
      ])
  }

  private var queriesRoot: URL { Bundle(for: Self.self).bundleURL.deletingLastPathComponent() }
}

@MainActor
private final class DiffStage {
  let scene: EditorDiffFixtures.Scene
  let window: NSWindow
  private var pane: EditorPaneView { scene.pane }

  init(
    queries: URL,
    scene make: @MainActor (URL, URL) throws -> EditorDiffFixtures.Scene =
      EditorDiffFixtures.scene(queriesRoot:in:),
    height: CGFloat = 520
  ) throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    scene = try make(queries, TestScratch.caseDir)
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: height), styleMask: [.borderless],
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

  @discardableResult
  func open(_ path: String, _ kind: EditorDiff.Kind) throws -> EditorDiff {
    let key = scene.key(path, kind)
    try scene.group.openDiff(key)
    let pane = pane
    pumpMain(until: { pane.scm.selection == pane.scm.rowID(of: key) }, "左の列でその行を選ぶ")
    settle()
    return try XCTUnwrap(pane.diff)
  }

  func select(_ mode: EditorDiff.Mode) {
    let width =
      mode == .side
      ? Theme.Layout.editorDiffSideWidth + Theme.Layout.editorSidebar + Theme.Stroke.hairline
      : 1100
    window.setContentSize(NSSize(width: width, height: window.frame.height))
    scene.pane.layoutSubtreeIfNeeded()
    let pane = pane
    pumpMain(
      until: { pane.diff.map { $0.shownSurfaces.count == (mode == .side ? 2 : 1) } ?? true },
      "見せ方が変わる")
    settle()
  }

  func settle() {
    let pane = pane
    pumpMain(until: { pane.diff?.content != .loading }, "diff の中身が届く")
    guard let diff = pane.diff else { return }
    diff.old?.waitUntilCaughtUp()
    diff.middle?.waitUntilCaughtUp()
    diff.newRevision?.waitUntilCaughtUp()
    diff.document?.waitUntilCaughtUp()
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
  }

  func pressFirstFold() throws {
    let diff = try XCTUnwrap(pane.diff)
    diff.surface(try XCTUnwrap(diff.shownSurfaces.first), didPressFold: 0)
    settle()
  }

  func selectLine(_ line: Int) throws {
    let diff = try XCTUnwrap(pane.diff)
    diff.surface(
      try XCTUnwrap(diff.newSurface),
      didSelectNumbers: .toggle(.document(line), group: DiffStageBucket.unstaged.rawValue))
    settle()
  }

  func type(_ typed: String, atEndOf text: String) throws {
    try replace(text, with: text + typed)
  }

  func replace(_ text: String, with typed: String) throws {
    let document = try XCTUnwrap(pane.diff?.document)
    let range = (String(decoding: document.text.contiguousUnits(), as: UTF16.self) as NSString)
      .range(of: text)
    document.surface.selectedRange = range
    document.surface.placeView.perform(Selector(("insertText:")), with: typed)
    settle()
  }

  func hoverDivider(_ on: Bool) throws {
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.hover(at: on ? CGPoint(x: list.layout.leftWidth + 0.5, y: 120) : nil)
    stack.place.flush()
  }

  func dirtyThenOpenAnother() throws {
    let diff = try open("Sources/HookBuffer.swift", .workingTree)
    let document = try XCTUnwrap(diff.document)
    document.surface.placeView.perform(Selector(("insertText:")), with: "// ")
    try open("Sources/Legacy.swift", .workingTree)
  }

  func shoot(
    _ name: String, to directory: URL, steps: [(label: String, action: () throws -> Void)]
  ) throws {
    for (index, step) in steps.enumerated() {
      try step.action()
      pane.layoutSubtreeIfNeeded()
      for surface in pane.diff?.shownSurfaces ?? [] {
        (surface as? MetalTextSurface)?.flush()
      }
      let rep = try XCTUnwrap(pane.bitmapImageRepForCachingDisplay(in: pane.bounds))
      pane.cacheDisplay(in: pane.bounds, to: rep)
      let url = directory.appendingPathComponent(
        String(format: "%@_%02d_%@.png", name, index, step.label))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
      print("[flow] wrote \(url.path)")
    }
  }
}
