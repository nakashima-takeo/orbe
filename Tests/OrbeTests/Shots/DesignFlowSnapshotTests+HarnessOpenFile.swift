import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ログからファイルを開く操作の視覚 flow（適用済み diff の見出し・行番号・案内、読み取り行、変更ファイル行へポインタを
/// 載せた状態と、行番号をクリックした後のエディター）。実 `WindowController` の上で Dark / Light の対を撮る。
extension DesignFlowSnapshotTests {
  func testHarnessOpenFileFlow() throws {
    enableSwiftUIAccessibility()
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessOpenFileFlowStage(size: NSSize(width: 1100, height: 720), dark: dark)
      defer { stage.tearDown() }
      placeOffscreen(stage.window)

      stage.showDiff()
      try hover("Sources/", in: stage)
      try stage.capture(index: 0, label: "diff_header_hover", dir: dir)
      try hover("+ 4 ", atLeading: true, in: stage)
      try stage.capture(index: 1, label: "diff_gutter_hover", dir: dir)
      try hover("- 2 ", atLeading: true, in: stage)
      try stage.capture(index: 2, label: "diff_gutter_removed", dir: dir)
      try hover("残り", in: stage)
      try stage.capture(index: 3, label: "diff_truncated_hover", dir: dir)

      stage.showOversizedDiff()
      try stage.capture(index: 4, label: "diff_oversized", dir: dir)

      stage.showReads()
      try hover("「", in: stage)
      try stage.capture(index: 5, label: "log_open_hover", dir: dir)

      stage.showHandoff()
      try hover("Sources/", in: stage)
      try stage.capture(index: 6, label: "handoff_file_hover", dir: dir)

      stage.showDiff()
      deliverClick(at: try reveal("+ 4 ", atLeading: true, in: stage), in: stage.window)
      stage.settle()
      try stage.assertEditorShowsClickedLine()
      try stage.capture(index: 7, label: "editor_opened", dir: dir)
    }
  }

  private func hover(
    _ prefix: String, atLeading: Bool = false, in stage: HarnessOpenFileFlowStage
  ) throws {
    stage.movePointer(to: try reveal(prefix, atLeading: atLeading, in: stage))
  }

  /// 読み上げの文字列が `prefix` で始まる最初の要素を画面内へ送り、その中央（行番号なら左端の近く）を返す。
  private func reveal(
    _ prefix: String, atLeading: Bool, in stage: HarnessOpenFileFlowStage
  ) throws -> NSPoint {
    func frame() throws -> NSRect {
      let node = try accessibilityNodes(in: stage.window).first { node in
        [node.label, node.title, node.stringValue].compactMap { $0 }
          .contains { $0.hasPrefix(prefix) }
      }
      return stage.window.convertFromScreen(try XCTUnwrap(node, "「\(prefix)」の要素").frame)
    }
    stage.scrollIntoView(try frame())
    let target = try frame()
    return NSPoint(x: atLeading ? target.minX + 12 : target.midX, y: target.midY)
  }
}

@MainActor
private final class HarnessOpenFileFlowStage: HarnessWindowShotStage {
  private static let path = "Sources/HarnessStreamStep.swift"
  private static let longPath =
    "Sources/Orbe/Features/Harness/StreamUI/Rows/HarnessParentHandoffChangedFileRowView.swift"
  private static let leadingLines = 120
  private static let steps = (1...450).map { "  case step\($0) = \($0)" }
  private static let newText = (["enum HarnessStreamStep: Int {"] + steps + ["}"])
    .joined(separator: "\n")
  private static let oldText = "enum HarnessStreamStep: Int {\n  case legacy = 0\n}"

  private let cwd: URL

  init(size: NSSize, dark: Bool) throws {
    cwd = TestScratch.caseDir.appendingPathComponent("orbe", isDirectory: true)
    let head = (1...Self.leadingLines).map { "// 手順の説明 \($0)" }.joined(separator: "\n")
    for (path, text) in [
      (Self.path, head + "\n" + Self.newText + "\n"),
      (Self.longPath, "struct HarnessParentHandoffChangedFileRowView {}\n"),
      ("docs/guide.md", "# 手順\n"),
    ] {
      let url = cwd.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: url, atomically: true, encoding: .utf8)
    }
    try super.init(flow: "harness_open_file_flow", size: size, dark: dark)
  }

  func showDiff() {
    showEdit(id: "diff", oldText: Self.oldText, newText: Self.newText)
  }

  func showOversizedDiff() {
    showEdit(
      id: "oversized", oldText: nil,
      newText: String(repeating: "x\n", count: HarnessDiffMetrics.maxInputLines + 1))
  }

  func showReads() {
    showExpanded([
      Self.human("手順を確認してください。"),
      DesignSceneFixtures.harnessReadTool("r1", title: "Read docs/guide.md", output: "# 手順"),
      DesignSceneFixtures.harnessReadTool("r2", title: "Read \(Self.path) (121 - 140)"),
      .message(text: "手順と実装を確認しました。"),
    ])
  }

  func showHandoff() {
    showExpanded([
      Self.human("続きを実装してください。"),
      DesignSceneFixtures.harnessOpenFileHandoff(changedFiles: [
        HarnessHandoffChangedFile(path: Self.longPath, addedLines: 112, removedLines: 9),
        HarnessHandoffChangedFile(path: "docs/guide.md", addedLines: 3, removedLines: 0),
      ]),
    ])
  }

  /// `frame` を画面内へ送る。会話が画面に収まっていれば何もしない。
  func scrollIntoView(_ frame: NSRect) {
    guard
      let clip = allViews(NSScrollView.self, in: host)
        .filter({ ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 1 })
        .max(by: { $0.frame.height < $1.frame.height })?.contentView
    else { return }
    let visible = clip.convert(clip.bounds, to: nil)
    guard frame.minY < visible.minY + visible.height / 3 || frame.maxY > visible.maxY - 40 else {
      return
    }
    let maxY = max(0, (clip.documentView?.frame.height ?? 0) - clip.bounds.height)
    let y = clip.bounds.origin.y + (visible.midY - frame.midY)
    clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, y), maxY)))
    clip.enclosingScrollView?.reflectScrolledClipView(clip)
    settle()
  }

  /// diff の 4 行目は、文書では説明の行数だけ下にある。
  func assertEditorShowsClickedLine() throws {
    XCTAssertTrue(controller.editorShownTab === tab)
    let document = try XCTUnwrap(tab.group.editor.activeDocument)
    let row = document.text.row(containing: document.surface.selectedRange.location)
    XCTAssertEqual(row, Self.leadingLines + 3)
  }

  private func showEdit(id: String, oldText: String?, newText: String) {
    showExpanded([
      Self.human("手順の列挙を作り直してください。"),
      .tool(
        HarnessToolEntry(
          id: id, title: Self.path, kind: "edit", status: .completed,
          content: [.diff(path: Self.path, oldText: oldText, newText: newText)], output: "")),
    ])
  }

  private func showExpanded(_ entries: [HarnessEntry]) {
    show(entries: entries, cwd: cwd.path)
    for item in stream.displayedItems where !stream.isLogExpanded(item.id) {
      switch item.kind {
      case .workGroup, .parentHandoff: stream.toggleLogExpanded(item.id)
      default: break
      }
    }
    settle()
  }
}
