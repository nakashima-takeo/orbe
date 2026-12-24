import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// diff を開いたときの位置——最初の変更区間を削除行まで含めて見せ、開いた時点に追いついた並びで 1 回だけ送る。壊れると、
/// 削除だけの変更の削除行が画面の外に切れる・変更の無い diff が後から跳ぶ・エージェントが書いた直後の diff が変更へ
/// 送られない・最初の変更へ送る前の画面で色を待ってしまい、送った先が無色で出る・変更のすぐ上の長い行が画面を埋めて、
/// 開いたときに最初の変更が見えない。
extension EditorDiffTests {
  /// 最初の変更区間が削除だけなら、上の文脈の行から削除行の終わりまでを見せる——中ほどの区間は収まれば中央に置いて
  /// 最後の削除行まで見え、末尾の区間も削除行まで見える。インラインでも並列（右の詰め物）でも同じ。
  func testADeletionOnlyFirstChangeOpensWithTheRemovedLinesInView() throws {
    let lines = (0..<200).map { "line \($0)" }
    try repo.write("middle.txt", lines.joined(separator: "\n") + "\n")
    try repo.write("tail.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    try repo.write("middle.txt", (lines[..<100] + lines[118...]).joined(separator: "\n") + "\n")
    try repo.write("tail.txt", lines[..<190].joined(separator: "\n") + "\n")
    // 本体の上端の見出しの下に、文脈 1 行と削除 18 行が収まる高さ。
    let (tab, window) = tab(height: 440)
    for mode in [EditorDiff.Mode.inline, .side] {
      resize(window, width: mode == .side ? Self.sideWidth : 900)
      for (path, boundary) in [("middle.txt", 100), ("tail.txt", 190)] {
        let diff = try tab.group.editor.openDiff(id(path, .workingTree))
        pumpMain(
          until: { diff.placement == .placed && diff.newSurface != nil },
          "\(mode) \(path): 最初の変更区間へ送る")
        let surface = try engine(diff.newSurface)
        surface.flush()
        let (first, visible) = surface.viewportLines
        let rows = surface.rows
        XCTAssertGreaterThan(visible, 19, "前提: 文脈 1 行と削除 18 行が収まる")
        XCTAssertLessThanOrEqual(
          Double(first), rows.unit(ofLine: boundary - 1), "\(mode) \(path): 上の文脈の行から")
        XCTAssertGreaterThanOrEqual(
          Double(first + visible), rows.unit(ofLine: boundary), "\(mode) \(path): 削除行の終わりまで見える")
        tab.group.editor.closeDiff(on: .changes)
      }
    }
  }

  /// 最初の変更区間の上の文脈の行が、見えている高さより高く折り返していても、開いたときに変更区間（削除行と追加の行）が
  /// 画面に入る——見せる範囲は、文脈の行の最後の段から始まる。
  func testAFirstChangeBelowATallWrappedContextLineOpensInView() throws {
    let tall = (0..<900).map { "w\($0)" }.joined(separator: " ")
    try repo.write("tall.txt", "\(tall)\nold\nend\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "tall"]).isSuccess)
    try repo.write("tall.txt", "\(tall)\nnew\nend\n")
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("tall.txt", .workingTree))
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "最初の変更区間へ送る")
    let surface = try engine(diff.newSurface)
    surface.flush()
    let (first, visible) = surface.viewportLines
    let rows = surface.rows
    XCTAssertGreaterThan(
      Double(rows.segments(ofLine: 0)), Double(visible), "前提: 上の文脈の行は見えている高さより高い")
    XCTAssertEqual(removedLines(rows), [1], "前提: 行 1 の前に削除行")
    XCTAssertGreaterThanOrEqual(rows.unit(ofBlock: 0), Double(first), "削除行の上端が見える")
    XCTAssertLessThanOrEqual(rows.unit(ofLine: 1) + 1, Double(first + visible), "追加の行の下端まで見える")
  }

