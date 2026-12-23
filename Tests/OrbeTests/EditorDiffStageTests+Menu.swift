import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 差分の右クリックのメニュー——項目は押した行と差分の種類で決まり、コピー・行番号・ステージ・破棄は、右クリックした行か、
/// 番号で選んだ行に効く。右クリックの後に中身が変わっていれば、何も書かない。
///
/// 壊れると何が起きるか。見えている行と違う行がステージされるか、破棄されて戻せない。選んだ 3 行だけのつもりで、かたまり
/// 全部を破棄する。フォーカスのある別のファイルの変更が消える。エージェントに渡した行番号が、隣の行を指す。
extension EditorDiffStageTests {
  // MARK: - 並ぶ項目

  /// ステージと破棄は変更した行だけに、カットとペーストは編集できる差分の今の本文の行だけに出る。
  func testMenuItemsDependOnThePressedLineAndTheDiff() throws {
    try write("a.txt") { $0[3] = "EDIT 3" }
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let list = try openAllChangesPane(pane, path: "a.txt").list
    let editing = [.menuCut, .menuCopy, .menuPaste, .editorMenuCopyPathWithLine].map(title)
    let reading = [.menuCopy, .editorMenuCopyPathWithLine].map(title)
    let opening = [.editorMenuOpenFile, .editorMenuEnterReferenceInTerminal].map(title)
    let (stage, unstage, discard) = (
      title(.editorScmStage), title(.editorScmUnstage), title(.editorScmDiscard)
    )

    XCTAssertEqual(
      groups(try menu(list, "a.txt", .document(3))), [editing, [stage] + opening, [discard]],
      "足した行")
    XCTAssertEqual(
      groups(try menu(list, "a.txt", .inserted(source: 0, line: 3))),
      [reading, [stage] + opening, [discard]], "消した行")
    XCTAssertEqual(
      groups(try menu(list, "a.txt", .document(5))), [editing, opening], "変更の無い行")

    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let staged = try open(key("a.txt", .staged), in: tab)
    XCTAssertEqual(
      groups(try menu(staged, "a.txt", .document(3))), [reading, [unstage] + opening],
      "ステージ済みの差分")

    let parent = repo.head()
    XCTAssertTrue(repo.git(["commit", "-qm", "edit"]).isSuccess)
    let oid = repo.head()
    pumpMain(until: { pane.scm.graph?.commits.first?.oid == oid }, "グラフにコミットが出る")
    let commit = EditorDiff.CommitDiff(
      oid: oid, parent: parent, originalPath: nil, origin: .changes)
    let committed = try open(key("a.txt", .commit(commit)), in: tab)
    XCTAssertEqual(
      groups(try menu(committed, "a.txt", .document(3))), [reading, opening], "コミットの差分")
  }

  /// 見出しのメニューは、ファイルのステージ状態に合う項目を出し、押した見出しのファイルに効く。焦点も、差分の中の
  /// キー入力の行き先（別のファイル）も動かない。
  func testTheHeaderMenuActsOnItsFileWithoutMovingTheFocus() throws {
    try commitSecondFile()
    try write("a.txt") { $0[3] = "EDIT 3" }
    try write("b.txt") { $0[3] = "STAGED 3" }
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    try write("b.txt") {
      $0[3] = "STAGED 3"
      $0[8] = "EDIT 8"
    }
    let (tab, window) = makeTab(height: 900)
    let pane = tab.group.view.editor
    let list = try openTwoFiles(pane)
    _ = try menu(list, "a.txt", .document(3))
    let focused = pane.scmList.list
    XCTAssertTrue(window.makeFirstResponder(focused))
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(stack.place.keySurface)

    let menu = try headerMenu(list, "b.txt")
    XCTAssertEqual(
      groups(menu),
      [
        [
          .editorScmStage, .editorScmUnstage, .editorMenuOpenFile,
          .editorMenuEnterReferenceInTerminal, .editorMenuRevealInFinder,
        ].map(title), [.editorMenuCopyPath, .editorMenuCopyRelativePath].map(title),
        [title(.editorScmDiscard)],
      ], "一部ステージ済み")
    XCTAssertTrue(window.firstResponder === focused, "焦点は左の列のまま")
    XCTAssertTrue(stack.place.keySurface === surface, "差分の中のキー入力の行き先は a.txt のまま")

    try choose(.editorScmDiscard, in: menu)
    XCTAssertEqual(work("b.txt", 8), "EDIT 8", "確かめるまで破棄しない")
    pane.confirm.confirm()
    pumpMain(until: { self.work("b.txt", 8) == "line 8" }, "b.txt が index の版へ戻る")
    XCTAssertEqual(work("b.txt", 3), "STAGED 3", "ステージ済みの変更は残る")
    XCTAssertEqual(work("a.txt", 3), "EDIT 3", "キー入力の行き先の a.txt は変わらない")
  }

