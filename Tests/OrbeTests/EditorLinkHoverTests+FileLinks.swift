import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// エディター面のコード本文での `file://` リンク（`⌘` ホバープレビュー・`⌘` クリックでの安全判定と
/// Orbe エディター内オープン・行ジャンプ・ワークスペース外／symlink／日本語／`%20`・diff 画面遷移・
/// 確認／ブロックシートのタイトルと防御）を守る。
extension EditorLinkHoverTests {
  /// コード本文中の `file://` に `⌘` ホバーするとファイル名強調・不可視文字警告がプレビューへ届き、
  /// 仮の文書上から `⌘` クリックすると参照元の仮文書を失わずに普通の文書として開き、行指定で中央へ送る。
  func testCodeBodyFileURLHoverClickAndLineJump() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let dir = TestScratch.caseDir.appendingPathComponent("ws-jump", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let target = dir.appendingPathComponent("target.swift")
    let targetBody = (1...80).map { "line \($0)" }.joined(separator: "\r\n") + "\r\n"
    try targetBody.write(to: target, atomically: true, encoding: .utf8)

    let singleURL = "file://\(target.path)#L45"
    let spoofURL = "file://\(dir.path)/\u{202E}hidden.txt"
    let source = dir.appendingPathComponent("plan.md")
    try "参照 \(singleURL)\n偽装 \(spoofURL)\n".write(to: source, atomically: true, encoding: .utf8)

    let fx = makeBareEditorPane(root: dir.path)
    let sourceDoc = try fx.group.editor.open(source, as: .preview)
    fx.pane.sessionDidChange()
    flush(fx.window)
    XCTAssertEqual(fx.group.editor.previewURL, sourceDoc.url, "前提: 参照元は仮の文書")

    // 1. file:// の ⌘ ホバーでファイル名主色強調、不可視文字入りで警告表示が出る。
    try hoverCodeURL(singleURL, in: sourceDoc, window: fx.window)
    let overlay = try XCTUnwrap(fx.pane.linkHover)
    let normalDisplay = try XCTUnwrap(overlay.model.display)
    XCTAssertFalse(normalDisplay.hasUnsafe)
    XCTAssertTrue(
      normalDisplay.runs.contains { $0.text == "target.swift" && $0.tone == .primary },
      "file:// ホバーでファイル名が主色強調される")

    try hoverCodeURL(spoofURL, in: sourceDoc, window: fx.window, row: 1)
    let unsafeDisplay = try XCTUnwrap(overlay.model.display)
    XCTAssertTrue(unsafeDisplay.hasUnsafe, "不可視文字入り file:// で警告が立つ")
    XCTAssertTrue(unsafeDisplay.runs.contains { $0.text == "\\u{202E}" && $0.tone == .unsafe })

    // 2. 実 MetalTextView 経由で ⌘ クリックするとホバーが消え、普通の文書として開いて #L45 へ飛ぶ。
    try commandClickCodeURL(singleURL, in: sourceDoc, window: fx.window)
    flush(fx.window)
    XCTAssertNil(visibleHoverText(fx.pane), "クリック発火でホバーが即消去される")
    let opened = try XCTUnwrap(fx.group.editor.activeDocument)
    XCTAssertEqual(opened.url, target.resolvingSymlinksInPath())
    XCTAssertEqual(fx.group.editor.screen, .files)
    XCTAssertEqual(fx.group.editor.previewURL, sourceDoc.url, "参照元の仮の文書は閉じず、リンク先は普通の文書")
    XCTAssertEqual(fx.group.editor.documents.count, 2)
    XCTAssertEqual(fx.pane.tree.selected, "target.swift")
    XCTAssertTrue(fx.window.firstResponder === opened.surface.placeView, "本文へ焦点が移る")
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: opened.text.lineStart(44), length: 0))
    XCTAssertTrue(
      opened.surface.viewport.lines.contains { $0.contains(44) }, "45 行目が可視範囲へ送られる")

    // 3. 範囲指定（CRLF の \r を含まない行末まで選択）と行数超過の最終行丸め。
    fx.pane.openLink("file://\(target.path)#L10-L12")
    let rangeStart = opened.text.lineStart(9)
    let rangeEnd = NSMaxRange(opened.text.contentRange(ofRow: 11))
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: rangeStart, length: rangeEnd - rangeStart))
    XCTAssertEqual(
      opened.text.substring(opened.surface.selectedRange), "line 10\r\nline 11\r\nline 12")

    fx.pane.openLink("file://\(target.path)#L99999")
    let lastRow = opened.text.lineCount - 1
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: opened.text.lineStart(lastRow), length: 0))
  }

  /// ワークスペース外・symlink・日本語・`%20` 空白のテキストファイルが開き、重複せず、UTF-8 不正では面が変わらない。
  func testFileURLOutsideWorkspaceSymlinkUnicodeAndNonUTF8() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let ws = TestScratch.caseDir.appendingPathComponent("ws-root", isDirectory: true)
    let outside = TestScratch.caseDir.appendingPathComponent("outside-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

    let insideFile = ws.appendingPathComponent("inside.txt")
    let outsideFile = outside.appendingPathComponent("external.txt")
    let symlink = ws.appendingPathComponent("link-to-inside.txt")
    let japanese = ws.appendingPathComponent("設計書.md")
    let spaced = ws.appendingPathComponent("my notes.txt")
    let invalidUTF8 = ws.appendingPathComponent("broken.txt")

    try "inside\n".write(to: insideFile, atomically: true, encoding: .utf8)
    try "outside\n".write(to: outsideFile, atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: insideFile)
    try "日本語\n".write(to: japanese, atomically: true, encoding: .utf8)
    try "spaced\n".write(to: spaced, atomically: true, encoding: .utf8)
    try Data([0xFF, 0xFE, 0x80, 0x81]).write(to: invalidUTF8)

    let fx = makeBareEditorPane(root: ws.path)

    // ワークスペース内ファイルを開き、次に同じ実体を指す symlink を開いても文書が重複しない。
    fx.pane.openLink("file://\(insideFile.path)")
    XCTAssertEqual(fx.pane.tree.selected, "inside.txt")
    fx.pane.openLink("file://\(symlink.path)")
    XCTAssertEqual(fx.group.editor.documents.count, 1, "symlink 経由でも同一文書にまとまる")

    // ワークスペース外のファイルはツリー選択が解除されて開く。
    fx.pane.openLink("file://\(outsideFile.path)")
    XCTAssertEqual(fx.group.editor.activeURL, outsideFile.resolvingSymlinksInPath())
    XCTAssertNil(fx.pane.tree.selected, "ワークスペース外ではツリー選択を解除する")

    // 日本語パス・%20 空白パスが開く。
    fx.pane.openLink("file://\(japanese.path)")
    XCTAssertEqual(fx.group.editor.activeURL, japanese.resolvingSymlinksInPath())
    let encodedSpaced = spaced.path.replacingOccurrences(of: " ", with: "%20")
    fx.pane.openLink("file://\(encodedSpaced)")
    XCTAssertEqual(fx.group.editor.activeURL, spaced.resolvingSymlinksInPath())

    // UTF-8 として読めないテキストファイルでは今の文書を変えない。
    let before = fx.group.editor.activeURL
    fx.pane.openLink("file://\(invalidUTF8.path)")
    XCTAssertEqual(fx.group.editor.activeURL, before, "読めないファイルでは面を変えない")
  }

  /// Changes（diff）画面のコード本文からテキスト `file://` を `⌘` クリックすると Files 画面へ遷移して開く。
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
    fx.pane.sessionDidChange()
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

  /// 確認対象は「エディターのリンクを開きますか？」の確認シート、危険・不正・不可視文字はブロックシートを提示する。
  func testEditorLinkConfirmAndBlockSheetsShowExpectedTitles() throws {
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let dir = TestScratch.caseDir.appendingPathComponent("ws-sheets", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let zip = dir.appendingPathComponent("archive.zip")
    let workspace = dir.appendingPathComponent("evil.code-workspace")
    let text = dir.appendingPathComponent("notes.txt")
    let image = dir.appendingPathComponent("pic.png")
    let app = dir.appendingPathComponent("Fake.app", isDirectory: true)
    try Data([0x50, 0x4B, 0x00, 0x01]).write(to: zip)
    try Data("{}".utf8).write(to: workspace)
    try Data("ok\n".utf8).write(to: text)
    try Data([0x89, 0x50, 0x4E, 0x47, 0x00]).write(to: image)
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

    let fx = makeBareEditorPane(root: dir.path)
    fx.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())

    for confirmURL in ["file://\(zip.path)", "file://\(workspace.path)"] {
      fx.pane.openLink(confirmURL)
      let texts = try dismissSheetTexts(on: fx.window, context: confirmURL)
      XCTAssertTrue(
        texts.contains(L10n.string(.linkConfirmTitleEditor, .ja)),
        "\(confirmURL) でエディター確認タイトルが出る: \(texts)")
    }

    let blockedURLs = [
      "file://\(text.path)\u{202E}",
      "https://example.com/\u{200B}spoof",
      "file://other-host.local\(text.path)",
      "file://\(dir.path)/absent.txt",
      "file://\(app.path)",
      "file://\(text.path)?x=1",
      "file://\(text.path)#section",
      "file://\(text.path)#L0",
      "file://\(text.path)#L20-L10",
      "file://\(image.path)#L10",
    ]
    for blockedURL in blockedURLs {
      fx.pane.openLink(blockedURL)
      let texts = try dismissSheetTexts(on: fx.window, context: blockedURL)
      XCTAssertTrue(
        texts.contains(L10n.string(.linkBlockedTitle, .ja)),
        "\(blockedURL) でブロックタイトルが出る: \(texts)")
    }
  }
}

