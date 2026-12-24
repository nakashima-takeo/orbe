import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 回答の本文に書かれたローカルパスのリンクの視覚 flow（通常 → 書き方ごとのホバー → リンクをまたぐ文字の選択 → クリックで
/// 開いたエディター）。実 `WindowController` と実ファイルの上で Dark / Light の対を撮る。
extension DesignFlowSnapshotTests {
  func testHarnessLocalLinkFlow() throws {
    let dir = previewDir("flows")
    for dark in [true, false] {
      let stage = try HarnessLocalLinkFlowStage(size: NSSize(width: 1000, height: 760), dark: dark)
      defer { stage.tearDown() }
      placeOffscreen(stage.window)

      stage.showResponse()
      stage.assertOnlyExistingPathsAreLinks()
      try stage.capture(index: 0, label: "links", dir: dir)
      try stage.hover("Step.swift#L42")
      try stage.capture(index: 1, label: "inline_code_hover", dir: dir)
      try stage.hover("Step.swift#L10-L20")
      try stage.capture(index: 2, label: "plain_text_hover", dir: dir)
      try stage.hover("guide.md")
      try stage.capture(index: 3, label: "explicit_link_hover", dir: dir)
      try stage.hover("guide.md#準備")
      try stage.capture(index: 4, label: "heading_link_hover", dir: dir)
      try stage.hover("Step.swift#L64")
      try stage.capture(index: 5, label: "table_cell_hover", dir: dir)

      try stage.dragAcrossLink("Step.swift#L10-L20")
      try stage.capture(index: 6, label: "drag_selection", dir: dir)

      deliverClick(at: try stage.center(of: "Step.swift#L42"), in: stage.window)
      stage.settle()
      try stage.assertEditorShows(line: 42)
      try stage.capture(index: 7, label: "editor_opened", dir: dir)
    }
  }
}

@MainActor
private final class HarnessLocalLinkFlowStage: HarnessWindowShotStage {
  private static let response = """
    ## 手順の列挙の場所

    - 判定: `Sources/HarnessStreamStep.swift:42`
    - 範囲: Sources/HarnessStreamStep.swift:10-20 で手順を列挙しています。
    - 手順書: [手順の `guide.md` を開く](docs/guide.md)
    - 準備: [手順書の「準備」](docs/guide.md#%E6%BA%96%E5%82%99)
    - 実在しないパス: `Sources/Removed.swift:8` と docs/removed.md

    12:30 に 16:9 の画面で確認しました。`let ratio = 3 / 4` はコード片です。

    | 対象 | 場所 | 説明 |
    | --- | --- | --- |
    | 手順の列挙 | `Sources/HarnessStreamStep.swift:64` | 手順ごとの番号 |
    | 削除済み | `Sources/Removed.swift` | 参照なし |

    ```
    Sources/HarnessStreamStep.swift:42
    ```
    """

  private let cwd: URL

  init(size: NSSize, dark: Bool) throws {
    cwd = TestScratch.caseDir.appendingPathComponent("orbe", isDirectory: true)
    let steps = (1...150).map { "  case step\($0) = \($0)" }
    let source = (["enum HarnessStreamStep: Int {"] + steps + ["}", ""]).joined(separator: "\n")
    for (path, text) in [
      ("Sources/HarnessStreamStep.swift", source), ("docs/guide.md", "# 手順\n\n## 準備\n"),
    ] {
      let url = cwd.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: url, atomically: true, encoding: .utf8)
    }
    try super.init(flow: "harness_local_link_flow", size: size, dark: dark)
  }

  func showResponse() {
    show(
      entries: [Self.human("手順の列挙はどこにありますか。"), .message(text: Self.response)],
      cwd: cwd.path)
  }

  func assertOnlyExistingPathsAreLinks() {
    let base = URL(filePath: cwd.path, directoryHint: .notDirectory).absoluteString
    XCTAssertEqual(
      Set(links.map(\.hit.payload.target.previewURL)),
      [
        "\(base)/Sources/HarnessStreamStep.swift#L42",
        "\(base)/Sources/HarnessStreamStep.swift#L10-L20",
        "\(base)/Sources/HarnessStreamStep.swift#L64",
        "\(base)/docs/guide.md",
        "\(base)/docs/guide.md#準備",
      ])
  }

  func hover(_ suffix: String) throws {
    let link = try link(suffix)
    let point = center(of: link)
    movePointer(to: point)
    link.view.mouseMoved(with: try XCTUnwrap(pointerEvent(at: point)))
    settle()
    XCTAssertNotNil(host.linkHover?.model.display)
  }

  func dragAcrossLink(_ suffix: String) throws {
    let link = try link(suffix)
    let start = link.view.convert(
      NSPoint(x: link.hit.rect.minX + 1, y: link.hit.rect.midY), to: nil)
    let end = link.view.convert(NSPoint(x: link.hit.rect.maxX + 60, y: link.hit.rect.midY), to: nil)
    window.pointer = end
    link.view.mouseDown(with: try XCTUnwrap(pointerEvent(.leftMouseDown, at: start)))
    link.view.mouseDragged(with: try XCTUnwrap(pointerEvent(.leftMouseDragged, at: end)))
    link.view.mouseUp(with: try XCTUnwrap(pointerEvent(.leftMouseUp, at: end)))
    settle()
    XCTAssertGreaterThan(link.view.selectedRange().length, 0)
    XCTAssertNil(controller.editorShownTab)
  }

  func center(of suffix: String) throws -> NSPoint { center(of: try link(suffix)) }

  func assertEditorShows(line: Int) throws {
    XCTAssertTrue(controller.editorShownTab === tab)
    let document = try XCTUnwrap(tab.group.editor.activeDocument)
    let row = document.text.row(containing: document.surface.selectedRange.location)
    XCTAssertEqual(row, line - 1)
  }

  private typealias Link = (
    view: HarnessInlineLinkTextView, hit: HarnessTextLayoutManager.LinkHitRect
  )

  private var links: [Link] {
    allViews(HarnessInlineLinkTextView.self, in: host).flatMap { view -> [Link] in
      guard let container = view.textContainer else { return [] }
      return view.harnessLayoutManager
        .linkHitRects(in: container, origin: view.textContainerOrigin).map { (view, $0) }
    }
  }

  private func link(_ suffix: String) throws -> Link {
    try XCTUnwrap(
      links.first { $0.hit.payload.target.previewURL.hasSuffix(suffix) }, "リンク: \(suffix)")
  }

  private func center(of link: Link) -> NSPoint {
    link.view.convert(NSPoint(x: link.hit.rect.midX, y: link.hit.rect.midY), to: nil)
  }
}
