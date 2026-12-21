import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// エディター面のコード本文での `file://`・`http(s)://` リンク統合（`⌘` ホバープレビュー・実 `MetalTextView`
/// 経由の `⌘` クリックによる Orbe エディター内オープン／行ジャンプ中央寄せ／不可視文字防御・ワークスペース外／
/// symlink／読めないファイル・diff 画面遷移・確認／ブロックシートのタイトル／理由／対象欄）を守る。
extension EditorLinkHoverTests {
  /// 仮の文書上の `file://` に `⌘` ホバーするとオーバーレイへ届き、実 `MetalTextView` 経由で `⌘` クリックすると
  /// ホバーが消えて参照元の仮文書を失わずに普通の文書として開き、行指定・CRLF 範囲指定を中央へ送り、超過行は最終行へ丸める。
  func testCodeBodyFileURLCommandHoverAndClickOpensPinnedDocumentAndCentersTargetLines() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let dir = TestScratch.caseDir.appendingPathComponent("ws-jump", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = dir.appendingPathComponent("target.swift")
    let targetBody = (1...100).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n"
    try targetBody.write(to: target, atomically: true, encoding: .utf8)

    let singleURL = "file://\(target.path)#L55"
    let source = dir.appendingPathComponent("plan.md")
    try "参照 \(singleURL)\n".write(to: source, atomically: true, encoding: .utf8)

    let fx = makeBareEditorPane(root: dir.path)
    let sourceDoc = try fx.group.editor.open(source, as: .preview)
    flush(fx.window)
    XCTAssertEqual(fx.group.editor.previewURL, sourceDoc.url, "前提: 参照元は仮の文書")

    try hoverCodeURL(singleURL, in: sourceDoc, window: fx.window)
    let hovered = try XCTUnwrap(visibleHoverText(fx.pane), "file:// の ⌘ ホバーがオーバーレイへ届く")
    XCTAssertTrue(hovered.hasPrefix("file://"), hovered)
    XCTAssertTrue(hovered.hasSuffix("target.swift#L55"), hovered)

    try commandClickCodeURL(singleURL, in: sourceDoc, window: fx.window)
    flush(fx.window)
    XCTAssertNil(visibleHoverText(fx.pane), "クリック発火でホバーが即消去される")
    let opened = try XCTUnwrap(fx.group.editor.activeDocument)
    XCTAssertEqual(opened.url, target.resolvingSymlinksInPath())
    XCTAssertEqual(fx.group.editor.screen, .files)
    XCTAssertEqual(fx.group.editor.previewURL, sourceDoc.url, "参照元の仮文書は閉じずリンク先は普通の文書")
    XCTAssertEqual(fx.group.editor.documents.count, 2)
    XCTAssertEqual(fx.pane.tree.selected, "target.swift")
    XCTAssertTrue(fx.window.firstResponder === opened.surface.placeView, "本文へ焦点が移る")
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: opened.text.lineStart(54), length: 0))
    try assertCentered(row: 54, in: opened, context: "#L55")

    // CRLF の \r を含まない行末まで選択し、対象範囲を画面中央へ送る。
    fx.pane.openLink("file://\(target.path)#L25-L27")
    flush(fx.window)
    let rangeStart = opened.text.lineStart(24)
    let rangeEnd = NSMaxRange(opened.text.contentRange(ofRow: 26))
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: rangeStart, length: rangeEnd - rangeStart))
    XCTAssertEqual(
      opened.text.substring(opened.surface.selectedRange), "line 25\r\nline 26\r\nline 27")
    try assertCentered(row: 25, in: opened, context: "#L25-L27")

    fx.pane.openLink("file://\(target.path)#L99999")
    let lastRow = opened.text.lineCount - 1
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: opened.text.lineStart(lastRow), length: 0))
  }

  /// コード本文の不可視・Bidi 文字入り `file://`・`https://` を実 `MetalTextView` 経由で `⌘` クリックしても、
  /// パーセント符号化ですり抜けずホバーを消して「不可視文字」理由と可視化対象欄のブロックシートを提示する。
  func testCodeBodyCommandClickBlocksInvisibleCharactersWithoutPercentBypass() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let dir = TestScratch.caseDir.appendingPathComponent("ws-unsafe", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let fileSpoof = "file://\(dir.path)/\u{202E}hidden.txt"
    let webSpoof = "https://example.com/\u{200B}spoof"
    let source = dir.appendingPathComponent("spoof.md")
    try "a \(fileSpoof)\nb \(webSpoof)\n".write(to: source, atomically: true, encoding: .utf8)

    let fx = makeBareEditorPane(root: dir.path, language: .ja)
    let doc = try fx.group.editor.open(source, as: .pinned)
    flush(fx.window)

    let cases = [
      UnsafeClickCase(
        row: 0, raw: fileSpoof, escaped: "file://\(dir.path)/\\u{202E}hidden.txt",
        hoverToken: "\\u{202E}hidden.txt"),
      UnsafeClickCase(
        row: 1, raw: webSpoof, escaped: "https://example.com/\\u{200B}spoof",
        hoverToken: "\\u{200B}spoof"),
    ]
    for item in cases {
      try hoverCodeURL(item.raw, in: doc, window: fx.window, row: item.row)
      let hoverText = try XCTUnwrap(visibleHoverText(fx.pane), "ホバープレビューが出る")
      XCTAssertTrue(
        hoverText.contains(item.hoverToken), "ホバーで不可視文字が可視化される: \(hoverText)")
      XCTAssertEqual(fx.pane.linkHover?.model.display?.hasUnsafe, true)

      try commandClickCodeURL(item.raw, in: doc, window: fx.window, row: item.row)
      XCTAssertNil(visibleHoverText(fx.pane), "クリック発火でホバーが消える")
      let sheet = try dismissAlertSheet(on: fx.window, context: item.escaped)
      XCTAssertTrue(sheet.labels.contains(L10n.string(.linkBlockedTitle, .ja)))
      XCTAssertTrue(
        sheet.labels.contains(L10n.string(.linkBlockedUnsafeCharacters, .ja)),
        "不可視文字理由でブロックされる: \(sheet.labels)")
      XCTAssertEqual(sheet.targetText, item.escaped, "対象欄へ可視化済み元記述が出る")
      XCTAssertEqual(fx.group.editor.activeURL, doc.url, "ブロック時は文書が変わらない")
    }
  }

  /// symlink 経由でも既存文書と重複せず、ワークスペース外はツリー選択を解除して開き、
  /// UTF-8 として読めないテキストファイルでは Changes 画面のまま Files へ切り替わらない。
  func testFileURLOutsideWorkspaceSymlinkAndUnreadablePreservesScreen() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let ws = TestScratch.caseDir.appendingPathComponent("ws-root", isDirectory: true)
    let outside = TestScratch.caseDir.appendingPathComponent("outside-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    let insideFile = ws.appendingPathComponent("inside.txt")
    let outsideFile = outside.appendingPathComponent("external.txt")
    let symlink = ws.appendingPathComponent("link-to-inside.txt")
    let invalidUTF8 = ws.appendingPathComponent("broken.txt")

    try "inside\n".write(to: insideFile, atomically: true, encoding: .utf8)
    try "outside\n".write(to: outsideFile, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: insideFile)
    try Data([0xFF, 0xFE, 0x80, 0x81]).write(to: invalidUTF8)

    let fx = makeBareEditorPane(root: ws.path)

    fx.pane.openLink("file://\(insideFile.path)")
    XCTAssertEqual(fx.pane.tree.selected, "inside.txt")
    fx.pane.openLink("file://\(symlink.path)")
    XCTAssertEqual(fx.group.editor.documents.count, 1, "realpath と resolvingSymlinksInPath で重複しない")

    fx.pane.openLink("file://\(outsideFile.path)")
    XCTAssertEqual(fx.group.editor.activeURL, outsideFile.resolvingSymlinksInPath())
    XCTAssertNil(fx.pane.tree.selected, "ワークスペース外ではツリー選択を解除する")

    // Changes 画面上で UTF-8 不正ファイルを開こうとしても、画面も今の文書も変わらない。
    let before = fx.group.editor.activeURL
    fx.group.editor.selectScreen(.changes)
    fx.pane.openLink("file://\(invalidUTF8.path)")
    XCTAssertEqual(fx.group.editor.screen, .changes, "読めないファイルでは Files 画面へ移らない")
    XCTAssertEqual(fx.group.editor.activeURL, before, "読めないファイルでは今の文書が変わらない")
  }

  /// Changes（diff）画面のコード本文からテキスト `file://` を実 `MetalTextView` 経由で `⌘` クリックすると
  /// Files 画面へ遷移して普通の文書として開き、行指定へ移動する。
  func testDiffBodyFileURLCommandClickSwitchesToFilesAndOpensDocument() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let repo = try TempGitRepo()
    let targetURL = URL(fileURLWithPath: repo.root).appendingPathComponent("linked.txt")
    try "one\ntwo\nthree\n".write(to: targetURL, atomically: true, encoding: .utf8)
    let rawLink = "file://\(targetURL.path)#L2"
    try repo.write("a.txt", "before\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    try repo.write("a.txt", "see \(rawLink)\n")

    let fx = makeBareEditorPane(root: repo.root)
    let diff = try fx.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree))
    fx.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.isCaughtUp }, "差分が組まれる")
    flush(fx.window)

    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    try commandClickCodeURL(rawLink, in: surface, window: fx.window)
    flush(fx.window)

    XCTAssertEqual(fx.group.editor.screen, .files, "diff から Files 画面へ遷移する")
    let opened = try XCTUnwrap(fx.group.editor.activeDocument)
    XCTAssertEqual(opened.url, targetURL.resolvingSymlinksInPath())
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: opened.text.lineStart(1), length: 0))
  }

  /// エディター面の確認シートはエディター用タイトルと解決済み実体パス、ブロックシートはブロックタイトル・理由・元文字列を出す。
  func testEditorLinkConfirmAndBlockSheetsPresentEditorTitleReasonAndTarget() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("ws-sheets", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let zip = dir.appendingPathComponent("archive.zip")
    let zipLink = dir.appendingPathComponent("alias.zip")
    let text = dir.appendingPathComponent("notes.txt")
    try Data([0x50, 0x4B, 0x00, 0x01]).write(to: zip)
    try FileManager.default.createSymbolicLink(at: zipLink, withDestinationURL: zip)
    try Data("ok\n".utf8).write(to: text)

    let fx = makeBareEditorPane(root: dir.path, language: .ja)

    fx.pane.openLink("file://\(zipLink.path)")
    let confirm = try dismissAlertSheet(on: fx.window, context: "confirm zip")
    XCTAssertTrue(
      confirm.labels.contains(L10n.string(.linkConfirmTitleEditor, .ja)),
      "エディター用確認タイトルが出る: \(confirm.labels)")
    let resolvedZip = try XCTUnwrap(realpath(zip.path, nil))
    defer { free(resolvedZip) }
    XCTAssertEqual(
      confirm.targetText, String(cString: resolvedZip), "確認シートの対象欄は symlink 解決後の実体パス")

    let malformedRaw = "file://\(text.path)#L0"
    fx.pane.openLink(malformedRaw)
    let blocked = try dismissAlertSheet(on: fx.window, context: "block malformed")
    XCTAssertTrue(blocked.labels.contains(L10n.string(.linkBlockedTitle, .ja)))
    XCTAssertTrue(
      blocked.labels.contains(L10n.string(.linkBlockedMalformed, .ja)),
      "不正形式の理由文が出る: \(blocked.labels)")
    XCTAssertEqual(blocked.targetText, malformedRaw, "ブロックシートの対象欄は #L0 を含む元文字列")
  }
}

