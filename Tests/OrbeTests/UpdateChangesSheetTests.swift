import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

@MainActor
final class UpdateChangesSheetTests: OrbeTestCase {
  private enum Key {
    static let escape: UInt16 = 53
    static let returnKey: UInt16 = 36
    static let keypadEnter: UInt16 = 76
  }

  private func makeWindowController() throws -> WindowController {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp", agent: nil, explicitTitle: nil)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    return WindowController()
  }

  private func press(
    _ keyCode: UInt16,
    _ characters: String,
    flags: NSEvent.ModifierFlags = [],
    isRepeat: Bool = false,
    to wc: WindowController
  ) {
    guard
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: wc.window.windowNumber,
        context: nil, characters: characters, charactersIgnoringModifiers: characters,
        isARepeat: isRepeat, keyCode: keyCode)
    else { return XCTFail("キーイベントを作れない") }
    deliverKeyDown(event, to: wc.window)
    flush(wc.window)
  }

  func testWindowKeyDownHandlesEscapeAndReturnClearsBackgroundFocusAndGuardsRepeatAndModifiers()
    throws
  {
    let wc = try makeWindowController()
    var restartCount = 0
    wc.updateState.onRestartNow = { restartCount += 1 }
    wc.updateState.markReady(
      UpdateState.ReadyInfo(version: "0.9.0", notes: "### 新機能\n- テスト", date: nil, size: 1))

    press(Key.returnKey, "\r", to: wc)
    XCTAssertEqual(restartCount, 0, "シート非表示時は Return で再起動しない")

    wc.showSettingsPalette()
    pumpMain(until: { wc.window.firstResponder is NSTextView }, "前提: 設定パレットの入力欄が焦点を持つ")
    wc.showUpdateChanges()
    flush(wc.window)
    XCTAssertEqual(wc.presentedOverlay, .updateChanges)
    XCTAssertFalse(
      wc.window.firstResponder is NSTextView, "変更内容シート表示時は背面の入力欄から焦点を外す")

    assertUpdateChangesGuardsAndReturnKeys(wc: wc, restartCount: { restartCount })

    press(Key.escape, "\u{1B}", to: wc)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "設定パレットから開いた場合は Esc でパレットへ戻る")

    wc.dismissPalette()
    flush(wc.window)
    wc.showUpdateChanges()
    flush(wc.window)
    XCTAssertFalse(
      wc.window.firstResponder is SurfaceView, "変更内容シート表示時は背面ターミナルから焦点を外す")

    press(Key.escape, "\u{1B}", to: wc)
    XCTAssertEqual(wc.presentedOverlay, .none, "通常表示から開いた場合は Esc で閉じる")
  }

  private func assertUpdateChangesGuardsAndReturnKeys(
    wc: WindowController,
    restartCount: () -> Int
  ) {
    let initial = restartCount()
    press(Key.returnKey, "\r", isRepeat: true, to: wc)
    press(Key.keypadEnter, "\u{03}", flags: [.numericPad], isRepeat: true, to: wc)
    press(Key.escape, "\u{1B}", isRepeat: true, to: wc)
    XCTAssertEqual(restartCount(), initial, "キーリピートでは再起動しない")
    XCTAssertEqual(wc.presentedOverlay, .updateChanges, "キーリピートでは閉じない")

    press(Key.returnKey, "\r", flags: [.command], to: wc)
    press(Key.returnKey, "\r", flags: [.option], to: wc)
    press(Key.escape, "\u{1B}", flags: [.shift], to: wc)
    XCTAssertEqual(restartCount(), initial, "修飾キー付き Return では再起動しない")
    XCTAssertEqual(wc.presentedOverlay, .updateChanges, "修飾キー付き Esc では閉じない")

    press(Key.returnKey, "\r", to: wc)
    XCTAssertEqual(restartCount(), initial + 1, "無修飾 Return で再起動が 1 回だけ発火する")
    press(Key.keypadEnter, "\u{03}", flags: [.numericPad], to: wc)
    XCTAssertEqual(restartCount(), initial + 2, "テンキー Enter で再起動が 1 回だけ発火する")
  }

  func testStandaloneUpdateNotesOpenOnlyAllowedLinks() throws {
    let url = try XCTUnwrap(URL(string: "https://example.org/notes"))
    let notes = UpdateNotesView(markdown: "[詳細](\(url.absoluteString)) と [ファイル](file:///etc/hosts)")
    try clickLinks(in: notes, expectedCount: 1)
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
  }

  func testStandaloneUpdateNotesTableOpensOnlyAllowedLinks() throws {
    let url = try XCTUnwrap(URL(string: "https://example.org/table"))
    let file = URL(fileURLWithPath: "/etc/hosts")
    let table = MarkdownTable<URL>(
      alignments: [.leading], headers: [[.init("項目")]],
      rows: [
        [[.init("詳細", link: url)]],
        [[.init("ファイル", link: file)]],
      ])
    try clickLinks(
      in: UpdateNotesTableView(table: table, availableWidth: UpdateChangesCard.notesWidth),
      expectedCount: 2)
    XCTAssertEqual(TestIsolation.openedExternally, [.url(url)])
  }

  func testUpdateChangesCardRecordsLinksByDefault() throws {
    let url = try XCTUnwrap(URL(string: "https://example.org/changes"))
    let state = DesignSceneFixtures.updateReadyState(notes: "[詳細](\(url.absoluteString))")
    try clickLinks(in: UpdateChangesCard(state: state, maxHeight: 400), expectedCount: 1)
    XCTAssertEqual(
      TestIsolation.openedExternally, [.url(url)],
      "クリックの処理中に起動を記録する。非同期化する場合は "
        + "testCardLayoutFitsRichMarkdownCapsLongNotesScrollsWideTablesAndOpensLinks の確認時点も見直す")
  }

  private func makeNotesWindow() -> OrbeWindowFake {
    enableSwiftUIAccessibility()
    return holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 680),
        styleMask: [.borderless], backing: .buffered, defer: false))
  }

  private var unexpectedOpen: OpenURLAction {
    OpenURLAction { url in
      XCTFail("更新内容のリンクが外側の openURL に到達しました（\(url)）。")
      return .discarded
    }
  }

  private func clickLinks(in view: some View, expectedCount: Int) throws {
    let window = makeNotesWindow()
    defer { window.contentView = nil }
    window.contentView = NSHostingView(rootView: view.environment(\.openURL, unexpectedOpen))
    placeOffscreen(window)
    flush(window)
    clickLinks(try accessibilityNodes(in: window), in: window, expectedCount: expectedCount)
  }

  private func clickLinks(_ nodes: [AXNode], in window: NSWindow, expectedCount: Int) {
    let links = nodes.filter { $0.role == .link }
    XCTAssertEqual(links.count, expectedCount)
    for link in links {
      let rect = window.convertFromScreen(link.frame)
      deliverClick(at: NSPoint(x: rect.midX, y: rect.midY), in: window)
      flush(window)
    }
  }

  func testCardLayoutFitsRichMarkdownCapsLongNotesScrollsWideTablesAndOpensLinks() throws {
    let en = LocalizationStore(language: .en)
    let window = makeNotesWindow()
    defer { window.contentView = nil }

    try assertCardHeightTasksAndLinkOpening(in: window, localization: en)
    try assertTableScrollWidths(in: window)
    try assertDeepEmptyTaskParentCapsIndent(in: window, localization: en)
  }

  private func assertDeepEmptyTaskParentCapsIndent(
    in window: OrbeWindowFake,
    localization: LocalizationStore
  ) throws {
    let markdown = """
      - [x] <!-- empty -->
        - shallow-leaf
      - d0
        - d1
          - d2
            - d3
            - [x] <!-- empty -->
              - d4-leaf
      """
    let host = NSHostingView(
      rootView: UpdateNotesView(markdown: markdown, availableWidth: UpdateChangesCard.notesWidth)
        .frame(width: UpdateChangesCard.notesWidth)
        .environment(\.localization, localization))
    window.contentView = host
    placeOffscreen(window)
    flush(window)

    let nodes = try accessibilityNodes(in: window)
    let find: (String) throws -> AXNode = { text in
      try XCTUnwrap(nodes.first { $0.stringValue == text || $0.title == text }, text)
    }
    let shallow = try find("shallow-leaf")
    let d0 = try find("d0")
    let d2 = try find("d2")
    let d3 = try find("d3")
    let d4 = try find("d4-leaf")
    XCTAssertGreaterThan(
      shallow.frame.minX, d0.frame.minX + 10,
      "maxIndentDepth 未満の空タスク親の先頭子リストは字下げする")
    XCTAssertGreaterThan(
      d3.frame.minX, d2.frame.minX + 10,
      "前提: maxIndentDepth ちょうどまでは通常どおり字下げされる")
    XCTAssertEqual(
      d4.frame.minX, d3.frame.minX, accuracy: 2.0,
      "maxIndentDepth ちょうどの空タスク親の先頭子リストでは字下げが頭打ちする")
  }

  private func assertCardHeightTasksAndLinkOpening(
    in window: OrbeWindowFake,
    localization: LocalizationStore
  ) throws {
    var openedURLs: [URL] = []
    let richMaxHeight: CGFloat = 640
    let notes =
      DesignSceneFixtures.updateMarkdownBlocksNotes
      + "\n\n| ソース |\n| --- |\n| https://github.com/nakashima-takeo/orbe/tree/v0.9.0 |"
    let richState = DesignSceneFixtures.updateReadyState(notes: notes)
    let cardHost = NSHostingView(
      rootView: UpdateChangesCard(
        state: richState, maxHeight: richMaxHeight, openURL: { openedURLs.append($0) }
      )
      .environment(\.openURL, unexpectedOpen)
      .environment(\.localization, localization))
    window.contentView = cardHost
    placeOffscreen(window)
    flush(window)
    pumpMain(until: { cardHost.fittingSize.height > 200 }, "ノートの高さ計測が反映される")
    XCTAssertLessThan(
      cardHost.fittingSize.height, richMaxHeight, "短い全要素ノートは maxHeight 未満の内容ぴったりで収まる")

    let nodes = try accessibilityNodes(in: window)
    let labels = nodes.compactMap(\.label)
    XCTAssertTrue(labels.contains(L10n.string(.harnessMarkdownTaskChecked, .en)))
    XCTAssertTrue(labels.contains(L10n.string(.harnessMarkdownTaskUnchecked, .en)))

    clickLinks(nodes, in: window, expectedCount: 2)
    XCTAssertEqual(
      Set(openedURLs),
      Set([
        try XCTUnwrap(URL(string: "https://github.com/nakashima-takeo/orbe")),
        try XCTUnwrap(URL(string: "https://github.com/nakashima-takeo/orbe/tree/v0.9.0")),
      ]),
      "明示リンクと裸 URL のクリックが OpenURLAction 経由で安全な Web URL を開く")
    XCTAssertEqual(TestIsolation.openedExternally, [])

    let longState = DesignSceneFixtures.updateReadyState(
      notes: DesignSceneFixtures.updateNestedDeepNotes)
    let longMaxHeight: CGFloat = 280
    cardHost.rootView = UpdateChangesCard(state: longState, maxHeight: longMaxHeight)
      .environment(\.openURL, unexpectedOpen)
      .environment(\.localization, localization)
    flush(window)
    XCTAssertEqual(
      cardHost.fittingSize.height, longMaxHeight, accuracy: 1, "長いノートは maxHeight で頭打ちする")
  }

  private func assertTableScrollWidths(in window: OrbeWindowFake) throws {
    let compactNotes = UpdateNotes(
      markdown: "| 操作 | キー |\n| :--- | ---: |\n| 開く | `⌘E` |")
    guard case .table(let compactTable) = try XCTUnwrap(compactNotes.sections.first?.blocks.first)
    else { return XCTFail("2 列表が解析されない") }
    let tableHost = NSHostingView(
      rootView: UpdateNotesTableView(
        table: compactTable, availableWidth: UpdateChangesCard.notesWidth
      )
      .frame(width: UpdateChangesCard.notesWidth))
    window.contentView = tableHost
    flush(window)
    XCTAssertGreaterThan(tableHost.fittingSize.height, 0, "2 列表の高さが 0 に潰れない")
    let compactWidth = try XCTUnwrap(findHorizontalScrollDocumentWidth(in: tableHost))
    XCTAssertLessThanOrEqual(
      compactWidth, UpdateChangesCard.notesWidth + 1, "収まる 2 列表は横スクロールへ溢れない")

    let wideNotes = UpdateNotes(
      markdown: """
        | コンポーネント | 対象プラットフォーム | 最小要件 | 既定の挙動 | 移行時の確認事項 |
        | :--- | :--- | :---: | :---: | :--- |
        | Markdown 描画 | macOS 15.7 以降 | Apple Silicon | 有効 | 複数列の長い表は横スクロール |
        """)
    guard case .table(let wideTable) = try XCTUnwrap(wideNotes.sections.first?.blocks.first) else {
      return XCTFail("5 列表が解析されない")
    }
    tableHost.rootView = UpdateNotesTableView(
      table: wideTable, availableWidth: UpdateChangesCard.notesWidth
    )
    .frame(width: UpdateChangesCard.notesWidth)
    flush(window)
    XCTAssertGreaterThan(tableHost.fittingSize.height, 0, "多列表の高さが 0 に潰れない")
    let wideWidth = try XCTUnwrap(findHorizontalScrollDocumentWidth(in: tableHost))
    XCTAssertGreaterThan(wideWidth, UpdateChangesCard.notesWidth, "多列表は横スクロールへ広がる")
  }

  private func findHorizontalScrollDocumentWidth(in root: NSView) -> CGFloat? {
    var queue: [NSView] = [root]
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let scroll = view as? NSScrollView, let document = scroll.documentView {
        return document.bounds.width
      }
      queue.append(contentsOf: view.subviews)
    }
    return nil
  }
}
