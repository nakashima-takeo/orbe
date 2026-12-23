import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 開いているファイルの右クリックのメニュー——⌘P の一覧の行と、上のバーの今のファイルのボタンに、同じメニューが出る。項目は
/// ファイルの状態で決まる。まとめて閉じる対象は右クリックした時点の文書で、未保存があれば確認を 1 回だけ出す。
///
/// 壊れると何が起きるか。「ほかのファイルを閉じる」が、右クリックの後に開いた文書まで閉じる。未保存の文書の数だけ確認が続く。
/// キャンセルしたのに一部が閉じる。保存に失敗した文書の編集が失われる。一覧の見出しを右クリックすると、一覧が閉じて本文の
/// メニューが出る。
@MainActor
final class EditorOpenFilesMenuTests: OrbeTestCase {
  @MainActor
  private struct Hosted {
    let repo: TempGitRepo
    let tab: WorkspaceTab
    let window: OrbeWindowFake
    var pane: EditorPaneView { tab.group.view.editor }
    var session: EditorSession { tab.group.editor }
    /// 開いている文書の名前（最近使った順）。
    var names: [String] { session.documents.map(\.url.lastPathComponent) }

    func document(_ name: String) throws -> EditorDocument {
      try XCTUnwrap(session.documents.first { $0.url.lastPathComponent == name })
    }
  }

  /// リポジトリの根に `names` のファイルを作って順に開いた面（`a.txt` だけがコミット済み）。
  private func host(_ names: [String]) throws -> Hosted {
    let repo = try TempGitRepo()
    let tab = WorkspaceTab.alone(cwd: repo.root, editorSurfaces: EditorSurfaces(queriesRoot: nil))
    let window = try XCTUnwrap(hostEditor(tab, width: 1000, height: 600) as? OrbeWindowFake)
    let hosted = Hosted(repo: repo, tab: tab, window: window)
    showInJapanese(hosted.pane)
    for name in names { try open(name, hosted) }
    hosted.session.selectScreen(.files)
    return hosted
  }

  private func open(_ name: String, as mode: EditorSession.OpenMode = .pinned, _ hosted: Hosted)
    throws
  {
    if name != "a.txt" { try hosted.repo.write(name, "x\n") }
    try hosted.session.open(hosted.repo.url(name), as: mode)
  }

  /// ⌘P の一覧の、文書 `name` の行のメニュー。
  private func menu(_ hosted: Hosted, _ name: String) throws -> NSMenu {
    if !hosted.pane.itemList.isOpen { hosted.pane.toggleItemList() }
    let list = hosted.pane.itemList.list.list
    // 先頭の行は見出し。
    pumpMain(until: { list.rowCount == hosted.names.count + 1 }, "一覧に今の文書が並ぶ")
    let row = try XCTUnwrap(hosted.names.firstIndex(of: name)) + 1
    let point = NSPoint(x: 40, y: (CGFloat(row) + 0.5) * Theme.Layout.editorItemListRow)
    return try XCTUnwrap(rightClick(list, at: point), "メニューが出る")
  }

  private func edit(_ name: String, _ hosted: Hosted) throws {
    try hosted.document(name).surface.placeView.perform(Selector(("insertText:")), with: "edit ")
  }

  private func saved(_ name: String, _ hosted: Hosted) throws -> String {
    try String(contentsOf: hosted.repo.url(name), encoding: .utf8)
  }

  private var copying: [String] {
    [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title)
  }
  private var closing: [String] {
    [.editorOpenFilesCloseFile, .editorMenuCloseOthers, .editorMenuCloseAll].map(title)
  }

  // MARK: - 並ぶ項目

  /// 「ほか」は 2 つ以上開いているときだけ、「開いたままにする」は仮の文書だけ、「差分を開く」は変更のあるファイルだけ、
  /// 「Finder に表示」は実体があるときだけ、相対パスは根の下だけ。
  func testTheItemsDependOnTheFile() throws {
    let hosted = try host(["a.txt"])
    let reveal = title(.editorMenuRevealInFinder)
    XCTAssertEqual(
      groups(try menu(hosted, "a.txt")),
      [[.editorOpenFilesCloseFile, .editorMenuCloseAll].map(title), [reveal], copying],
      "1 つだけ開いた、変更の無いファイル")

    try open("new.txt", as: .preview, hosted)
    pumpMain(
      until: { hosted.pane.tree.status?.entries["new.txt"] != nil }, "git の状態が届く")
    let preview = try menu(hosted, "new.txt")
    let selection = hosted.pane.itemList.selection
    _ = try menu(hosted, "a.txt")
    XCTAssertEqual(hosted.pane.itemList.selection, selection, "選択は動かない")
    XCTAssertEqual(
      groups(preview),
      [
        closing, [title(.editorOpenFilesKeepOpen), title(.editorMenuOpenDiff), reveal], copying,
      ], "変更のある仮の文書")
    try choose(.editorOpenFilesKeepOpen, in: preview)
    XCTAssertNil(hosted.session.preview)

    let outside = try caseFile("outside.txt", "o\n")
    try hosted.session.open(outside, as: .pinned)
    XCTAssertEqual(
      groups(try menu(hosted, "outside.txt")), [closing, [reveal], [title(.editorMenuCopyPath)]],
      "根の外")
    try FileManager.default.removeItem(at: outside)
    XCTAssertEqual(
      groups(try menu(hosted, "outside.txt")), [closing, [title(.editorMenuCopyPath)]], "実体が無い")
  }

