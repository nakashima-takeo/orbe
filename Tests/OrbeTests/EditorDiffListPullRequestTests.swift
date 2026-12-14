import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧（fixture の PR #131 の全変更ファイルの一覧。先頭に概要の絵の区画）の働き——確認済みの印への畳みの追従、
/// スレッドをなめらかに見せて強調する見せ方、個別との往復、キー操作、ツリー・リスト順追従、上端帯の高さ。
///
/// 壊れると何が起きるか。確認済みにしたファイルが畳まれない・確認済みを外しても開かない。手で開き直したファイルが、ほかの
/// ファイルの印を変えただけで畳まれ直す。印を変えるたびに区画の列を何度も置き直す。「表示」でスレッドへ移るとき、区画の頭へ
/// 一瞬で飛んでから送られる・スレッドが強調されない・強調が消えない。置けないスレッドへ移ろうとすると、画面がどこへも
/// 動かない。
@MainActor
final class EditorDiffListPullRequestTests: OrbeTestCase {
  var scene: PrFixtures.Scene!
  var window: NSWindow!
  var list: EditorDiffList!

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipIf(RenderThread.device == nil, "Metal のデバイスが無い環境では面を作らない")
    let queries = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    scene = try PrFixtures.scene(queriesRoot: queries, in: TestScratch.caseDir)
    scene.review.showOverviewThreads()
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = scene.pane
    scene.pane.configure(
      translucency: ChromeTranslucency(), localization: LocalizationStore(language: .ja),
      fontResolver: ChromeFontResolver(), sidebar: EditorSidebarState())
    scene.pane.layoutSubtreeIfNeeded()
    let scene = scene!
    pumpMain(
      until: { scene.isReady && scene.pane.diffList != nil },
      "前提: PR の中身とレビュー・チェックの結果が揃い、概要の一覧が自動で出る")
    list = try XCTUnwrap(scene.pane.diffList, "前提: 概要の一覧が開いている")
    scene.pane.layoutSubtreeIfNeeded()
    let list = list!
    pumpMain(until: { !list.stack.visibleSections.isEmpty }, "前提: 区画が見える")
  }

  override func tearDown() {
    window?.contentView = nil
    scene?.cleanup()
    scene?.group.editor.closeDiff(on: .pullRequest)
    list = nil
    window = nil
    scene = nil
    super.tearDown()
  }

  func key(_ path: String) throws -> EditorDiff.Key {
    try XCTUnwrap(list.files.first { $0.path == path }, "前提: \(path) の区画がある")
  }

  /// 印の付いたファイルは畳み、外れたファイルは開く。合わせた後に手で開き直した区画は、ほかのファイルの印が変わっても
  /// 開いたままで、次に自分の印が変わったときだけ合わせ直す。区画の列を並びへ置き直すのは、印に合わせるたびに 1 回だけ。
  func testSectionsFollowMarksOnlyWhenTheirOwnMarkChanges() throws {
    list.followMarks { _ in false }
    let readme = try key("README.md")
    let hooks = try key("src/agent/StateHooks.swift")
    var marked: Set<EditorDiff.Key> = [readme, hooks]
    var changes = 0
    let notify = list.onChange
    list.onChange = {
      changes += 1
      notify?()
    }
    list.followMarks { marked.contains($0) }
    XCTAssertTrue(list.isCollapsed(readme), "印の付いたファイルは畳む")
    XCTAssertTrue(list.isCollapsed(hooks))
    XCTAssertEqual(
      list.files.filter { list.isCollapsed($0) }.count, 2, "印の無いファイルは開いたまま")
    XCTAssertEqual(changes, 1, "置き直しは 1 回")

    list.setCollapsed(false, of: readme)
    marked.remove(hooks)
    list.followMarks { marked.contains($0) }
    XCTAssertFalse(list.isCollapsed(hooks), "印が外れたファイルは開く")
    XCTAssertFalse(list.isCollapsed(readme), "手で開き直したファイルは、自分の印が変わるまで開いたまま")

    marked.remove(readme)
    list.followMarks { marked.contains($0) }
    marked.insert(readme)
    list.followMarks { marked.contains($0) }
    XCTAssertTrue(list.isCollapsed(readme), "自分の印が変われば合わせ直す")
  }

  /// 畳んであったファイルのスレッドをなめらかに見せると、区画の頭へ一瞬で飛ばずに開き、そのスレッドが見える位置に来て強調され、
  /// 決まった時間で強調が消える。
  func testSmoothRevealOpensTheSectionAndHighlightsTheThreadForAWhile() throws {
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.followMarks { $0 == readme }
    XCTAssertTrue(list.isCollapsed(readme), "前提: README.md は畳んである")
    XCTAssertFalse(list.stack.visibleSections.contains(AnyHashable(readme)), "前提: 先頭では見えていない")

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    XCTAssertFalse(list.isCollapsed(readme), "区画を開く")
    stack.place.flush()
    XCTAssertEqual(
      stack.shownPosition.y, 0, accuracy: 1, "なめらかな頼みは、差分が揃う前に区画の頭へ一瞬で飛ばない")
    let list = list!
    let zone = { list.diff(of: readme)?.comments?.zone(thread: "T_ren") }
    pumpMain(
      until: {
        zone()?.isHighlighted == true && list.stack.visibleSections.contains(AnyHashable(readme))
      },
      "スレッドが見える位置に来て強調される")
    pumpMain(
      until: { zone()?.isHighlighted == false },
      timeout: Theme.Motion.editorPrThreadHighlight + 3, "決まった時間で強調が消える")
  }

  /// 未用意の区画で置けないスレッド（レビューのやりとりに無いスレッド）をなめらかに見せようとすると、代わりにその区画の頭へ送る。
  func testSmoothRevealOfAnUnplaceableThreadScrollsToTheSection() throws {
    list.followMarks { _ in false }
    let readme = try key("README.md")
    let list = list!
    pumpMain(
      until: { !list.stack.visibleSections.contains(AnyHashable(readme)) },
      "前提: README.md は見えていない")
    list.reveal(.thread("T_gone", comment: "C_gone"), in: readme, motion: .editorSmooth)
    pumpMain(until: { list.stack.visibleSections.contains(AnyHashable(readme)) }, "区画の頭へ送る")
  }

  /// 概要の一覧は確認済みのファイルを最初から畳んで開き、一覧表示中の確認済みの変化にも追従する（手で開き直したファイルは畳まない）。
  func testOverviewListOpensWithViewedCollapsedAndFollowsViewedChanges() throws {
    let state = try XCTUnwrap(scene.panel.state)
    let emit = try key("src/agent/EmitBuffer.swift")
    let hooks = try key("src/agent/StateHooks.swift")
    XCTAssertTrue(list.isCollapsed(emit), "確認済みのファイルは最初から畳んである")
    XCTAssertFalse(list.isCollapsed(hooks), "未確認のファイルは開いている")

    list.setCollapsed(false, of: emit)
    XCTAssertFalse(list.isCollapsed(emit), "手で開き直せる")

    state.setViewed(true, paths: ["src/agent/StateHooks.swift"])
    pumpMain(until: { self.list.isCollapsed(hooks) }, "確認済みにしたファイルは自動で畳む")
    XCTAssertFalse(list.isCollapsed(emit), "手で開き直したファイルは開いたまま")

    state.setViewed(false, paths: ["src/agent/StateHooks.swift"])
    pumpMain(until: { !self.list.isCollapsed(hooks) }, "確認済みを外したファイルは自動で開く")
  }

  /// 一覧の見出しのパスで個別へ入り、個別の見出しの「概要」で同じ概要の一覧へ戻ると、区画の状態とスクロール位置が残る。
  func testHeaderPathOpensSingleAndBackReturnsToSameOverviewListKeepingState() throws {
    let pane = scene.pane
    let emit = try key("src/agent/EmitBuffer.swift")
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    list.setCollapsed(false, of: emit)
    list.stack.scroll(toSection: AnyHashable(readme), motion: .instant)
    stack.place.flush()
    let beforeY = stack.shownPosition.y
    XCTAssertGreaterThan(beforeY, 0, "前提: 下へスクロールしている")

    pane.headerDidPress(readme, .path)
    XCTAssertEqual(pane.diff?.id, readme, "パスで個別の差分が開く")
    XCTAssertEqual(pane.diffList?.headerValue(readme)?.navigation, .back(.overview))
    XCTAssertEqual(scene.panel.selection, .file("README.md"))

    pane.headerDidPress(readme, .back)
    XCTAssertIdentical(pane.diffList, list, "同じ概要の一覧へ戻る")
    XCTAssertFalse(list.isCollapsed(emit), "手で開いた区画の状態が残る")
    XCTAssertEqual(stack.shownPosition.y, beforeY, accuracy: 1, "スクロールの位置が残る")
    XCTAssertEqual(scene.panel.selection, .overview, "左の列も概要に戻る")
  }

  /// 概要の絵の未解決スレッド押下とレビューポップアップの未送信コメント行は、確認済みで畳んだファイルも開いて概要の一覧で
  /// 強調し（別ファイルの確認済み変化で畳まれ直さない）、左列を概要・焦点を本文へ移す。
  func testThreadShowAndPendingCommentRevealInOverviewList() throws {
    let pane = scene.pane
    let state = try XCTUnwrap(scene.panel.state)
    let overview = try XCTUnwrap(list.lead as? PrOverviewZone)
    let readme = try key("README.md")
    let hooks = try key("src/agent/StateHooks.swift")
    state.setViewed(true, paths: ["README.md"])
    pumpMain(until: { self.list.isCollapsed(readme) }, "前提: 確認済みで畳まれる")

    overview.zone(.pressed(PrOverviewControl.place("T_ren")))
    XCTAssertIdentical(pane.diffList, list, "一覧のまま")
    XCTAssertFalse(list.isCollapsed(readme), "確認済みで畳んでいたファイルを開く")
    XCTAssertTrue(window.firstResponder === list.stack.responder, "本文へ焦点を移す")
    pumpMain(
      until: { self.list.diff(of: readme)?.comments?.zone(thread: "T_ren")?.isHighlighted == true },
      "スレッドが見えて強調される")
    state.setViewed(true, paths: ["src/agent/StateHooks.swift"])
    pumpMain(until: { self.list.isCollapsed(hooks) }, "別ファイルが畳まれる")
    XCTAssertFalse(list.isCollapsed(readme), "スレッドジャンプで開いたファイルは直後に畳まれ直さない")
    state.setViewed(false, paths: ["src/agent/StateHooks.swift"])

    let head = try XCTUnwrap(state.content?.headCommit)
    var added = false
    XCTAssertTrue(
      state.writeReview(
        .addThread(
          path: "src/agent/StateHooks.swift", lines: .at(.new, 12), commit: head, body: "未送信")
      ) { _ in added = true }, "前提: 未送信のコメントを追加する")
    pumpMain(until: { added && !state.pendingComments.isEmpty }, "前提: 未送信のコメントが一覧に出る")
    let pending = try XCTUnwrap(state.pendingComments.first)
    pane.headerDidPress(readme, .path)
    XCTAssertEqual(pane.diff?.id, readme, "前提: 個別の差分にいる")
    pane.reviewPopup.toggle()
    XCTAssertTrue(pane.reviewPopup.isOpen, "前提: ポップアップが開いている")
    pane.reviewPopup.press(pending)
    XCTAssertFalse(pane.reviewPopup.isOpen, "ポップアップが閉じる")
    XCTAssertIdentical(pane.diffList, list, "未送信コメント行から概要の一覧へ戻る")
    XCTAssertEqual(scene.panel.selection, .overview, "左列の選択が概要に戻る")
    XCTAssertTrue(window.firstResponder === list.stack.responder, "本文へ焦点が移る")
    let target = try key(pending.path)
    pumpMain(
      until: {
        self.list.diff(of: target)?.comments?.zone(thread: pending.thread)?.isHighlighted == true
      }, "未送信コメントのスレッドが見えて強調される")
  }

  /// キー v は PR の個別の差分だけで働き、概要の一覧では働かない。
  func testViewedKeyWorksOnlyInSingle() throws {
    let pane = scene.pane
    let state = try XCTUnwrap(scene.panel.state)
    let hooks = try key("src/agent/StateHooks.swift")
    pane.focusEditor()
    XCTAssertFalse(pane.handleViewedKey(.key("v", [])), "概要の一覧では v は働かない")
    XCTAssertFalse(state.isViewed("src/agent/StateHooks.swift"))

    pane.headerDidPress(hooks, .path)
    XCTAssertTrue(pane.handleViewedKey(.key("v", [])), "個別の差分では v が働く")
    XCTAssertTrue(state.isViewed("src/agent/StateHooks.swift"))
  }

  /// 左列のツリー・リスト表示の切替に、概要の一覧のファイル順が追従する。
  func testOverviewListOrderFollowsTreeMode() throws {
    let state = try XCTUnwrap(scene.panel.state)
    let treeOrder = state.changedFiles.order(asTree: true).files.map(\.path)
    let listOrder = state.changedFiles.order(asTree: false).files.map(\.path)
    XCTAssertNotEqual(treeOrder, listOrder, "前提: ツリーとリストで並びが違う")
    XCTAssertEqual(list.files.map(\.path), treeOrder)
    scene.panel.toggleViewAsTree()
    XCTAssertEqual(list.files.map(\.path), listOrder, "リスト表示へ切り替えると一覧の並びが追従する")
  }

  /// 本体の上端の帯の高さは、概要の絵が見えている間は 0、下へスクロールして概要の絵が画面外へ出ると見出しの高さになる。
  func testBodyBandHeightTracksWhetherOverviewIsVisibleAtTop() throws {
    let pane = scene.pane
    pane.layoutSubtreeIfNeeded()
    XCTAssertEqual(pane.bodyBandHeight, 0, "概要の絵が見えている間は 0")
    XCTAssertEqual(pane.shell.bodyBandHeight, 0)

    list.followMarks { _ in false }
    let readme = try key("README.md")
    list.stack.scroll(toSection: AnyHashable(readme), motion: .instant)
    pumpMain(
      until: {
        pane.layoutSubtreeIfNeeded()
        return pane.bodyBandHeight == Theme.Layout.editorDiffHeader
      }, "概要の絵が上へ出ると見出しの高さになる")
    XCTAssertEqual(pane.shell.bodyBandHeight, Theme.Layout.editorDiffHeader)
  }
}
