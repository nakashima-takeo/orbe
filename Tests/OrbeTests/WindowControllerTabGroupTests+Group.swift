import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 連（`TabGroup`）がエディターを共有する配線を、実 `WindowController` で通す——連の中の切替は端末の入れ替え
/// だけ、別の連へは器ごと、休眠タブは器の mount で起きない、cd の 3 通り（タブだけ移る・連ごと付け替える・文書を移して
/// 畳む）と、cd で見せ方が変わらないこと、worktree の中の cd、閉じたタブの端末の後片付け。
///
/// 壊れると何が起きるか。同じ worktree のタブを切り替えるたびに文書が消える。切り替えた瞬間に端末が描き直される。連の器を
/// 出しただけで休眠の agent が素のシェルとして起き、resume されない。cd したタブが元の連の文書を持ち去る、あるいは連の
/// 最後のタブの cd で文書が消える。端末で cd したのに行き先のエディターが開いて入力が見えない面へ届く、エディターで
/// 見せていたのに cd で閉じる。サブディレクトリへ cd するたびにエディターの文書・ツリーを失う。閉じたタブの surface と
/// プロセスが器に残り続ける。
extension WindowControllerTabGroupTests {
  private func layout(_ wc: WindowController) {
    wc.window.contentView?.layoutSubtreeIfNeeded()
  }

  private func directory(_ name: String) throws -> URL {
    let url = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
  }

  /// 連の中の切替は器の中の端末の入れ替えだけ——器もエディターも動かず、見える端末だけが替わる。切り替えた先の
  /// 端末は既に器の寸法を持っている（切替で resize が起きない）。
  func testSwitchingWithinTheGroupOnlySwapsTheTerminal() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    let group = a.group
    XCTAssertTrue(b.group === group, "前提: 同じ連")
    layout(wc)
    pumpMain(until: { b.activated }, "隠れた兄弟が起きる")
    let size = a.surface!.bounds.size
    XCTAssertGreaterThan(size.width, 0, "前提: 端末が実寸を持つ")
    XCTAssertEqual(b.surface!.bounds.size, size, "隠れた兄弟も器の寸法を持つ")
    let mounted = wc.model.content.subviews

    wc.select(1)

