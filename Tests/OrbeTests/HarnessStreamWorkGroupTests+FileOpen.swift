import AppKit
import SwiftUI
import XCTest

@testable import Orbe

/// 作業ログの行・適用済み diff・変更ファイル行からファイルを開く操作を、実ビューの読み上げ要素で守る。
///
/// 壊れると何が起きるか。詳細の開閉とファイルを開く操作が混ざる。実在しないファイルに「開く ›」が出る。未適用の diff
/// や削除行から、その内容を持たないファイルが開く。
extension HarnessStreamWorkGroupTests {
  private final class Recorder {
    var requests: [HarnessFileOpenRequest] = []
    var cwds: [String] = []
    var toggled: [String] = []
  }

  private struct DiffLinkCase {
    let result: HarnessDiffResult
    let button: String
    let position: HarnessFileOpenRequest.Position?
  }

  /// `existing` だけが実在する会話（`cwd` は `/w`）。
  private func makeLinks(
    existing: Set<String> = [], recorder: Recorder, entries: [HarnessEntry] = []
  ) -> HarnessFileLinkContext {
    var actions = HarnessStreamActions()
    actions.onOpenFile = { request, cwd in
      recorder.requests.append(request)
      recorder.cwds.append(cwd)
    }
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/w",
      sessions: [DesignSceneFixtures.harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": entries], previewNow: DesignSceneFixtures.designOpenedAt,
      fileReferenceStore: HarnessFileReferenceStore(fileExists: { existing.contains($0) }),
      actions: actions)
    return HarnessFileLinkContext(model: model, scope: model.fileReferenceScope)
  }

