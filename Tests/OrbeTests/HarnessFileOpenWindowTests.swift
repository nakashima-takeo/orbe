import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// ログからファイルを開く操作を、実 `WindowController` の面の切り替え・行の選択・シートで守る。
///
/// 壊れると何が起きるか。開けないファイルで会話の画面が失われる。作業場所の外のファイルが確認なしで開く。
@MainActor
final class HarnessFileOpenWindowTests: OrbeTestCase {
  private struct Fixture {
    let window: OrbeWindowFake
    let controller: WindowController
    let tab: WorkspaceTab
    let cwd: URL

    @MainActor
    func open(_ path: String, _ position: HarnessFileOpenRequest.Position? = nil) {
      tab.harnessBody?.hostView.streamModel?.actions.onOpenFile(
        HarnessFileOpenRequest(path: path, position: position), cwd.path)
    }
  }

  private func makeFixture() throws -> Fixture {
    let cwd = TestScratch.caseDir.appendingPathComponent("work", isDirectory: true)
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
    fx.open("a.swift", .diffLine(number: 2, newText: fragment))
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

    fx.open("a.swift", .diffLine(number: 1, newText: "消えた行"))
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(119), length: 0),
      "行が決まらなければ動かさない")
    fx.open("a.swift", .lines(.line(3)))
    XCTAssertEqual(
      document.surface.selectedRange, NSRange(location: document.text.lineStart(2), length: 0))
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