    XCTAssertTrue(wc.model.content.subviews.elementsEqual(mounted, by: ===), "器は付け替わらない")
    XCTAssertTrue(group.view.shownFace?.view === b.terminal)
    XCTAssertFalse(b.terminal!.isHiddenOrHasHiddenAncestor)
    XCTAssertTrue(a.terminal!.isHidden)
    XCTAssertEqual(b.surface!.bounds.size, size, "切替で寸法は変わらない")
    XCTAssertTrue(wc.window.firstResponder === b.surface, "そのタブの端末へ")
  }

  /// 別の連のタブへ移ると器ごと入れ替わり、そのタブの端末が出る。見えなくなった器は閉じる。
  func testSwitchingToAnotherGroupSwapsTheWholeView() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    wc.toggleEditorFace()

    wc.select(1)
    XCTAssertTrue(a.group.view.isHidden)
    XCTAssertFalse(a.group.view.isEditorOpen, "見えなくなった器は閉じる")
    XCTAssertFalse(b.group.view.isHidden)
    XCTAssertFalse(b.group.view.isEditorOpen)
    XCTAssertTrue(wc.window.firstResponder === b.surface)

    wc.select(0)
    XCTAssertFalse(a.group.view.isHidden)
    XCTAssertTrue(b.group.view.isHidden)
    XCTAssertFalse(a.group.view.isEditorOpen, "タブを選べば端末が出る")
    XCTAssertTrue(wc.window.firstResponder === a.surface)
  }

  /// 連の器が画面に出ても、同じ連の休眠タブは起きない——器に入るのは materialize 済みの端末だけで、休眠の兄弟は後続 tick に
  /// 1 枚ずつ起きてから差さる。
  func testMountingTheGroupViewDoesNotWakeDormantSiblings() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: "/tmp", activeTab: 0,
          tabs: [
            TabState(cwd: "/tmp/g1", agent: nil, explicitTitle: nil),
            TabState(
              cwd: "/tmp/g1", agent: AgentSession(command: "claude", sessionId: "s-1"),
              explicitTitle: nil),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    _ = try stageFakeAgent("claude")
    let wc = WindowController()
    let (a, dormant) = (wc.current.tabs[0], wc.current.tabs[1])

    XCTAssertTrue(a.group.view.superview === wc.model.content, "前提: 連の器が載っている")
    XCTAssertFalse(dormant.activated, "器の mount では起きない")
    XCTAssertTrue(a.group.view.tabFaces.map(\.view).elementsEqual([a.terminal!], by: ===))
    XCTAssertNil(dormant.surface!.surfacePtr, "surface も生まれていない")

    pumpMain(until: { dormant.activated }, "後続 tick で起きる")
    XCTAssertTrue(a.group.view.tabFaces.contains { $0.view === dormant.terminal }, "起きてから器へ差さる")
  }

  /// cd で連を出たタブは、元の連に他のタブが残っていればそのタブだけが行き先の連（無ければ新しい連）へ移る。元の連の
  /// エディターと器はそのまま残る。
  func testCdLeavingSiblingsMovesOnlyTheTab() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, b, c) = (wc.current.tabs[0], wc.current.tabs[1], wc.current.tabs[2])
    let old = a.group

    a.surface!.currentPwd = "/tmp/g2"

    XCTAssertTrue(a.group === c.group, "行き先の連へ")
    XCTAssertTrue(b.group === old, "元の連は残る")
    XCTAssertFalse(old.view.tabFaces.contains { $0.view === a.terminal }, "端末は元の器から外れる")
    XCTAssertTrue(c.group.view.shownFace?.view === a.terminal, "行き先の器で見える")

    a.surface!.currentPwd = "/tmp/g3"

    XCTAssertFalse(a.group === c.group, "行き先が無ければ新しい連")
    XCTAssertEqual(a.groupKey, GitWorktreeRoot.root(of: "/tmp/g3"))
    XCTAssertTrue(c.group.view.tabFaces.allSatisfy { $0.view !== a.terminal })
  }

  /// 連の最後のタブが行き先の無い根へ cd すると、連ごとキーとエディター面の根が付け替わる。
  func testCdOfTheLastTabWithoutADestinationRekeysTheGroup() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g2"], activeTab: 0)
    let a = wc.current.tabs[0]
    let group = a.group

    a.surface!.currentPwd = "/tmp/g3"

    XCTAssertTrue(a.group === group, "連はそのまま")
    XCTAssertEqual(group.key, GitWorktreeRoot.root(of: "/tmp/g3"))
    let root = MainActor.assumeIsolated { group.view.editor.tree.root }
    XCTAssertEqual(root, group.key, "エディター面の根も付け替わる")
  }

  /// 連の最後のタブが既にある連の根へ cd すると、元の文書は行き先の列の末尾へ移り（行き先の焦点は保つ）、元の連は畳まれて
  /// 器も外れる。
  func testCdOfTheLastTabIntoAnExistingGroupMovesTheDocuments() throws {
    let one = try directory("one")
    let two = try directory("two")
    let a = one.appendingPathComponent("a.txt")
    let b = two.appendingPathComponent("b.txt")
    try Data("a".utf8).write(to: a)
    try Data("b".utf8).write(to: b)
    let wc = try restore([one.path, two.path], activeTab: 0)
    let (first, second) = (wc.current.tabs[0], wc.current.tabs[1])
    try first.group.openFile(a)
    try second.group.openFile(b)
    let old = first.group

    first.surface!.currentPwd = two.path

    XCTAssertTrue(first.group === second.group)
    let (documents, active) = MainActor.assumeIsolated {
      (second.group.editor.documents.map(\.url), second.group.editor.activeDocument?.url)
    }
    XCTAssertEqual(documents, [b, a], "元の文書は末尾へ")
    XCTAssertEqual(active, b, "行き先の焦点を保つ")
    XCTAssertTrue(MainActor.assumeIsolated { old.editor.documents.isEmpty })
    XCTAssertFalse(wc.model.content.subviews.contains { $0 === old.view }, "畳まれた連の器は外れる")
  }

  /// 端末で見せているタブが別の連へ cd しても、行き先の器は閉じたままで焦点は端末に残る。
  func testCdWhileShowingTheTerminalKeepsTheTerminal() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, c) = (wc.current.tabs[0], wc.current.tabs[2])
    XCTAssertTrue(wc.window.firstResponder === a.surface, "前提: 端末に焦点")

    a.surface!.currentPwd = "/tmp/g2"

    XCTAssertTrue(a.group === c.group)
    XCTAssertFalse(c.group.view.isEditorOpen, "行き先のエディターは開かない")
    XCTAssertTrue(wc.window.firstResponder === a.surface, "焦点は端末に残る")
  }

  /// 検索バーを開いた端末が cd で別の連へ移っても、入力先は変わらない。端末に打っていれば端末のまま、検索欄に打っていれば、
  /// 検索欄のキャレットの位置から続けて打てる。
  ///
  /// 壊れると何が起きるか: 端末で cd した次のコマンドが検索欄に入る。検索語を打っている途中で残りの文字がシェルへ届く、
  /// または打った検索語が全選択に変わって、次の 1 文字で消える。
  func testCdWithTheSearchBarOpenKeepsTheInputTarget() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, b, c) = (wc.current.tabs[0], wc.current.tabs[1], wc.current.tabs[2])
    let terminal = try XCTUnwrap(a.surface)
    terminal.showSearch()
    let bar = try XCTUnwrap(terminal.searchBar)
    let needle = { MainActor.assumeIsolated { bar.rootView.model.needle } }
    let fieldEditor = { () -> NSTextView? in
      guard let editor = wc.window.firstResponder as? NSTextView, editor.isDescendant(of: bar)
      else { return nil }
      return editor
    }
    pumpMain(until: { fieldEditor() != nil }, "検索欄にフォーカス")
    insertText("abc", into: wc.window)
    XCTAssertEqual(needle(), "abc", "前提: 検索欄に入る")

    // 検索欄がフォーカスを取る・手放すのは、面が載り直した後の描画のときなので、実時間で見張る。
    wc.window.makeFirstResponder(terminal)
    terminal.currentPwd = "/tmp/g2"
    XCTAssertTrue(a.group === c.group)
    XCTAssertTrue(holds(for: 0.3) { wc.window.firstResponder === terminal }, "端末に残る")

    terminal.showSearch()
    pumpMain(until: { fieldEditor() != nil }, "検索を開き直すと検索欄にフォーカス")
    fieldEditor()?.setSelectedRange(NSRange(location: 1, length: 0))
    terminal.currentPwd = "/tmp/g1"
    XCTAssertTrue(a.group === b.group)
    XCTAssertTrue(holds(for: 0.3) { fieldEditor() != nil }, "検索欄に残る")
    insertText("Z", into: wc.window)
    XCTAssertEqual(needle(), "aZbc", "キャレットの位置から続けて打てる")
  }

  /// エディターで見せているタブが別の連へ cd すると、見せ方はそのままで行き先の連のエディターが出る。元の連の器は閉じる。
  func testCdWhileShowingTheEditorShowsTheDestinationEditor() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1", "/tmp/g2"], activeTab: 0)
    let (a, c) = (wc.current.tabs[0], wc.current.tabs[2])
    let old = a.group
    wc.toggleEditorFace()

    a.surface!.currentPwd = "/tmp/g2"

    XCTAssertTrue(a.group === c.group)
    XCTAssertTrue(c.group.view.isEditorOpen, "見せ方は cd で変わらず、行き先の器でエディターが開く")
    XCTAssertFalse(old.view.isEditorOpen, "元の連の器は閉じる")
    XCTAssertTrue(wc.window.firstResponder === c.group.view.editor.focusTarget, "焦点は行き先のエディター")
  }

  /// 連のキーは worktree のルート。worktree の中で cd しても連もツリーも作り直さず、外から worktree の下へ cd したタブと
  /// 下で開いた新しいタブはルートの連に入る。
  func testCdWithinAWorktreeKeepsItsGroup() throws {
    let root = try directory("repo")
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let src = try directory("repo/src")
    let wc = try restore([root.path, "/tmp/g2"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    let group = a.group
    let tree = MainActor.assumeIsolated { group.view.editor.tree }

    a.surface!.currentPwd = src.path
    XCTAssertTrue(a.group === group)
    XCTAssertTrue(MainActor.assumeIsolated { group.view.editor.tree } === tree, "ツリーも作り直さない")

    b.surface!.currentPwd = src.path
    XCTAssertTrue(b.group === group, "外から入ればルートの連へ")

    wc.openTab(workspaceIndex: wc.activeWorkspace, cwd: src.path)
    XCTAssertTrue(try XCTUnwrap(wc.activeTab).group === group, "下で開いた新しいタブもルートの連へ")
  }

  /// 閉じたタブの端末は器から外れる（器に残ると surface がリークする）。連の器は残りのタブの端末を見せる。
  func testClosingATabRemovesItsTerminalFromTheGroupView() throws {
    let wc = try restore(["/tmp/g1", "/tmp/g1"], activeTab: 0)
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    pumpMain(until: { b.activated }, "隠れた兄弟が起きる")

    wc.closeTab(a, origin: .process)
    pumpMain(until: { wc.current.tabs.count == 1 }, "閉じる")

    XCTAssertTrue(b.group.view.tabFaces.map(\.view).elementsEqual([b.terminal!], by: ===))
    XCTAssertTrue(b.group.view.shownFace?.view === b.terminal)
  }

  /// 背景の workspace で閉じたタブの端末も、その場で器から外れる（次の切替まで surface とプロセスが残らない）。
  func testClosingATabInABackgroundWorkspaceRemovesItsTerminal() throws {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 1,
      workspaces: [
        WorkspaceState(
          name: "front", rootPath: "/tmp", activeTab: 0,
          tabs: [TabState(cwd: "/tmp/g1", agent: nil, explicitTitle: nil)]),
        WorkspaceState(
          name: "back", rootPath: "/tmp", activeTab: 0,
          tabs: [
            TabState(cwd: "/tmp/g2", agent: nil, explicitTitle: nil),
            TabState(cwd: "/tmp/g2", agent: nil, explicitTitle: nil),
          ]),
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    let (a, b) = (wc.current.tabs[0], wc.current.tabs[1])
    pumpMain(until: { b.activated }, "隠れた兄弟が起きる")
    wc.switchWorkspace(to: 0)

    wc.closeTab(a, origin: .controlAPI)

    XCTAssertTrue(b.group.view.tabFaces.map(\.view).elementsEqual([b.terminal!], by: ===))
  }
}
