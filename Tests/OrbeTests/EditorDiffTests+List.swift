import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 一覧の差分の並び——複数のファイルの区画を 1 本のスクロールに並べ、見えている範囲の近くの区画だけ差分を用意し、外れた区画を
/// 手放す。見出しのトグルでそのファイルだけを畳み、開き直せる。外から行を見せる頼みは、畳んだファイルを開いてその行へ送る。
/// 区画の中の作業ツリーの面で打って ⌘S で保存できる。見せ方と左右の境は全部のファイルで共通。一覧は先頭から出し、通り過ぎた
/// ファイルの Files での位置を動かさない。ファイルの列を替えても、残るファイルの区画の状態は残る。セッションは、個別を開いている
/// 間も戻り先の一覧を保つ。見出しの「ファイルを開く」で Files へ移ると、文書は区画で見えていた所から出る。
///
/// 壊れると何が起きるか: 数千のファイルの一覧で全部の差分を作って固まる・遠くへ送っても前の差分を持ち続ける・トグルで別の
/// ファイルが畳まれる・畳んだファイルの行を見せる頼みが何もしない・一覧の中で打った字を保存できない・ファイルごとに見せ方や
/// 境の位置が違う・一覧を開くと最初の変更へ飛ぶ・一覧を通り過ぎただけで Files の位置が変わる・ステージでファイルが抜けると
/// ほかのファイルの畳みが戻る・個別から一覧へ戻ると畳みが失われる・一覧から開いたファイルが前に Files で見ていた所に飛ぶ。
extension EditorDiffTests {
  /// 60 行のファイル `count` 個（どれも 30 行目を書き換えた作業ツリーの変更）。パスは f00.txt から。
  private func changedFiles(_ count: Int) throws -> [String] {
    let paths = (0..<count).map { String(format: "f%02d.txt", $0) }
    let lines = (0..<60).map { "line \($0)" }
    for path in paths { try repo.write(path, lines.joined(separator: "\n") + "\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "files"]).isSuccess)
    var changed = lines
    changed[30] = "CHANGED 30"
    for path in paths { try repo.write(path, changed.joined(separator: "\n") + "\n") }
    return paths
  }

  /// 作業ツリーの変更 `paths` の一覧を Changes の画面に開き、見えている区画が用意されるまで待つ。
  private func openList(_ tab: WorkspaceTab, _ paths: [String]) throws -> EditorDiffList {
    tab.group.editor.selectScreen(.changes)
    let list = try tab.group.editor.showDiffList(
      .section(.changes), files: paths.map { id($0, .workingTree) }, lead: nil)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    pumpMain(
      until: {
        let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
        return !visible.isEmpty && visible.allSatisfy { list.diff(of: $0)?.content == .ready }
      }, "見えている区画の差分が揃う")
    return list
  }

  private func stack(_ list: EditorDiffList) throws -> MetalSurfaceStack {
    try XCTUnwrap(list.stack as? MetalSurfaceStack)
  }

  /// 用意するのは見えている範囲の近くの区画だけで、遠くへ送ると、外れた区画を手放して行き先の近くを用意する（キーの行き先の
  /// 区画は範囲の外でも手放さない）。用意している数はファイルの数に依らず、見えている高さで頭打ちになる。
  func testAListPreparesOnlyTheNearbySectionsAndReleasesTheFarOnes() throws {
    let paths = try changedFiles(30)
    let (tab, _) = tab()
    let list = try openList(tab, paths)
    pumpMain(until: { !list.preparingScheduled }, "近くの区画を用意し終える")
    let near = Set(list.stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    XCTAssertEqual(Set(list.prepared.keys), near, "用意しているのは近くの区画")
    XCTAssertLessThan(list.prepared.count, paths.count / 2, "前提: 全部は用意しない")
    let first = id(paths[0], .workingTree)
    XCTAssertTrue(list.stack.visibleSections.first == AnyHashable(first), "一覧は先頭から出す")

    let last = id(paths[paths.count - 1], .workingTree)
    list.stack.scroll(toSection: AnyHashable(last))
    try stack(list).place.flush()
    pumpMain(
      until: { !list.preparingScheduled && list.diff(of: last)?.content == .ready },
      "行き先の近くを用意する")
    XCTAssertTrue(list.stack.keySurface === list.diff(of: first)?.newSurface, "前提: キーの行き先は先頭の区画")
    XCTAssertNil(list.diff(of: id(paths[1], .workingTree)), "遠くへ外れた区画は手放す")
    let nearLast = Set(list.stack.nearbySections.compactMap { $0.base as? EditorDiff.Key })
    XCTAssertEqual(
      Set(list.prepared.keys), nearLast.union([first]),
      "用意しているのは行き先の近くの区画と、範囲の外でもキーの行き先の区画")
  }

  /// 一覧を開いたときのキーの行き先は見えている先頭のファイルで、差分の揃う順に依らない——後ろのファイルの差分が先に揃っても、
  /// 先に揃ったファイルに付いたままにならない。
  func testTheKeyGoesToTheFirstVisibleFileEvenIfALaterDiffIsReadyFirst() throws {
    try repo.write("f00.txt", "a\nb\nc\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "f00"]).isSuccess)
    try repo.write("f00.txt", "a\nB\nc\n")
    // 未追跡のファイルは古い側が無く、行差分を裏で取らずに揃う。書き換えたファイルは行差分を裏で取るので、後から揃う。
    try repo.write("f01.txt", "new\n")
    let first = id("f00.txt", .workingTree)
    let later = id("f01.txt", .workingTree)
    let (tab, _) = tab()
    let list = try openList(tab, ["f00.txt", "f01.txt"])
    XCTAssertTrue(list.stack.visibleSections.contains(AnyHashable(later)), "前提: 後ろのファイルも見えている")
    XCTAssertTrue(list.stack.keySurface === list.diff(of: first)?.newSurface, "キーの行き先は先頭のファイル")
  }

  /// 一覧を初めて見せるときは、見えているファイルの差分を、見せたのと同じ main の runloop の 1 周で用意する（区画を見積もりの
  /// 高さの空きのまま描いてから、差分を 1 つずつ出すことはしない）。
  func testAListPreparesTheVisibleFilesInTheTurnItIsShown() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    tab.group.editor.selectScreen(.changes)
    let list = try tab.group.editor.showDiffList(
      .section(.changes), files: paths.map { id($0, .workingTree) }, lead: nil)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    let visible = list.stack.visibleSections.compactMap { $0.base as? EditorDiff.Key }
    XCTAssertFalse(visible.isEmpty, "前提: 配置で見えている区画が決まる")
    XCTAssertTrue(visible.allSatisfy { list.diff(of: $0) != nil }, "見えている区画の差分がある")
  }

  /// 見出しのトグルは、そのファイルだけを見出しだけにし、もう一度押すと開き直す。畳んでも、帯を押して開いた未変更行は残る。
  func testTheHeaderToggleCollapsesOnlyThatFileAndReopensIt() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    let list = try openList(tab, paths)
    let (a, b) = (id(paths[0], .workingTree), id(paths[1], .workingTree))
    pumpMain(until: { list.diff(of: b)?.content == .ready }, "2 番目の区画を用意する")
    let diffB = try XCTUnwrap(list.diff(of: b))
    diffB.surface(try XCTUnwrap(diffB.shownSurfaces.first), didPressFold: 0)
    let opened = diffB.folding.opened
    XCTAssertFalse(opened.isEmpty, "前提: 帯を押して未変更行を開いた")

    try XCTUnwrap(list.header(of: b)).zone(.pressed(DiffHeaderControl.toggle))
    XCTAssertTrue(list.isCollapsed(b))
    if case .none = list.body(of: b) {} else { XCTFail("畳んだ区画は見出しだけ") }
    XCTAssertFalse(list.isCollapsed(a), "ほかのファイルは畳まれない")
    if case .surface = list.body(of: a) {} else { XCTFail("ほかのファイルは中身を出したまま") }
    XCTAssertEqual(list.header(of: b)?.value?.collapsed, true, "見出しのトグルは畳んだ状態を示す")

    try XCTUnwrap(list.header(of: b)).zone(.pressed(DiffHeaderControl.toggle))
    XCTAssertFalse(list.isCollapsed(b))
    pumpMain(until: { list.diff(of: b)?.content == .ready }, "開き直すと差分を用意する")
    if case .surface = list.body(of: b) {} else { XCTFail("開き直すと中身が出る") }
    XCTAssertEqual(list.diff(of: b)?.folding.opened, opened, "開いた未変更行は残る")
  }

  /// 外から畳んだファイルの行を見せるよう頼むと、そのファイルを開き、その行が見える位置へ送る。
  func testRevealingALineOfACollapsedFileOpensItAndShowsTheLine() throws {
    let paths = try changedFiles(12)
    let (tab, _) = tab()
    let list = try openList(tab, paths)
    let target = id(paths[9], .workingTree)
    list.setCollapsed(true, of: target)

    list.reveal(.line(DiffLine(version: .new, line: 30)), in: target)
    XCTAssertFalse(list.isCollapsed(target), "畳みを解く")
    pumpMain(
      until: {
        guard let diff = list.diff(of: target), let surface = diff.newSurface as? MetalTextSurface
        else { return false }
        surface.flush()
        return diff.lineReveal == nil && surface.viewport.lines.contains { $0.contains(30) }
      }, "その行が見える")
  }

  /// 一覧の中の作業ツリーの区画で打つと、そのファイルの文書に入り、⌘S でそのファイルを保存する。
  func testTypingInAListSectionAndSavingWritesThatFile() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let list = try openList(tab, paths)
    let key = id(paths[1], .workingTree)
    pumpMain(until: { list.diff(of: key)?.content == .ready }, "2 番目の区画を用意する")
    let diff = try XCTUnwrap(list.diff(of: key))
    let surface = try engine(diff.newSurface)
    pane.focusDiff(surface)
    XCTAssertTrue(list.keyDiff === diff, "キーの行き先の区画")
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    XCTAssertTrue(try XCTUnwrap(diff.document).isDirty)

    XCTAssertTrue(pane.performKeyEquivalent(with: .key("s")))
    XCTAssertFalse(try XCTUnwrap(diff.document).isDirty)
    XCTAssertTrue(
      try String(contentsOf: repo.url(paths[1]), encoding: .utf8).hasPrefix("Zline 0\n"),
      "打った区画のファイルを保存する")
    XCTAssertTrue(
      try String(contentsOf: repo.url(paths[0]), encoding: .utf8).hasPrefix("line 0\n"),
      "ほかのファイルは変わらない")
  }

  /// 区画の中で打って未保存にした文書は、遠くへスクロールして区画を手放しても開いている文書の列に残り、戻って区画を用意し直すと、
  /// 同じ文書が打った字のまま載る。
  func testAnUnsavedDocumentSurvivesItsSectionBeingReleased() throws {
    let paths = try changedFiles(30)
    let (tab, _) = tab()
    let pane = tab.group.view.editor
    let list = try openList(tab, paths)
    let (first, second) = (id(paths[0], .workingTree), id(paths[1], .workingTree))
    pumpMain(until: { list.diff(of: second)?.content == .ready }, "2 番目の区画を用意する")
    let diff = try XCTUnwrap(list.diff(of: first))
    let document = try XCTUnwrap(diff.document)
    let surface = try engine(diff.newSurface)
    pane.focusDiff(surface)
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placeView.perform(#selector(NSResponder.insertText(_:)), with: "Z")
    pane.focusDiff(try XCTUnwrap(list.diff(of: second)?.newSurface))

    list.stack.scroll(toSection: AnyHashable(id(paths[paths.count - 1], .workingTree)))
    try stack(list).place.flush()
    pumpMain(until: { list.diff(of: first) == nil }, "先頭の区画を手放す")
    XCTAssertTrue(tab.group.editor.documents.contains { $0 === document }, "未保存の文書は列に残る")

    list.stack.scroll(toSection: AnyHashable(first))
    try stack(list).place.flush()
    pumpMain(until: { list.diff(of: first)?.content == .ready }, "先頭の区画を用意し直す")
    XCTAssertTrue(list.diff(of: first)?.document === document, "同じ文書が載る")
    XCTAssertTrue(bodyText(document).hasPrefix("Zline 0\n"), "打った字のまま")
  }

  /// 並列の幅では、用意している全部のファイルが並列で出て、境を動かすと全部の左右の幅が同じに変わる。
  func testTheModeAndTheDividerAreSharedByEveryFile() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab(width: Self.sideWidth)
    let pane = tab.group.view.editor
    let list = try openList(tab, paths)
    let keys = paths.map { id($0, .workingTree) }
    pumpMain(
      until: { keys.allSatisfy { list.diff(of: $0)?.shownSurfaces.count == 2 } }, "全部のファイルが並列")
    pane.moveDiffDivider(toLeft: 600)
    for key in keys {
      let diff = try XCTUnwrap(list.diff(of: key))
      XCTAssertEqual(try engine(diff.oldSurface).size.width, 600, "\(key.path): 左の幅は共通")
    }
  }

  /// 一覧は先頭から出し、最初の変更へ送らない。一覧を通り過ぎたファイルは、Files で見せていた位置のまま戻る。
  func testAListStartsAtTheTopAndKeepsTheFilesPosition() throws {
    let paths = try changedFiles(2)
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url(paths[0]), as: .pinned)
    let surface = try engine(document.surface)
    tab.group.editor.selectScreen(.files)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.scroll(toFirstLine: 45)
    surface.flush()
    let filesTop = surface.viewport.top
    XCTAssertEqual(filesTop.line, 45, "前提: Files で行 45 を読む")

    let list = try openList(tab, paths)
    let key = id(paths[0], .workingTree)
    XCTAssertTrue(list.diff(of: key)?.document === document, "前提: 区画の新しい側は開いている文書")
    XCTAssertTrue(list.stack.visibleSections.first == AnyHashable(key), "先頭の区画から出す")
    XCTAssertEqual(try stack(list).place.scroll.peek(at: CACurrentMediaTime()).position.y, 0)

    tab.group.editor.show(document)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertEqual(surface.viewport.top, filesTop, "Files の位置は一覧で動かない")
  }