  /// 変更の無い状態で開いた diff は、後から変更が現れても見えている位置が動かない（開いている文書と共有する面も動かない）。
  func testADiffOpenedWithoutChangesDoesNotJumpWhenAChangeAppears() throws {
    var lines = (0..<300).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    let (tab, _) = tab()
    let diff = try tab.group.editor.openDiff(id("long.txt", .workingTree))
    pumpMain(until: { diff.placement == .placed }, "位置を決める")
    let surface = try engine(diff.newSurface)
    surface.flush()
    XCTAssertEqual(surface.viewport.top, RowPosition(line: 0), "前提: 変更が無いので先頭")
    lines[250] = "changed 250"
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    waitRows(diff, "変更が現れる") { $0.style(ofLine: 250) == DiffStyle.added }
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y, 0, "現れた変更へ跳ばない")
  }

  /// 監視の知らせより先に開いた diff も、開いた時点の中身に追いついてから最初の変更へ送る——エージェントがファイルを書いた
  /// 直後の作業ツリー diff（開いている文書）も、`git add` の直後のステージ済み diff も。
  func testADiffOpenedRightAfterAWriteRevealsTheWrittenChange() throws {
    var lines = (0..<300).map { "line \($0)" }
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("long.txt"), as: .pinned)
    XCTAssertTrue(document.waitUntilCaughtUp())
    pumpMain(until: { document.baseline != nil }, "前提: 文書が index の底を持つ")

    lines[250] = "changed 250"
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    let working = try tab.group.editor.openDiff(id("long.txt", .workingTree))
    pumpMain(until: { working.placement == .placed }, "作業ツリー: 位置を決める")
    let surface = try engine(working.newSurface)
    surface.flush()
    XCTAssertTrue(shows(surface, line: 250), "作業ツリー: 書いた変更が見える")

    lines[260] = "staged 260"
    try repo.write("long.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "long.txt"]).isSuccess)
    let staged = try tab.group.editor.openDiff(id("long.txt", .staged))
    pumpMain(until: { staged.placement == .placed && staged.newSurface != nil }, "ステージ済み: 位置を決める")
    let stagedSurface = try engine(staged.newSurface)
    stagedSurface.flush()
    XCTAssertTrue(shows(stagedSurface, line: 260), "ステージ済み: add した変更が見える")
  }

  /// ステージ済みの rename を、根のサービスの status が rename を知る前に開いても、status で決まる元パスの HEAD が届いてから
  /// 初めての位置を決め、実際の変更へ送る（元パスの HEAD 抜きの「全部追加」の仮の並びで決めない）。
  func testAStagedRenameOpenedBeforeTheStatusKnowsItRevealsTheRealChange() throws {
    let fixture = try GitHangFixture()
    try writeSlowFile()
    var lines = (0..<300).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "long"]).isSuccess)
    let (tab, _) = tab()
    let files = RootFiles.shared(for: repo.root)
    pumpMain(until: { files.status != nil }, "前提: rename の前の status を持つ")

    // rename の前の index を読んだ status の読みを、clean filter で止めておく。止まっている間、次の読みは始まらない（終わった
    // 後に 1 本へ畳まれる）ので、diff を開いた時点の status は、必ず rename を知らない。
    try holdStatus(of: files, by: fixture)
    XCTAssertTrue(repo.git(["mv", "a.txt", "b.txt"]).isSuccess)
    lines[250] = "changed 250"
    try repo.write("b.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    let diff = try tab.group.editor.openDiff(id("b.txt", .staged))
    XCTAssertNil(files.status?.entries["b.txt"], "前提: status は rename をまだ知らない")
    pumpMain(
      until: {
        [RootFiles.Version(path: "b.txt", revision: .index), .init(path: "b.txt", revision: .head)]
          .allSatisfy { files.state(of: $0) != nil }
      }, "前提: index と HEAD の版が届く")
    fixture.release()
    pumpMain(until: { diff.placement == .placed && diff.newSurface != nil }, "位置を決める")
    XCTAssertEqual(
      diff.revisionHunks, [LineHunk(oldStart: 251, oldCount: 1, newStart: 251, newCount: 1)],
      "元パスの HEAD との差で決める")
    let surface = try engine(diff.newSurface)
    surface.flush()
    XCTAssertTrue(shows(surface, line: 250), "実際の変更が見える")
  }

  /// 初めて見せる前の色の待ちは、追いつく前に出る画面の配置では始めず、初めて位置を決めた画面の配置で始める（開いている
  /// 文書の作業ツリー diff は、追いつく前から並びが出る）。
  func testTheFirstColorsWaitStartsOnlyAtTheFirstPlacedView() throws {
    let fixture = try GitHangFixture()
    try writeSlowFile()
    var lines = (0..<300).map { "line \($0)" }
    try repo.write("w.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "w"]).isSuccess)
    lines[250] = "changed"
    try repo.write("w.txt", lines.joined(separator: "\n") + "\n")
    let (tab, _) = tab()
    let document = try tab.group.editor.open(repo.url("w.txt"), as: .pinned)
    pumpMain(until: { document.hunks.count == 1 && document.hunksAreCurrent }, "前提: ハンクが届く")

    try holdStatus(of: RootFiles.shared(for: repo.root), by: fixture)
    let diff = try tab.group.editor.openDiff(id("w.txt", .workingTree))
    pumpMain(until: { diff.content == .ready }, "前提: 追いつく前から見せられる")
    tab.group.view.layoutSubtreeIfNeeded()
    XCTAssertNotEqual(diff.placement, .placed, "前提: まだ位置を決めていない")
    XCTAssertFalse(diff.hasBeenShown, "追いつく前の画面では待たない")
    fixture.release()
    pumpMain(until: { diff.placement == .placed }, "位置を決める")
    tab.group.view.layoutSubtreeIfNeeded()
    XCTAssertTrue(diff.hasBeenShown, "位置を決めた画面で待つ")
  }

  /// `holdStatus` のための、filter 付きのファイル（コミットしておく）。
  private func writeSlowFile() throws {
    try repo.write(".gitattributes", "slow.txt filter=slow\n")
    try repo.write("slow.txt", "s\n")
  }

  /// status の読み取りだけを、`fixture` を解放するまで止める——stat の変わった filter 付きのファイルを、status は clean を通して
  /// 比べ直す（版の取り直しは作業ツリーを読まない）。
  private func holdStatus(of files: RootFiles, by fixture: GitHangFixture) throws {
    let clean = try fixture.installScript("clean.sh", body: fixture.waitingBody + "\ncat")
    XCTAssertTrue(repo.git(["config", "filter.slow.clean", clean]).isSuccess)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: repo.url("slow.txt").path)
    files.requestStatusRefresh()
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: status の読み取りが止まっている")
  }
}
