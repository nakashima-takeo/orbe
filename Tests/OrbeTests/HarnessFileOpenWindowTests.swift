import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// ログからファイルを開く操作を、実 `WindowController` の面の切り替え・行の選択・シートで守る。
///
/// 壊れると何が起きるか。開けないファイルで会話の画面が失われる。作業場所の外のファイルが確認なしで開く。Markdown への
/// 行を指したリンクを押しても、指した行が見えない。変わった所や、リンクの指す見出しを、開いた文書の中で探すことになる。
@MainActor
final class HarnessFileOpenWindowTests: OrbeTestCase {
  private struct Fixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let tab: WorkspaceTab
    let cwd: URL
    var pane: EditorPaneView { tab.group.view.editor }

    @MainActor
    func open(_ path: String, _ position: HarnessFileOpenRequest.Position? = nil) {
      tab.harnessBody?.hostView.streamModel?.actions.onOpenFile(
        HarnessFileOpenRequest(path: path, position: position), cwd.path)
    }
  }

  private func makeFixture(cwd folder: URL? = nil) throws -> Fixture {
    let cwd = folder ?? TestScratch.caseDir.appendingPathComponent("work", isDirectory: true)
    try FileManager.default.createDirectory(at: cwd, withIntermediateDirectories: true)
    AppStatePersistence.save(AppStateFile(preferredLanguage: Language.ja.rawValue))
    let state = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: cwd.path, activeTab: 0, tabs: [.terminal(cwd: cwd.path)])
      ])
    try JSONEncoder().encode(state).write(to: workspacesFile())
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 920, height: 640), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let controller = WindowController(window: window)
    holdUntilTestEnds(window)
    addTeardownBlock {
      MainActor.assumeIsolated {
        controller.finalizeHarnessForTermination()
        nextTurn()
      }
    }
    window.isKey = true
    let opened = try XCTUnwrap(
      controller.openHarnessTab(workspaceIndex: 0, cwd: cwd.path, selects: true))
    let tab = try XCTUnwrap(controller.controlResolveTab(opened.tabId))
    tab.harnessBody?.cancelResumeTask()
    flush(window)
    return Fixture(window: window, controller: controller, tab: tab, cwd: cwd)
  }

  @discardableResult
  private func write(_ text: String, _ name: String, in dir: URL) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }

  private func realPath(_ url: URL) throws -> String {
    let resolved = try XCTUnwrap(realpath(url.path, nil))
    defer { free(resolved) }
    return String(cString: resolved)
  }

  /// 断片の番号ではなく文書の該当行を選び、中央へ送って本文へ焦点を移す。決まらない行ではファイルだけを開く。
  func testDiffLineOpensEditorAtMatchingDocumentLine() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let fx = try makeFixture()
    let lines = (1...200).map { "line \($0)" }
    try write(lines.joined(separator: "\n") + "\n", "a.swift", in: fx.cwd)

    let fragment = lines[118..<123].joined(separator: "\n")
    fx.open("a.swift", .pointed(.diff(number: 2, newText: fragment)))
    flush(fx.window)
    XCTAssertTrue(fx.controller.editorShownTab === fx.tab)
    XCTAssertNil(fx.window.attachedSheet)
    let editor = fx.tab.group.editor
    let document = try XCTUnwrap(editor.activeDocument)
    XCTAssertEqual(editor.screen, .files)
    XCTAssertNil(editor.previewURL, "普通の文書として開く")
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(119), length: 0))
    let visible = document.surface.viewport.lines
    let middle =
      (try XCTUnwrap(visible.first).lowerBound + XCTUnwrap(visible.last).upperBound) / 2
    XCTAssertEqual(Double(middle), 119, accuracy: 2, "該当行が中央にある")
    XCTAssertTrue(fx.window.firstResponder === document.surface.placeView)

    fx.open("a.swift", .pointed(.diff(number: 1, newText: "消えた行")))
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(119), length: 0),
      "行が決まらなければ動かさない")
    fx.open("a.swift", .pointed(.file(.line(3))))
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(2), length: 0))

    fx.open("a.swift", .suggested(.diff(number: 2, newText: fragment)))
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(119), length: 0),
      "Orbe が補った行へも送る")
    fx.open("a.swift", .suggested(.file(.line(60))))
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(59), length: 0))
  }

  private static let markdownLines = (1...200).map { "- 項目 \($0)" }

  /// 今の文書がコード表示で、行 `line`（1 起算）を選び、中央に見せていることを確かめる。
  private func assertCodeForm(
    of name: String, at line: Int, _ fx: Fixture,
    file: StaticString = #filePath, sourceLine: UInt = #line
  ) throws {
    let editor = fx.tab.group.editor
    let document = try XCTUnwrap(editor.activeDocument, file: file, line: sourceLine)
    XCTAssertEqual(document.url.lastPathComponent, name, file: file, line: sourceLine)
    XCTAssertEqual(editor.form(of: document.url), .code, name, file: file, line: sourceLine)
    XCTAssertEqual(
      document.surface.selectedRange,
      NSRange(location: document.text.lineStart(line - 1), length: 0), name,
      file: file, line: sourceLine)
    let visible = document.surface.viewport.lines
    let middle =
      (try XCTUnwrap(visible.first).lowerBound + XCTUnwrap(visible.last).upperBound) / 2
    XCTAssertEqual(
      Double(middle), Double(line - 1), accuracy: 2, "\(name) の該当行が中央にある",
      file: file, line: sourceLine)
    XCTAssertTrue(
      fx.window.firstResponder === document.surface.placeView, name, file: file, line: sourceLine)
  }

  /// 人が指した行が決まる Markdown は、整形表示ではなくコード表示で開いて、その行を見せる。コード表示で開いている文書は、
  /// Orbe が補った行も、コード表示のまま見せる。
  func testMarkdownWithPointedLineOpensInCodeFormAtLine() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    try bundleRenderedPage()
    let fx = try makeFixture()
    let text = Self.markdownLines.joined(separator: "\n") + "\n"
    try write(text, "lines.md", in: fx.cwd)
    try write(text, "diff.md", in: fx.cwd)

    fx.open("lines.md", .pointed(.file(.line(120))))
    flush(fx.window)
    try assertCodeForm(of: "lines.md", at: 120, fx)

    let fragment = Self.markdownLines[118..<123].joined(separator: "\n")
    fx.open("diff.md", .pointed(.diff(number: 2, newText: fragment)))
    flush(fx.window)
    try assertCodeForm(of: "diff.md", at: 120, fx)

    fx.open("lines.md", .suggested(.file(.line(60))))
    flush(fx.window)
    try assertCodeForm(of: "lines.md", at: 60, fx)
  }

  /// 行が決まらない Markdown は整形表示で開く。整形表示で読んでいる文書も、人が行を指して開けばコード表示に替わり、
  /// 読んでいた所ではなくその行を見せる。
  func testRenderedMarkdownSwitchesToCodeFormOnlyWhenLineIsKnown() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    try bundleRenderedPage()
    let fx = try makeFixture()
    try write(Self.markdownLines.joined(separator: "\n") + "\n", "a.md", in: fx.cwd)
    let editor = fx.tab.group.editor

    fx.open("a.md")
    let document = try XCTUnwrap(editor.activeDocument)
    XCTAssertEqual(editor.form(of: document.url), .rendered)
    fx.open("a.md", .pointed(.diff(number: 1, newText: "消えた行")))
    XCTAssertEqual(editor.form(of: document.url), .rendered, "行が決まらなければ見せ方を変えない")

    let rendered = try XCTUnwrap(fx.controller.editorSurfaces.rendered)
    rendered.waitShown(in: fx.tab.group.view.editor)
    let stack = editor.documentStack(of: document)
    let start = stack.place
    try rendered.run("document.scrollingElement.scrollTop = 600")
    pumpMain(until: { stack.place != start }, "読んでいる所が届く")

    fx.open("a.md", .pointed(.file(.line(150))))
    flush(fx.window)
    try assertCodeForm(of: "a.md", at: 150, fx)
  }

  private static let prose: [String] = {
    func words(_ range: ClosedRange<Int>) -> [String] {
      range.flatMap { [String(format: "語%04d", $0), ""] }
    }
    let details = ["<details><summary>折りたたみ</summary>", "", "畳んだ字", "", "</details>", ""]
    return words(1...200) + details + words(201...300)
  }()

  private func proseLine(of word: String) throws -> Int {
    try XCTUnwrap(Self.prose.firstIndex(of: word)) + 1
  }

  private func assertRenderedTop(
    is word: String, _ message: String, _ fx: Fixture,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let document = try XCTUnwrap(fx.tab.group.editor.activeDocument, file: file, line: line)
    XCTAssertEqual(
      fx.tab.group.editor.form(of: document.url), .rendered, message, file: file, line: line)
    let view = try XCTUnwrap(fx.controller.editorSurfaces.rendered, file: file, line: line)
    view.waitShown(in: fx.pane, file: file, line: line)
    let limit = try view.lineHeight() * 2
    var top = Double.infinity
    let isAtTop = try waitUntil(10) {
      top = try view.top(of: word) ?? .infinity
      return abs(top) <= limit
    }
    XCTAssertTrue(isAtTop, "\(message): 「\(word)」は上端から \(top) px", file: file, line: line)
  }

  func testSuggestedLineComesToTheTopOfTheRenderedForm() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    try bundleRenderedPage()
    let fx = try makeFixture()
    try write(Self.prose.joined(separator: "\n"), "a.md", in: fx.cwd)
    func openSuggested(_ word: String) throws {
      fx.open("a.md", .suggested(.file(.line(try proseLine(of: word)))))
      flush(fx.window)
    }

    try openSuggested("語0150")
    try assertRenderedTop(is: "語0150", "新しく開いた文書", fx)

    let view = try XCTUnwrap(fx.controller.editorSurfaces.rendered)
    let serial = try XCTUnwrap(
      view.run("return OrbeView.shown.serial", in: RenderedPage.world) as? Int)
    fx.open("a.md", .suggested(.file(.line(try proseLine(of: "畳んだ字")))))
    try XCTUnwrap(fx.pane.rendered).didReceive(
      "place", ["serial": serial, "line": 1, "column": 1, "shift": 0.0], at: nil)
    try view.waitVisible("畳んだ字")
    try assertRenderedTop(is: "畳んだ字", "見えている文書の折りたたみの中（移る前の位置が遅れて届いた）", fx)

    fx.controller.toggleEditorFace()
    flush(fx.window)
    XCTAssertNil(fx.controller.editorShownTab, "前提: 会話の画面へ戻る")
    try openSuggested("語0050")
    try assertRenderedTop(is: "語0050", "会話の画面から開き直した文書", fx)
  }

  func testSuggestedLineComesToTheTopOfADocumentBorrowedByTheDiff() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    try bundleRenderedPage()
    let repo = try TempGitRepo()
    let text = Self.prose.joined(separator: "\n")
    try repo.write("a.md", text)
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    try repo.write("a.md", "足した段落\n\n" + text)
    let fx = try makeFixture(cwd: URL(fileURLWithPath: repo.root, isDirectory: true))
    fx.controller.toggleEditorFace()
    let diff = try fx.tab.group.editor.openDiff(
      EditorDiff.Key(root: repo.root, path: "a.md", kind: .workingTree))
    fx.tab.group.editor.selectScreen(.changes)
    flush(fx.window)
    pumpMain(until: { diff.placement == .placed }, "前提: 差分が出る")
    fx.controller.toggleEditorFace()
    flush(fx.window)

    let changed = try proseLine(of: "語0150")
    let fragment = Self.prose[(changed - 3)..<(changed + 2)].joined(separator: "\n")
    fx.open("a.md", .suggested(.diff(number: 3, newText: fragment)))
    flush(fx.window)
    try assertRenderedTop(is: "語0150", "差分に面を貸していた文書", fx)
  }

  func testHeadingLinkShowsTheHeadingInTheRenderedForm() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    try bundleRenderedPage()
    let fx = try makeFixture()
    let text = (Self.prose + ["## 表示", ""] + Self.prose).joined(separator: "\n")
    try write(text, "a.md", in: fx.cwd)
    fx.open("a.md", .pointed(.file(.line(41))))
    flush(fx.window)
    try assertCodeForm(of: "a.md", at: 41, fx)

    fx.open("a.md", .heading("%E8%A1%A8%E7%A4%BA"))
    flush(fx.window)
    try assertRenderedTop(is: "表示", "見出し", fx)
  }

  /// 会話から開くのは人の操作なので、書かれている外部の画像が、押さなくても出る。
  func testMarkdownOpenedFromConversationLoadsItsImages() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    try bundleRenderedPage()
    let fx = try makeFixture()
    let server = try ConnectionCounter()
    try write("![図](https://127.0.0.1:\(server.port)/a.png)\n", "a.md", in: fx.cwd)

    fx.open("a.md")
    pumpMain(until: { server.connections > 0 }, timeout: 30, "画像を要求する")
  }

  func testUnopenableFilesKeepConversation() throws {
    let fx = try makeFixture()
    try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: fx.cwd.appendingPathComponent("binary.txt"))
    for path in ["absent.txt", "binary.txt", ""] {
      fx.open(path)
      XCTAssertNil(fx.controller.editorShownTab, path)
      XCTAssertNil(fx.window.attachedSheet, path)
    }

    try write("", "a.webloc", in: fx.cwd)
    fx.open("a.webloc")
    let sheet = try dismissAlertSheet(on: fx.window, context: "転送ファイル")
    XCTAssertTrue(sheet.labels.contains(L10n.string(.linkBlockedTitle, .ja)), "\(sheet.labels)")
    XCTAssertTrue(sheet.labels.contains(L10n.string(.linkBlockedUnsafeFile, .ja)))
    XCTAssertNil(fx.controller.editorShownTab)
  }

  func testOutsideFileOpensOnlyAfterConfirmation() throws {
    try XCTSkipIf(RenderThread.device == nil, "Metal の装置が無い環境では面を作らない")
    let fx = try makeFixture()
    let plain = try write("x\n", "outside.txt", in: TestScratch.caseDir)
    let repository = try TempGitRepo()
    let external = repository.dir.appendingPathComponent("a.txt")

    for (url, message) in [
      (plain, L10n.format(.linkConfirmMessageOutside, .ja, "Orbe")),
      (external, L10n.string(.linkConfirmMessageExternalGitRepo, .ja)),
    ] {
      fx.open(url.path)
      let sheet = try dismissAlertSheet(on: fx.window, context: url.path)
      XCTAssertTrue(sheet.labels.contains(L10n.string(.linkConfirmTitleHarness, .ja)))
      XCTAssertTrue(sheet.labels.contains(message), "\(sheet.labels)")
      XCTAssertEqual(sheet.targetText, try realPath(url), "対象欄は実体のパス")
      XCTAssertNil(fx.controller.editorShownTab, "キャンセルでは会話に留まる")
    }

    fx.open(plain.path)
    _ = try dismissAlertSheet(
      on: fx.window, context: "承認", returnCode: .alertSecondButtonReturn)
    XCTAssertTrue(fx.controller.editorShownTab === fx.tab)
    XCTAssertEqual(
      fx.tab.group.editor.activeDocument?.url.lastPathComponent, "outside.txt")
  }
}