// MARK: - Helpers

extension EditorLinkHoverTests {
  struct BarePaneFixture {
    let window: OrbeWindowFake
    let group: TabGroup
    let pane: EditorPaneView
  }

  struct AlertSheetContent {
    let labels: [String]
    let targetText: String?
  }

  fileprivate struct UnsafeClickCase {
    let row: Int
    let raw: String
    let escaped: String
    let hoverToken: String
  }

  func makeBareEditorPane(
    root: String, language: Language? = nil
  ) -> BarePaneFixture {
    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 900, height: 540))
    window.isKey = true
    holdUntilTestEnds(window)
    let group = TabGroup(key: root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let faces = group.view
    let pane = faces.editor
    if let language {
      pane.configure(
        translucency: ChromeTranslucency(), localization: LocalizationStore(language: language),
        fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    }
    faces.frame = NSRect(x: 0, y: 0, width: 900, height: 540)
    window.contentView = faces
    faces.show(.editor, animated: false)
    flush(window)
    return BarePaneFixture(window: window, group: group, pane: pane)
  }

  fileprivate func commandClickCodeURL(
    _ rawURL: String, in document: EditorDocument, window: OrbeWindowFake, row: Int = 0
  ) throws {
    let surface = try XCTUnwrap(document.surface as? MetalTextSurface)
    try commandClickCodeURL(rawURL, in: surface, window: window, row: row)
  }

  fileprivate func commandClickCodeURL(
    _ rawURL: String, in surface: MetalTextSurface, window: OrbeWindowFake, row: Int = 0
  ) throws {
    let winPoint = try findWindowPoint(for: rawURL, in: surface, row: row, window: window)
    let view = surface.placeView
    window.pointer = winPoint
    let down = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    )
    let up = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
    )
    view.mouseDown(with: down)
    view.mouseUp(with: up)
  }

  fileprivate func assertCentered(
    row: Int, in document: EditorDocument, context: String,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let ranges = document.surface.viewport.lines
    let first = try XCTUnwrap(
      ranges.first?.lowerBound, "\(context): 可視行が定まっている", file: file, line: line)
    let last = try XCTUnwrap(
      ranges.last?.upperBound, "\(context): 可視行が定まっている", file: file, line: line)
    XCTAssertGreaterThan(
      row, first, "\(context): 上端ではなく中央付近へ送られる (\(first)...\(last))",
      file: file, line: line)
    XCTAssertLessThan(
      row, last, "\(context): 下端ではなく中央付近へ送られる (\(first)...\(last))",
      file: file, line: line)
    let mid = (first + last) / 2
    XCTAssertLessThanOrEqual(
      abs(mid - row), 2, "\(context): 可視範囲 \(first)...\(last) の中央付近へ送られる",
      file: file, line: line)
  }

  func dismissAlertSheet(
    on window: OrbeWindowFake, context: String,
    returnCode: NSApplication.ModalResponse = .alertFirstButtonReturn
  ) throws -> AlertSheetContent {
    let sheet = try XCTUnwrap(window.attachedSheet, "シートが提示される: \(context)")
    var labels: [String] = []
    var targetText: String?
    if let content = sheet.contentView {
      collectAlertContent(in: content, labels: &labels, targetText: &targetText)
    }
    window.endSheet(sheet, returnCode: returnCode)
    XCTAssertNil(window.attachedSheet)
    return AlertSheetContent(labels: labels, targetText: targetText)
  }

  private func collectAlertContent(
    in view: NSView, labels: inout [String], targetText: inout String?
  ) {
    if let field = view as? NSTextField, !field.stringValue.isEmpty {
      labels.append(field.stringValue)
    } else if let textView = view as? NSTextView, !textView.string.isEmpty {
      targetText = textView.string
    }
    for sub in view.subviews {
      collectAlertContent(in: sub, labels: &labels, targetText: &targetText)
    }
  }
}
