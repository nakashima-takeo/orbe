import AppKit
import OrbeEditorCore
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 「すべての変更」の結合境界——`ScmPanel.file(of:)` 経由の見出しバッジと開ける可否、戻り先保持・手放し、
/// 0 件時の「変更なし」表示、狭幅時の上のバーの一覧タイトル下限幅。
extension SourceControlPaneTests {
  /// 「すべての変更」一覧の各区画見出しは `ScmChanges.all` 由来の状態の字と開ける可否を表示し、
  /// 未追跡ファイルをステージすると集合ハッシュ不変のまま見出しの状態の字が `U` → `A` へ更新される。
  func testAllChangesHeadersReflectCombinedBadgesAndUpdateWhenUntrackedIsStaged() throws {
    let repo = try TempGitRepo()
    try repo.write("du.txt", "orig\n")
    XCTAssertTrue(repo.git(["add", "du.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "du"]).isSuccess)

    // AM / AD / DU / U の 4 状態を用意する。
    try repo.write("am.txt", "v1\n")
    XCTAssertTrue(repo.git(["add", "am.txt"]).isSuccess)
    try repo.write("am.txt", "v2\n")
    try repo.write("ad.txt", "gone\n")
    XCTAssertTrue(repo.git(["add", "ad.txt"]).isSuccess)
    try FileManager.default.removeItem(at: repo.url("ad.txt"))
    XCTAssertTrue(repo.git(["rm", "-q", "du.txt"]).isSuccess)
    try repo.write("du.txt", "recreated\n")
    try repo.write("u.txt", "new\n")

    let hosted = host(repo)
    pumpMain(until: { hosted.pane.diffList?.files.count == 4 }, "前提: すべての変更に 4 ファイル")
    let list = try XCTUnwrap(hosted.pane.diffList)
    func header(_ path: String) -> DiffFileHeader? {
      list.headerValue(EditorDiff.Key(root: repo.root, path: path, kind: .allChanges))?.header
    }
    XCTAssertEqual(header("am.txt")?.badge, .added)
    XCTAssertEqual(header("am.txt")?.canOpenFile, true)
    XCTAssertEqual(header("ad.txt")?.badge, .deleted)
    XCTAssertEqual(header("ad.txt")?.canOpenFile, false)
    XCTAssertEqual(header("du.txt")?.badge, .modified)
    XCTAssertEqual(header("du.txt")?.canOpenFile, true)
    XCTAssertEqual(header("u.txt")?.badge, .untracked)

    // 未追跡をステージしても集合は変わらず同じ一覧インスタンスのまま、見出しバッジだけ U → A へ更新される。
    XCTAssertTrue(repo.git(["add", "u.txt"]).isSuccess)
    pumpMain(until: { header("u.txt")?.badge == .added }, "見出しのバッジが U → A に更新される")
    XCTAssertTrue(hosted.pane.diffList === list, "集合不変なので一覧を作り直さない")
  }

  /// 「すべての変更」からパスで入った個別をステージして区分移り追従が起きた後に「一覧」を押すと、同じ「すべての変更」へ戻る。
  /// 一方「すべての変更」保持中に左列のファイル行を押すと保持を手放し、「一覧」はその区分の一覧へ戻る。
  func testAllChangesReturnListFollowsStageAndReleasesOnSidebarFileClick() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("b.txt", "other\n")
    let hosted = host(repo)
    let editor = hosted.tab.group.editor
    pumpMain(until: { hosted.pane.diffList?.files.count == 2 }, "前提: すべての変更に 2 ファイル")
    let allList = try XCTUnwrap(hosted.pane.diffList)
    let aAll = allList.files[0]
    let bAll = allList.files[1]
    allList.setCollapsed(true, of: bAll)

    // パスから個別へ入り、ステージして追従した後に戻っても同一インスタンス＆畳みを保つ。
    try XCTUnwrap(allList.headers[aAll]).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id.kind, .workingTree)
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.pane.diff?.id.kind == .staged }, "ステージ済みの個別へ追従")
    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.headers[single.files[0]]).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === allList, "同じ「すべての変更」一覧へ戻る")
    XCTAssertTrue(allList.isCollapsed(bAll), "別ファイルの畳みを保つ")

    // 「すべての変更」表示中に左列のファイル行を押すと、戻り先は該当区分になり保持中の「すべての変更」を手放す。
    hosted.scm.click(try row(hosted, .staged, "a.txt"), in: hosted.scm.layout)
    XCTAssertEqual(
      hosted.pane.diff?.id, EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged))
    XCTAssertNil(editor.heldDiffList(on: .changes), "左列のファイル行は「すべての変更」の保持を手放す")
    let fromSidebar = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(fromSidebar.headers[fromSidebar.files[0]]).zone(.pressed(DiffHeaderControl.back))
    XCTAssertEqual(hosted.pane.shownScmList, .section(.staged), "左列ファイル行からは区分一覧へ戻る")
  }

  /// 変更 0 件の git リポジトリで Changes を出すと「変更なし」画面（`faceHost`）が描かれ、
  /// 0 件時に行なし個別から「一覧」を押しても差分を閉じて「変更なし」へ戻る。
  func testZeroChangesAndRowlessBackAtZeroChangesShowEmptyView() throws {
    let repo = try TempGitRepo()
    let hosted = host(repo)
    pumpMain(until: { hosted.scm.rowsVersion > 0 }, "status 取得完了")
    hosted.pane.layoutSubtreeIfNeeded()
    XCTAssertNil(hosted.pane.diffList)
    XCTAssertFalse(hosted.pane.faceHost.isHidden, "0 件時は「変更なし」を表示する")
    pumpMain(until: { (try? self.isBlank(hosted.pane.faceHost)) == false }, "「変更なし」が描画される")

    // 行の無いファイルを openDiff で開いたあと「一覧」を押すと、戻り先が無いので差分を閉じて「変更なし」へ戻る。
    let key = EditorDiff.Key(root: repo.root, path: "a.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(key)
    XCTAssertEqual(hosted.pane.diff?.id, key)
    XCTAssertTrue(hosted.pane.faceHost.isHidden, "前提: 個別表示中は空表示を隠す")

    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.headers[key]).zone(.pressed(DiffHeaderControl.back))
    hosted.pane.layoutSubtreeIfNeeded()
    XCTAssertNil(hosted.pane.diffList, "0 件時は戻り先が無く差分を閉じる")
    XCTAssertFalse(hosted.pane.faceHost.isHidden, "再び「変更なし」を表示する")
  }

  /// 左列を閉じた狭幅の上のバーで `.list(.allChanges)` / `.list(.section(...))` の項目ボタンは
  /// `EditorReadableName` により読める下限幅を保ち、`▾` だけの幅へ潰れない。
  func testNarrowBarKeepsReadableTitleFloorForAllChangesAndSectionLists() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    pumpMain(until: { hosted.pane.shownScmList == .allChanges }, "前提: すべての変更の一覧")
    hosted.pane.toggleSidebar()
    pumpMain(
      until: { hosted.pane.shell.currentItem == .list(.allChanges) },
      "左列を閉じると上のバーに「すべての変更」が出る")

    // 読める下限幅の参照: 「す…」単体の描画幅 + ▾ 装飾分より大きいこと。
    let floorHost = NSHostingView(
      rootView: Text("す…").font(Font.theme.editorItemButtonName).fixedSize())
    let floorTextWidth = floorHost.fittingSize.width
    XCTAssertGreaterThan(floorTextWidth, 12, "前提: 下限 1 字＋「…」の幅が測れる")

    // 狭い窓幅（ブランチ札等を落とさせる幅）にしても、項目ボタンは「す…」を含めた幅を下回らない。
    let narrowWidth: CGFloat = 280
    hosted.window.setContentSize(NSSize(width: narrowWidth, height: 400))
    hosted.pane.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: 400)
    hosted.pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { (hosted.pane.itemButtonFrame?.width ?? 0) > 0 }, "項目ボタンの枠が測れる")
    let allChangesWidth = try XCTUnwrap(hosted.pane.itemButtonFrame).width
    // ▾（10pt）＋余白（14pt）＋文字下限幅（floorTextWidth）が確保される。
    XCTAssertGreaterThanOrEqual(
      allChangesWidth, floorTextWidth + 20,
      "狭幅でも「すべての変更」ボタンが 0 字（▾ のみ）へ潰れず読める下限幅を保つ")

    // 区分一覧へ切り替えても同じく読める下限幅を保つ。
    hosted.scm.click(
      try XCTUnwrap(hosted.scm.layout.index[.section(.staged)]), in: hosted.scm.layout)
    pumpMain(
      until: { hosted.pane.shell.currentItem == .list(.section(.staged)) },
      "ステージ済み一覧へ切り替わる")
    hosted.pane.layoutSubtreeIfNeeded()
    nextTurn()
    let stagedWidth = try XCTUnwrap(hosted.pane.itemButtonFrame).width
    XCTAssertGreaterThanOrEqual(
      stagedWidth, floorTextWidth + 20, "狭幅でも区分一覧ボタンが読める下限幅を保つ")
  }

  /// `view` が何も描かない（全画素が透明）。
  private func isBlank(_ view: NSView) throws -> Bool {
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.bitmapData)
    return !(0..<(rep.bytesPerRow * rep.pixelsHigh)).contains { data[$0] != 0 }
  }
}