  /// ファイルの列を替えると、残るファイルは畳んだ状態と用意した差分を保ち、抜けたファイルは区画の状態と差分を手放す。順が
  /// 替わっても残るファイルの状態は保ち、戻ったファイルは初めての状態から始まる。
  func testSettingTheFilesKeepsTheStayingFilesAndReleasesTheLeavingOnes() throws {
    let paths = try changedFiles(3)
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let list = try openList(tab, paths)
    let keys = paths.map { id($0, .workingTree) }
    pumpMain(until: { keys.allSatisfy { list.diff(of: $0)?.content == .ready } }, "3 区画を用意する")
    try XCTUnwrap(list.header(of: keys[1])).zone(.pressed(DiffHeaderControl.toggle))
    let kept = try XCTUnwrap(list.diff(of: keys[0]))

    list.setFiles([keys[0], keys[1]])
    XCTAssertEqual(list.files, [keys[0], keys[1]])
    XCTAssertTrue(list.diff(of: keys[0]) === kept, "残るファイルの差分はそのまま")
    XCTAssertTrue(list.isCollapsed(keys[1]), "残るファイルの畳んだ状態はそのまま")
    XCTAssertNil(list.diff(of: keys[2]), "抜けたファイルの差分は手放す")
    XCTAssertNil(list.header(of: keys[2]), "抜けたファイルの見出しは手放す")
    XCTAssertFalse(
      list.stack.visibleSections.contains(AnyHashable(keys[2])), "抜けたファイルの区画は出ない")

    let header = try XCTUnwrap(list.header(of: keys[1]))
    try XCTUnwrap(list.header(of: keys[0])).zone(.pressed(DiffHeaderControl.toggle))
    list.setFiles([keys[2], keys[1]])
    XCTAssertEqual(list.files, [keys[2], keys[1]])
    XCTAssertTrue(list.header(of: keys[1]) === header, "順が替わっても残るファイルの見出しはそのまま")
    XCTAssertTrue(list.isCollapsed(keys[1]), "順が替わっても畳んだ状態はそのまま")
    list.setFiles([keys[1], keys[0]])
    XCTAssertTrue(list.isCollapsed(keys[1]))
    XCTAssertFalse(list.isCollapsed(keys[0]), "畳んだまま抜けて戻ったファイルは初めての状態から始まる")
  }