  // MARK: - 対象

  /// 焦点が別のファイルにあっても、押したファイルの、押した行を含むかたまりだけを破棄する。
  func testTheMenuActsOnThePressedFileWhileAnotherHasTheFocus() throws {
    try commitSecondFile()
    try write("a.txt") { $0[3] = "EDIT 3" }
    try write("b.txt") {
      $0[3] = "EDIT 3"
      $0[8] = "EDIT 8"
    }
    let (tab, _) = makeTab(height: 900)
    let pane = tab.group.view.editor
    let list = try openTwoFiles(pane)
    _ = try menu(list, "a.txt", .document(3))

    let menu = try menu(list, "b.txt", .document(3))
    XCTAssertEqual(try reference(menu), "b.txt:4")
    try choose(.editorScmDiscard, in: menu)
    XCTAssertEqual(work("b.txt", 3), "EDIT 3", "確かめるまで破棄しない")
    pane.confirm.confirm()
    pumpMain(until: { self.work("b.txt", 3) == "line 3" }, "押した行が戻る")
    XCTAssertEqual(work("b.txt", 8), "EDIT 8", "別のかたまりは残る")
    XCTAssertEqual(work("a.txt", 3), "EDIT 3", "焦点のある a.txt は変わらない")
  }

  /// 左右の差分では、押した側の行が対象になる。左の消した行の行番号は、その次に並ぶ今の行の番号。
  func testBothSidesOfASplitDiffActOnThePressedLine() throws {
    try write("a.txt") {
      $0.insert("NEW", at: 9)
      $0.remove(at: 3)
    }
    let (tab, _) = makeTab(width: 1280)
    let pane = tab.group.view.editor
    let list = try openAllChangesPane(pane, path: "a.txt", waitForSide: true).list

    let right = try menu(list, "a.txt", .document(8))
    XCTAssertEqual(try copied(right), "NEW")
    XCTAssertEqual(try reference(right), "a.txt:9")

    let left = try menu(list, "a.txt", .document(3), onOldSide: true)
    XCTAssertEqual(try copied(left), "line 3")
    XCTAssertEqual(try reference(left), "a.txt:4", "次に並ぶ line 4 の行の番号")
    try choose(.editorScmStage, in: left)
    pumpMain(until: { !self.index("a.txt").contains("line 3") }, "消した行だけがステージされる")
    XCTAssertFalse(index("a.txt").contains("NEW"), "右の足した行はステージされない")
  }

  /// ステージ済みの削除と同じ所に、まだステージしていない行を足した差分でも、消した行の行番号は次に並ぶ今の行（足した行）の番号。
  func testARemovedLineIsNumberedByTheNextLineEvenWhereLinesWereAdded() throws {
    try write("a.txt") { $0.remove(at: 3) }
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try write("a.txt") { $0[3] = "NEW" }
    let (tab, _) = makeTab(width: 1280)
    let list = try openAllChangesPane(tab.group.view.editor, path: "a.txt", waitForSide: true).list
    let removed = try menu(list, "a.txt", .document(3), onOldSide: true)
    XCTAssertEqual(try copied(removed), "line 3")
    XCTAssertEqual(try reference(removed), "a.txt:4")
  }