// MARK: - Helpers

extension EditorLinkHoverTests {
  fileprivate struct BarePaneFixture {
    let window: OrbeWindowFake
    let group: TabGroup
    let pane: EditorPaneView
  }

  fileprivate func makeBareEditorPane(root: String) -> BarePaneFixture {
    let window = OrbeWindowFake()
    window.setContentSize(NSSize(width: 900, height: 540))
    window.isKey = true
    holdUntilTestEnds(window)
    let group = TabGroup(key: root)
    let faces = group.view
    let pane = faces.editor
    faces.frame = NSRect(x: 0, y: 0, width: 900, height: 540)
    window.contentView = faces
    faces.show(.editor, animated: false)
    pane.sessionDidChange()
    flush(window)
    return BarePaneFixture(window: window, group: group, pane: pane)
  }

  fileprivate func hoverCodeURL(
    _ rawURL: String, in document: EditorDocument, window: OrbeWindowFake, row: Int
  ) throws {
    let surface = try XCTUnwrap(document.surface as? MetalTextSurface)
    let winPoint = try findWindowPoint(for: rawURL, in: surface, row: row, window: window)
    window.pointer = winPoint
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .mouseMoved, location: winPoint, modifierFlags: [.command], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
    )
    surface.placeView.mouseMoved(with: event)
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