  /// 同じ識別の一覧を出し直すと、保持していた並びをそのまま使い（区画ごとの状態が残る）、ファイルの列だけを合わせる。個別を
  /// 開くとき、残す識別が同じなら一覧を保ち、違えば（nil も）手放す。
  func testTheSessionKeepsTheListWhileItsFilesAreShownAlone() throws {
    let paths = try changedFiles(2)
    let (tab, _) = tab()
    detachBodyFromChanges(tab)
    let editor = tab.group.editor
    let list = try openList(tab, paths)
    let keys = paths.map { id($0, .workingTree) }
    try XCTUnwrap(list.header(of: keys[1])).zone(.pressed(DiffHeaderControl.toggle))

    try editor.openDiff(keys[0], returnTo: .dynamic(keeping: .section(.changes)))
    XCTAssertEqual(editor.diff(on: .changes)?.id, keys[0], "本体は個別")
    XCTAssertTrue(editor.heldDiffList(on: .changes)?.list === list, "一覧は保つ")
    XCTAssertNil(editor.pinnedReturnList(on: .changes), "一覧以外からは戻り先を固定しない")

    let shown = try editor.showDiffList(.section(.changes), files: keys, lead: nil)
    XCTAssertTrue(shown === list, "同じ並びを出し直す")
    XCTAssertNil(editor.diff(on: .changes), "個別は手放す")
    XCTAssertTrue(list.isCollapsed(keys[1]), "区画ごとの状態が残る")

    try editor.openDiff(keys[0], returnTo: .dynamic(keeping: .section(.staged)))
    XCTAssertNil(editor.heldDiffList(on: .changes), "識別が違えば手放す")
  }