  /// 番号で選んだ行の中を押すと、本文の選択が重なっていても、番号で選んだ行だけに効く。外を押すと、押した行を含むかたまりに
  /// 効く。どちらでも番号の選択は残る。
  func testTheLinesSelectedByNumberTakePrecedence() throws {
    try write("a.txt") {
      for line in 2...6 { $0[line] = "EDIT \(line)" }
      $0[9] = "EDIT 9"
    }
    let (tab, _) = makeTab(width: 1280)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt", waitForSide: true)
    let list = opened.list
    let right = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    let text = try XCTUnwrap(right.currentContent?.text)
    right.selectedRange = NSRange(
      location: text.lineStart(3), length: text.lineStart(8) - text.lineStart(3))
    for line in 2...4 {
      opened.diff.surface(
        right,
        didSelectNumbers: .toggle(.document(line), group: DiffStageBucket.unstaged.rawValue))
    }
    XCTAssertGreaterThan(right.selectedRange.length, 0, "前提: 本文の選択が残っている")

    let selected = try menu(list, "a.txt", .document(3))
    XCTAssertEqual(
      groups(selected),
      [
        [.menuCut, .menuCopy, .menuPaste, .editorMenuCopyPathWithLine].map(title),
        [L10n.format(.editorDiffStageSelectedOther, .ja, 3)]
          + [.editorMenuOpenFile, .editorMenuEnterReferenceInTerminal].map(title),
        [L10n.format(.editorDiffDiscardSelectedOther, .ja, 3)],
      ])
    XCTAssertEqual(selected.item(withTitle: title(.menuCut))?.isEnabled, false, "選んだ行は切り取れない")
    XCTAssertEqual(right.selectedRange.length, 0, "ペーストが置き換えないよう、本文の選択は外れる")
    XCTAssertEqual(try copied(selected), "EDIT 2\nEDIT 3\nEDIT 4")
    XCTAssertEqual(try reference(selected), "a.txt:3-5")

    right.selectedRange = NSRange(
      location: text.lineStart(8), length: text.lineStart(10) - text.lineStart(8))
    let outside = try menu(list, "a.txt", .document(9))
    XCTAssertNotNil(outside.item(withTitle: title(.editorScmStage)), "選んだ行の外はかたまり")
    XCTAssertEqual(try reference(outside), "a.txt:9-10", "本文の選択の行")
    XCTAssertEqual(list.lineSelection?.count, 3, "番号の選択は残る")
    XCTAssertFalse(pane.selectionBannerHost.isHidden)

    selected.performActionForItem(
      at: selected.indexOfItem(withTitle: L10n.format(.editorDiffStageSelectedOther, .ja, 3)))
    pumpMain(until: { self.index("a.txt").contains("EDIT 4") }, "選んだ行がステージされる")
    XCTAssertEqual(
      index("a.txt").filter { $0.hasPrefix("EDIT") }, ["EDIT 2", "EDIT 3", "EDIT 4"],
      "ステージされるのは選んだ行だけ")
  }

  // MARK: - 右クリックの後の変化

  /// 右クリックの後に同じ行の中身が変わると、ステージも破棄も拒否して失敗を知らせる。右クリックし直せば、今の中身に効く。
  func testPartialItemsAreRefusedOnceTheLinesHaveChanged() throws {
    try write("a.txt") { $0[3] = "SEEN" }
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt")
    let before = try menu(opened.list, "a.txt", .document(3))
    let document = try XCTUnwrap(opened.diff.document)

    try write("a.txt") { $0[3] = "UNSEEN" }
    pumpMain(
      until: { self.bodyText(document).contains("UNSEEN") && opened.diff.isCaughtUp },
      "差分が新しい中身に追いつく")
    let scm = pane.scm
    try choose(.editorScmStage, in: before)
    pumpMain(until: { scm.control.failure != nil && scm.control.operations.isEmpty }, "ステージの失敗")
    XCTAssertEqual(scm.control.failure?.kind, .stage)
    XCTAssertEqual(index("a.txt").dropFirst(3).first, "line 3", "見ていない行をステージしない")

    try choose(.editorScmDiscard, in: before)
    pane.confirm.confirm()
    pumpMain(
      until: {
        scm.control.failure?.kind == .discard && scm.control.operations.isEmpty
      }, "破棄の失敗")
    XCTAssertEqual(work("a.txt", 3), "UNSEEN", "見ていない行を破棄しない")

    try choose(.editorScmStage, in: try menu(opened.list, "a.txt", .document(3)))
    pumpMain(until: { self.index("a.txt").dropFirst(3).first == "UNSEEN" }, "右クリックし直すとステージできる")
  }

  /// 未追跡のファイルの本文からの破棄は、確かめてから、ファイルごとゴミ箱へ移す。確かめている間に外で中身が変われば拒否する。
  func testDiscardingAnUntrackedFileIsRefusedOnceItHasChanged() throws {
    try repo.write("new.txt", "SEEN\n")
    let (tab, _) = makeTab()
    let pane = tab.group.view.editor
    let scm = pane.scm
    let opened = try openAllChangesPane(pane, path: "new.txt")
    let document = try XCTUnwrap(opened.diff.document)
    try choose(.editorScmDiscard, in: try menu(opened.list, "new.txt", .document(0)))
    XCTAssertTrue(pane.confirm.isShown, "確かめる")
    try repo.write("new.txt", "UNSEEN\n")
    pane.confirm.confirm()
    pumpMain(until: { scm.control.failure != nil && scm.control.operations.isEmpty }, "破棄の失敗")
    XCTAssertEqual(work("new.txt", 0), "UNSEEN", "見ていない中身を破棄しない")

    pumpMain(
      until: { self.bodyText(document).contains("UNSEEN") && opened.diff.isCaughtUp },
      "差分が新しい中身に追いつく")
    try choose(.editorScmDiscard, in: try menu(opened.list, "new.txt", .document(0)))
    pane.confirm.confirm()
    pumpMain(
      until: { !FileManager.default.fileExists(atPath: self.repo.url("new.txt").path) },
      "右クリックし直すとゴミ箱へ移る")
  }