  fileprivate func findWindowPoint(
    for rawURL: String, in surface: MetalTextSurface, row: Int, window: OrbeWindowFake
  ) throws -> NSPoint {
    let view = surface.placeView
    XCTAssertTrue(window.makeFirstResponder(view), "前提: テキスト面へフォーカスを移せる")
    surface.flush()
    let y =
      surface.topInset
      + CGFloat(surface.rows.y(ofLine: row) - surface.scrollPosition.y)
      + surface.config.lineHeight / 2
    let startX = surface.surfaceLayout.column + 2
    var localPoint: CGPoint?
    for step in 0..<120 {
      let candidate = CGPoint(x: startX + CGFloat(step) * 6, y: y)
      if surface.link(at: candidate)?.raw == rawURL {
        localPoint = candidate
        break
      }
    }
    let found = try XCTUnwrap(localPoint, "前提: 本文中の URL 座標が見つかる: \(rawURL)")
    let origin = surface.place?.origin(of: surface) ?? .zero
    return view.convert(CGPoint(x: found.x + origin.x, y: found.y + origin.y), to: nil)
  }

  fileprivate func dismissSheetTexts(on window: OrbeWindowFake, context: String) throws -> [String]
  {
    let sheet = try XCTUnwrap(window.attachedSheet, "シートが提示される: \(context)")
    var texts: [String] = []
    if let content = sheet.contentView {
      collectStrings(in: content, into: &texts)
    }
    window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
    XCTAssertNil(window.attachedSheet)
    return texts
  }

  private func collectStrings(in view: NSView, into out: inout [String]) {
    if let field = view as? NSTextField, !field.stringValue.isEmpty {
      out.append(field.stringValue)
    }
    for sub in view.subviews { collectStrings(in: sub, into: &out) }
  }
}