  /// 上のバーでは、Files の画面の今のファイルのボタンの上でだけ、一覧の行と同じメニューが出る。
  func testTheBarOffersTheMenuOnlyOnTheCurrentFilesButton() throws {
    let hosted = try host(["a.txt", "b.txt"])
    pumpMain(until: { (hosted.pane.itemButtonFrame?.width ?? 0) > 0 }, "ボタンの枠が測れる")
    let button = try XCTUnwrap(hosted.pane.itemButtonFrame)
    let center = NSPoint(x: button.midX, y: button.midY)
    let menu = try XCTUnwrap(rightClick(hosted.pane.barHost, at: center), "メニューが出る")
    XCTAssertEqual(groups(menu), groups(try self.menu(hosted, "b.txt")))
    try choose(.editorMenuCopyRelativePath, in: menu)
    XCTAssertEqual(AppPasteboard.current.string(forType: .string), "b.txt")

    XCTAssertNil(
      rightClick(hosted.pane.barHost, at: NSPoint(x: button.maxX + 10, y: button.midY)), "ボタンの外")
    hosted.pane.switchScreen(.changes)
    XCTAssertNil(rightClick(hosted.pane.barHost, at: center), "Changes の画面")
  }

  /// ⌘P の一覧の、メニューの出ない所（見出し・下の案内・詳細の行）の右クリックは、後ろの本文へ届かない。
  func testARightClickWithoutAMenuDoesNotReachTheBodyBehindTheList() throws {
    let hosted = try host(["a.txt", "b.txt"])
    let pane = hosted.pane
    placeOffscreen(hosted.window)
    pane.toggleItemList()
    flush(hosted.window)
    let behind = RightClickCounter(frame: pane.belowBar.bounds)
    pane.belowBar.addSubview(behind, positioned: .below, relativeTo: pane.itemListHost)
    let list = pane.itemList.list.list
    let panel = pane.itemListRect
    let row = Theme.Layout.editorItemListRow
    let press = { (point: NSPoint, view: NSView) in
      try self.deliverRightClick(at: view.convert(point, to: nil), in: hosted.window)
    }

    try press(NSPoint(x: 40, y: row / 2), list)
    try press(
      NSPoint(x: panel.midX, y: panel.maxY - Theme.Layout.editorItemListFooter / 2), pane)
    pane.itemList.perform(.right)
    XCTAssertNotNil(pane.itemList.detail, "前提: 詳細に入った")
    try press(NSPoint(x: 40, y: row * 1.5), list)
    XCTAssertEqual(behind.count, 0)
    XCTAssertTrue(pane.itemList.isOpen)

    try press(NSPoint(x: panel.maxX + 40, y: panel.midY), pane)
    XCTAssertEqual(behind.count, 1, "一覧の外の右クリックは届く")
    XCTAssertFalse(pane.itemList.isOpen)
  }

  // MARK: - まとめて閉じる

  /// 未保存が 2 つあっても確認は 1 回で、キャンセルなら 1 つも閉じず、保存なら全部を保存して閉じる。右クリックの後に開いた
  /// 文書は「ほか」にも「すべて」にも入らない。
  func testClosingSeveralFilesAsksOnceAndLeavesTheFilesOpenedLater() throws {
    let hosted = try host(["a.txt", "b.txt", "c.txt"])
    try edit("a.txt", hosted)
    try edit("b.txt", hosted)
    let menu = try menu(hosted, "c.txt")
    try open("later.txt", hosted)

    try choose(.editorMenuCloseOthers, in: menu)
    hosted.window.endSheet(
      try XCTUnwrap(hosted.window.attachedSheet, "確認が出る"), returnCode: .alertThirdButtonReturn)
    XCTAssertNil(hosted.window.attachedSheet, "確認は 1 回")
    XCTAssertEqual(hosted.names, ["later.txt", "c.txt", "b.txt", "a.txt"], "キャンセル")

    try choose(.editorMenuCloseOthers, in: menu)
    hosted.window.endSheet(
      try XCTUnwrap(hosted.window.attachedSheet, "確認が出る"), returnCode: .alertFirstButtonReturn)
    XCTAssertNil(hosted.window.attachedSheet, "確認は 1 回")
    XCTAssertEqual(hosted.names, ["later.txt", "c.txt"], "保存して閉じる")
    XCTAssertEqual(try saved("a.txt", hosted), "edit one\n")
    XCTAssertEqual(try saved("b.txt", hosted), "edit x\n")

    try choose(.editorMenuCloseAll, in: menu)
    XCTAssertNil(hosted.window.attachedSheet, "未保存が無ければ確認しない")
    XCTAssertEqual(hosted.names, ["later.txt"], "すべて")
  }

  /// 保存を選んでも、外で書き換わっていて保存できない文書が 1 つでもあれば、保存できた文書も含めて 1 つも閉じない。
  func testNothingClosesWhenOneOfTheFilesCannotBeSaved() throws {
    let hosted = try host(["a.txt", "b.txt", "c.txt"])
    try edit("a.txt", hosted)
    try edit("b.txt", hosted)
    let menu = try menu(hosted, "c.txt")
    try hosted.repo.write("a.txt", "outside\n")

    try choose(.editorMenuCloseAll, in: menu)
    hosted.window.endSheet(
      try XCTUnwrap(hosted.window.attachedSheet, "確認が出る"), returnCode: .alertFirstButtonReturn)
    XCTAssertEqual(hosted.names, ["c.txt", "b.txt", "a.txt"])
    XCTAssertEqual(try saved("a.txt", hosted), "outside\n")
    XCTAssertTrue(try hosted.document("a.txt").isDirty, "編集は残る")
  }
}

/// 届いた右クリックを数えて、そこで終える view。
private final class RightClickCounter: NSView {
  private(set) var count = 0
  override func rightMouseDown(with event: NSEvent) { count += 1 }
}