  /// 一覧の見出しの「ファイルを開く」で Files へ移ると、文書は一覧の区画で見えていた所から出る。
  func testOpeningAFileFromAListShowsWhereTheSectionWas() throws {
    // 変更は末尾の近くだけ（見えている所より上に削除行を挟まず、区画の面の行と文書の行が揃う）。
    let lines = (0..<80).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    var changed = lines
    changed[75] = "CHANGED 75"
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("a.txt"), as: .pinned)
    let list = try openList(tab, ["a.txt"])
    let key = id("a.txt", .workingTree)
    let diff = try XCTUnwrap(list.diff(of: key))
    XCTAssertTrue(diff.document === document, "前提: 区画の新しい側は開いている文書")
    let surface = try engine(document.surface)
    openAllFolds(diff)
    list.reveal(.line(DiffLine(version: .new, line: 50)), in: key)
    pumpMain(
      until: {
        surface.flush()
        return diff.lineReveal == nil && surface.viewport.lines.contains { $0.contains(50) }
      }, "前提: 区画の途中が見える")
    let shown = surface.viewport.top
    XCTAssertGreaterThan(shown.line, 0, "前提: 区画の途中が見えている")

    try XCTUnwrap(list.header(of: key)).zone(.pressed(DiffHeaderControl.openFile))
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.flush()
    XCTAssertTrue(tab.group.editor.activeDocument === document)
    XCTAssertEqual(surface.viewport.top, shown, "一覧で見えていた所から出る")
  }

  /// Files で行 45 を読んでいる文書と、それを借りている一覧。
  private struct ReadingInFiles {
    let tab: WorkspaceTab
    let document: EditorDocument
    let list: EditorDiffList
    let key: EditorDiff.Key
  }

  /// Files で行 45 を読んでいる作業ツリーのファイル `paths[0]` の文書を開き、`paths` の一覧を Changes に開く。
  private func readLine45ThenOpenList(_ paths: [String]) throws -> ReadingInFiles {
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url(paths[0]), as: .pinned)
    let surface = try engine(document.surface)
    tab.group.editor.selectScreen(.files)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    surface.scroll(toFirstLine: 45)
    surface.flush()
    XCTAssertEqual(surface.viewport.top.line, 45, "前提: Files で行 45 を読む")
    let list = try openList(tab, paths)
    let key = id(paths[0], .workingTree)
    XCTAssertTrue(list.diff(of: key)?.document === document, "前提: 区画の新しい側は開いている文書")
    return ReadingInFiles(tab: tab, document: document, list: list, key: key)
  }

  /// 文書を Files で見せ直し、先頭に見えている行。
  private func filesTopLine(_ tab: WorkspaceTab, _ document: EditorDocument) throws -> Int {
    tab.group.editor.show(document)
    tab.group.view.editor.layoutSubtreeIfNeeded()
    let surface = try engine(document.surface)
    surface.flush()
    return surface.viewport.top.line
  }

  /// 一覧で区画を畳んで通り過ぎた（本体を替えずに、一覧が文書の面を返した）ファイルを Files で出すと、Files で読んでいた
  /// 行に在る——返された面にまだ差分の見え方が残っていても、行は Files の見え方で置く。
  func testAFilePassedInTheListComesBackToTheLineReadInFiles() throws {
    let paths = try changedFiles(2)
    let reading = try readLine45ThenOpenList(paths)
    let (tab, document, list, key) = (reading.tab, reading.document, reading.list, reading.key)
    list.setCollapsed(true, of: key)
    XCTAssertNil(list.lenders[ObjectIdentifier(document)], "前提: 畳んだ区画は文書の面を返した")
    XCTAssertEqual(try filesTopLine(tab, document), 45, "Files で読んでいた行")
  }

  /// 一覧で通り過ぎたファイルを一覧でまた開き、その後 Files へ切り替えても、Files で読んでいた行に在る——返されてまだ置いて
  /// いない位置を、また貸すときの貸す前の位置とする。
  func testReopeningAPassedFileInTheListStillComesBackToTheLineReadInFiles() throws {
    let paths = try changedFiles(2)
    let reading = try readLine45ThenOpenList(paths)
    let (tab, document, list, key) = (reading.tab, reading.document, reading.list, reading.key)
    list.setCollapsed(true, of: key)
    XCTAssertNil(list.lenders[ObjectIdentifier(document)], "前提: 畳んだ区画は文書の面を返した")
    list.setCollapsed(false, of: key)
    pumpMain(
      until: { list.lenders[ObjectIdentifier(document)] != nil }, "開き直すと文書の面を借りる")
    XCTAssertEqual(try filesTopLine(tab, document), 45, "Files で読んでいた行")
  }
}