  /// `view` を実ウィンドウに載せ、読み上げ要素を渡す。
  private func withNodes(of view: some View, _ body: ([AXNode]) throws -> Void) throws {
    enableSwiftUIAccessibility()
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = NSHostingView(
      rootView: view.frame(width: 640)
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver()))
    defer { window.contentView = nil }
    try body(try accessibilityNodes(in: window))
  }

  private func text(_ node: AXNode) -> String {
    [node.label, node.title].compactMap { $0 }.joined(separator: " ")
  }

  private func button(_ part: String, in nodes: [AXNode]) throws -> AXNode {
    try XCTUnwrap(
      nodes.first { $0.role == .button && text($0).contains(part) },
      "「\(part)」を含むボタン: \(nodes.filter { $0.role == .button }.map(text))")
  }

  private func groupRow(
    _ group: HarnessWorkGroup, links: HarnessFileLinkContext, expanded: Set<String>,
    recorder: Recorder
  ) -> some View {
    HarnessWorkGroupRowView(
      group: group, fileLinks: links, isLogExpanded: { expanded.contains($0) },
      onToggle: { recorder.toggled.append($0) }, onOpenSession: { _ in })
  }

  func testStepRowsSeparateToggleFromOpen() throws {
    let group = try unwrapWorkGroup(
      mapCommitted([
        .tool(tool("body", kind: "read", output: "x")),
        .tool(tool("plain", kind: "read")),
        .tool(tool("gone", kind: "read", output: "x")),
        .tool(tool("diff", kind: "edit", diff: ("a", "b"))),
      ]).first)
    let recorder = Recorder()
    let links = makeLinks(
      existing: ["/w/body.swift", "/w/plain.swift", "/w/diff.swift"], recorder: recorder)
    let row = groupRow(group, links: links, expanded: [group.id], recorder: recorder)
    try withNodes(of: row) { nodes in
      let help = nodes.filter { $0.role == .button }.map(text).filter { $0.hasPrefix("「/") }
      XCTAssertEqual(help, ["「/w/body.swift」を開く"], "実在し diff を持たない行だけに、重複なく出る")

      XCTAssertTrue(
        try button("body.swift", in: nodes.filter { !text($0).hasPrefix("「") }).performPress())
      XCTAssertEqual(recorder.toggled, [group.steps[0].id])
      XCTAssertTrue(recorder.requests.isEmpty, "展開できる行のクリックは開閉だけ")

      XCTAssertTrue(try button("「/w/body.swift」", in: nodes).performPress())
      XCTAssertTrue(try button("plain.swift", in: nodes).performPress())
      XCTAssertEqual(recorder.requests.map(\.path), ["/w/body.swift", "/w/plain.swift"])
      XCTAssertEqual(recorder.cwds, ["/w", "/w"])
      XCTAssertEqual(recorder.toggled.count, 1)
    }
  }

  /// 単一ステップのまとめ行は、題名の行指定つきで開く。詳細があれば行のクリックは開閉、無ければ行のクリックで開く。
  func testSingleStepSummaryOpensWithLinesFromTitle() throws {
    let request = HarnessFileOpenRequest(
      path: "/w/src/a.swift", position: .suggested(.file(.line(10))))
    for (output, openButton) in [("", "src/a.swift"), ("x", "「/w/src/a.swift」")] {
      let entry = HarnessToolEntry(
        id: "t", title: "Read src/a.swift (10 - 20)", kind: "read", status: .completed, content: [],
        output: output)
      let group = try unwrapWorkGroup(mapCommitted([.tool(entry)]).first)
      let recorder = Recorder()
      let links = makeLinks(existing: ["/w/src/a.swift"], recorder: recorder)
      try withNodes(of: groupRow(group, links: links, expanded: [], recorder: recorder)) { nodes in
        XCTAssertTrue(try button(openButton, in: nodes).performPress())
        XCTAssertEqual(recorder.requests, [request], "出力: \(output)")
        XCTAssertEqual(recorder.toggled, [])
        if group.isExpandable {
          XCTAssertTrue(
            try button("src/a.swift", in: nodes.filter { !text($0).hasPrefix("「") }).performPress())
          XCTAssertEqual(recorder.toggled, [group.id])
          XCTAssertEqual(recorder.requests, [request], "展開できる行のクリックは開閉だけ")
        }
      }

      let absent = makeLinks(recorder: recorder)
      try withNodes(of: groupRow(group, links: absent, expanded: [], recorder: recorder)) { nodes in
        XCTAssertEqual(
          nodes.filter { $0.role == .button }.count, group.isExpandable ? 1 : 0, "実在しなければ開けない")
      }
    }
  }

  func testAppliedDiffOpensFromNewSideRowsOnly() throws {
    let group = try unwrapWorkGroup(
      mapCommitted([.tool(tool("e", kind: "edit", diff: ("a\nb\n", "a\nc\n")))]).first)
    let recorder = Recorder()
    let links = makeLinks(recorder: recorder)
    let row = groupRow(group, links: links, expanded: [group.id], recorder: recorder)
    try withNodes(of: row) { nodes in
      XCTAssertFalse(
        nodes.contains { $0.role == .button && text($0).hasPrefix("- 2") }, "削除行は押せない")
      XCTAssertTrue(nodes.contains { text($0).hasPrefix("- 2 b") }, "削除行も読み上げには残る")
      XCTAssertTrue(try button("+ 2 c", in: nodes).performPress())
      XCTAssertTrue(try button("  1 a", in: nodes).performPress())
    }
    XCTAssertEqual(
      recorder.requests,
      [2, 1].map {
        HarnessFileOpenRequest(
          path: "Sources/e.swift", position: .pointed(.diff(number: $0, newText: "a\nc\n")))
      })
  }

  /// 見出しと案内を押した人は、行を選んでいない。見出しでは最初に変わった行を、省略の案内では表示している最後の行を補う。対応する
  /// 行が無ければ行を指定しない。
  func testDiffHeaderAndNoticesChooseLine() throws {
    let removedOnly = HarnessDiffResult(
      rows: [.removed(lineNumber: 4, text: "x"), .context(lineNumber: 4, text: "a")],
      addedCount: 0, removedCount: 1, truncatedRowCount: 0)
    let truncated = HarnessDiffResult(
      rows: [
        .context(lineNumber: 1, text: "a"), .added(lineNumber: 2, text: "b"),
        .added(lineNumber: 3, text: "c"), .removed(lineNumber: 9, text: "d"),
      ], addedCount: 2, removedCount: 1, truncatedRowCount: 5)
    func line(_ number: Int) -> HarnessFileOpenRequest.Line { .diff(number: number, newText: "n") }
    for item in [
      DiffLinkCase(result: removedOnly, button: "p.swift", position: .suggested(line(4))),
      DiffLinkCase(result: truncated, button: "p.swift", position: .suggested(line(2))),
      DiffLinkCase(result: truncated, button: "残り 5 行", position: .suggested(line(3))),
      DiffLinkCase(result: .inputTooLarge, button: "p.swift", position: nil),
      DiffLinkCase(result: .inputTooLarge, button: "差分が大きい", position: nil),
    ] {
      let recorder = Recorder()
      let link = HarnessDiffLink(
        source: HarnessDiffSource(path: "p.swift", newText: "n"),
        files: makeLinks(recorder: recorder))
      let block = HarnessDiffBlockView(path: "p.swift", result: item.result, link: link)
      try withNodes(of: block) { nodes in
        XCTAssertTrue(try button(item.button, in: nodes).performPress())
      }
      XCTAssertEqual(
        recorder.requests, [HarnessFileOpenRequest(path: "p.swift", position: item.position)],
        item.button)
    }
  }

  func testHandoffChangedFileOpensRecordedPath() throws {
    let path = "Sources/" + String(repeating: "deep/", count: 60) + "a.swift"
    let entry = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 1,
      changedFiles: [HarnessHandoffChangedFile(path: path, addedLines: 1, removedLines: 0)],
      totalChangedFileCount: 1, resumableChildren: [], totalResumableChildCount: 0)
    let recorder = Recorder()
    let links = makeLinks(recorder: recorder, entries: [human("続き"), .parentHandoff(entry)])
    let item = try XCTUnwrap(
      links.model.displayedItems.compactMap {
        if case .parentHandoff(let item) = $0.kind { item } else { nil }
      }.first)
    XCTAssertNotEqual(item.changedFiles.first?.displayPath, path, "前提: 表示は短縮される")
    let row = HarnessParentHandoffRowView(
      item: item, isExpanded: true, fileLinks: links, onToggle: {}, onOpenSession: { _ in })
    try withNodes(of: row) { nodes in
      XCTAssertTrue(try button("Sources/deep/", in: nodes).performPress())
    }
    XCTAssertEqual(recorder.requests, [HarnessFileOpenRequest(path: path, position: nil)])
  }
}
