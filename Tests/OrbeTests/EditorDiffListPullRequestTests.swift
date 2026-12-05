import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧（fixture の PR #131 の全変更ファイルの一覧。先頭に概要の絵の区画）の働き——確認済みの印への畳みの追従と、
/// スレッドをなめらかに見せて強調する見せ方と、ファイルごとの未解決のスレッドの数。
///
/// 壊れると何が起きるか。確認済みにしたファイルが畳まれない・確認済みを外しても開かない。手で開き直したファイルが、ほかの
/// ファイルの印を変えただけで畳まれ直す。印を変えるたびに区画の列を何度も置き直す。「表示」でスレッドへ移るとき、区画の頭へ
/// 一瞬で飛んでから送られる・スレッドが強調されない・強調が消えない。置けないスレッドへ移ろうとすると、画面がどこへも
/// 動かない。ファイルごとの未解決の数が、スレッドのあるファイルで 0 になる。
@MainActor
final class EditorDiffListPullRequestTests: OrbeTestCase {
  private var scene: PrFixtures.Scene!
  private var window: NSWindow!
  private var list: EditorDiffList!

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
    pumpMain(until: { scene.isReady }, "前提: PR の中身とレビュー・チェックの結果が揃う")
    list = try XCTUnwrap(try scene.openOverviewList(), "前提: 概要の一覧が開く")
    scene.pane.layoutSubtreeIfNeeded()
    let list = list!
    pumpMain(until: { !list.stack.visibleSections.isEmpty }, "前提: 区画が見える")
  }

  override func tearDown() {
    window?.contentView = nil
    scene?.cleanup()
    super.tearDown()
  }

  private func key(_ path: String) throws -> EditorDiff.Key {
    try XCTUnwrap(list.files.first { $0.path == path }, "前提: \(path) の区画がある")
  }

  /// 印の付いたファイルは畳み、外れたファイルは開く。合わせた後に手で開き直した区画は、ほかのファイルの印が変わっても
  /// 開いたままで、次に自分の印が変わったときだけ合わせ直す。区画の列を並びへ置き直すのは、印に合わせるたびに 1 回だけ。
  func testSectionsFollowMarksOnlyWhenTheirOwnMarkChanges() throws {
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

  /// 畳んであったファイルのスレッドをなめらかに見せると、区画が開き、そのスレッドが見える位置に来て強調され、決まった時間で
  /// 強調が消える。
  func testSmoothRevealOpensTheSectionAndHighlightsTheThreadForAWhile() throws {
    let readme = try key("README.md")
    list.followMarks { $0 == readme }
    XCTAssertTrue(list.isCollapsed(readme), "前提: README.md は畳んである")

    list.reveal(
      .thread("T_ren", comment: "C_21", highlight: true), in: readme, motion: .editorSmooth)
    XCTAssertFalse(list.isCollapsed(readme), "区画を開く")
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

  /// 置けないスレッド（PR のレビューのやりとりに無いスレッド）をなめらかに見せようとすると、代わりにその区画の頭へ送る。
  func testSmoothRevealOfAnUnplaceableThreadScrollsToTheSection() throws {
    let readme = try key("README.md")
    XCTAssertFalse(
      list.stack.visibleSections.contains(AnyHashable(readme)), "前提: README.md は見えていない")
    list.reveal(.thread("T_gone", comment: "C_gone"), in: readme, motion: .editorSmooth)
    let list = list!
    pumpMain(until: { list.stack.visibleSections.contains(AnyHashable(readme)) }, "区画の頭へ送る")
  }

  /// 未解決のスレッドの数は、スレッドのあるファイルごとに数える（解決済みは数えない）。
  func testUnresolvedCountsArePerFile() throws {
    let state = try XCTUnwrap(scene.panel.state)
    XCTAssertEqual(
      state.placements.unresolvedCounts, ["README.md": 1, "src/agent/StateHooks.swift": 1])
  }
}