  // MARK: - 足場

  /// 12 行（"line 0"〜"line 11"）を `change` で変えて、`path` に書く。
  private func write(_ path: String, _ change: (inout [String]) -> Void) throws {
    var lines = (0..<12).map { "line \($0)" }
    change(&lines)
    try repo.write(path, lines.joined(separator: "\n") + "\n")
  }

  /// a.txt と同じ 12 行の b.txt をコミットする。
  private func commitSecondFile() throws {
    try write("b.txt") { _ in }
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
  }

  /// 作業ツリーの `path` の行 `line`（書き直しの途中などで、まだ無ければ nil）。
  func work(_ path: String, _ line: Int) -> String? {
    let text = try? String(contentsOf: repo.url(path), encoding: .utf8)
    return text?.components(separatedBy: "\n").dropFirst(line).first
  }

  func index(_ path: String) -> [String] {
    repo.git(["show", ":" + path]).stdoutText.components(separatedBy: "\n")
  }

  /// 「すべての変更」の一覧に、a.txt と b.txt の差分が揃うまで待つ。
  private func openTwoFiles(_ pane: EditorPaneView) throws -> EditorDiffList {
    let list = try openAllChangesPane(pane, path: "a.txt").list
    pumpMain(
      until: { list.diff(of: self.key("b.txt", .allChanges))?.isCaughtUp == true }, "b.txt の差分")
    return list
  }

  /// `key` の個別の差分を開く。
  private func open(_ key: EditorDiff.Key, in tab: WorkspaceTab) throws -> EditorDiffList {
    let diff = try tab.group.editor.openDiff(key)
    pumpMain(until: { diff.isCaughtUp && diff.applied != nil }, "\(key.kind) の差分")
    return try XCTUnwrap(tab.group.view.editor.diffList)
  }

  /// `path` の差分の行 `row`（`onOldSide` なら左右の差分の左。差し込んだ行なら区分 `bucket` のもの）の、面の横の位置 `x`
  /// （無ければ本文の行頭）、上から `segment` 段目を右クリックして出るメニュー。
  func menu(
    _ list: EditorDiffList, _ path: String, _ row: NumberSelectRow, onOldSide: Bool = false,
    bucket: DiffStageBucket = .unstaged, segment: Int = 0,
    x: ((MetalTextSurface) -> CGFloat)? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> NSMenu {
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack, file: file, line: line)
    stack.place.view.pasteboard = AppPasteboard.current
    list.prepareToShow()
    stack.place.flush()
    let key = try XCTUnwrap(list.files.first { $0.path == path }, file: file, line: line)
    let diff = try XCTUnwrap(list.diff(of: key), file: file, line: line)
    let surface = try XCTUnwrap(
      (onOldSide ? diff.oldSurface : diff.newSurface) as? MetalTextSurface, file: file, line: line)
    let top: Double =
      switch row {
      case .document(let line): surface.rows.y(ofLine: line)
      case .inserted:
        try XCTUnwrap(
          surface.contentTop(of: row, group: bucket.rawValue), file: file, line: line)
      }
    let point = surface.viewRect(
      CGRect(
        x: x?(surface) ?? surface.surfaceLayout.text.minX + 2,
        y: surface.topInset + CGFloat(top - surface.scrollPosition.y)
          + (CGFloat(segment) + 0.5) * surface.config.lineHeight, width: 0, height: 0)
    ).origin
    return try XCTUnwrap(
      rightClick(stack.place.view, at: point), "メニューが出る", file: file, line: line)
  }

  /// `path` の見出しを右クリックして出るメニュー。
  private func headerMenu(_ list: EditorDiffList, _ path: String) throws -> NSMenu {
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.place.flush()
    let key = try XCTUnwrap(list.files.first { $0.path == path })
    let frame = try XCTUnwrap(
      stack.buttonFrame(
        of: AnyHashable(DiffHeaderControl.openFile), in: try XCTUnwrap(list.header(of: key))))
    return try XCTUnwrap(
      rightClick(stack.place.view, at: NSPoint(x: frame.midX, y: frame.midY)), "メニューが出る")
  }

  func copied(_ menu: NSMenu) throws -> String? {
    try choose(.menuCopy, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }

  func reference(_ menu: NSMenu) throws -> String? {
    try choose(.editorMenuCopyPathWithLine, in: menu)
    return AppPasteboard.current.string(forType: .string)
  }
}
