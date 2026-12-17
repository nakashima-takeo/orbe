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
    try XCTUnwrap(allList.header(of: aAll)).zone(.pressed(DiffHeaderControl.path))
    XCTAssertEqual(hosted.pane.diff?.id.kind, .workingTree)
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { hosted.pane.diff?.id.kind == .staged }, "ステージ済みの個別へ追従")
    let single = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(single.header(of: single.files[0])).zone(.pressed(DiffHeaderControl.back))
    XCTAssertTrue(hosted.pane.diffList === allList, "同じ「すべての変更」一覧へ戻る")
    XCTAssertTrue(allList.isCollapsed(bAll), "別ファイルの畳みを保つ")

    // 「すべての変更」表示中に左列のファイル行を押すと、戻り先は該当区分になり保持中の「すべての変更」を手放す。
    hosted.scm.click(try row(hosted, .staged, "a.txt"), in: hosted.scm.layout)
    XCTAssertEqual(
      hosted.pane.diff?.id, EditorDiff.Key(root: repo.root, path: "a.txt", kind: .staged))
    XCTAssertNil(editor.heldDiffList(on: .changes), "左列のファイル行は「すべての変更」の保持を手放す")
    let fromSidebar = try XCTUnwrap(hosted.pane.diffList)
    try XCTUnwrap(fromSidebar.header(of: fromSidebar.files[0])).zone(
      .pressed(DiffHeaderControl.back))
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
    try XCTUnwrap(single.header(of: key)).zone(.pressed(DiffHeaderControl.back))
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

    // 読める下限幅の参照: 現在の言語の実タイトル先頭 1 字＋「…」の幅 + 実トークン装飾幅（36pt）。
    let language = hosted.pane.localization.language
    let decoration =
      Theme.Layout.editorItemButtonPadX * 2 + Theme.Layout.editorItemButtonGap
      + Theme.Layout.editorItemButtonCaret
    func floorWidth(of key: L10nKey) -> CGFloat {
      let title = L10n.string(key, language)
      let sample = title.count > 2 ? String(title.prefix(1)) + "…" : title
      return NSHostingView(
        rootView: Text(sample).font(Font.theme.editorItemButtonName).fixedSize()
      ).fittingSize.width
    }
    let allChangesFloor = floorWidth(of: .editorScmAllChanges)
    let stagedFloor = floorWidth(of: .editorScmListTitleStaged)
    XCTAssertGreaterThan(allChangesFloor, 10, "前提: 下限 1 字＋「…」の幅が測れる")

    // 狭い窓幅（ブランチ札等を落とさせる幅）にしても、項目ボタンは先頭 1 字＋「…」と装飾幅を下回らない。
    let narrowWidth: CGFloat = 280
    hosted.window.setContentSize(NSSize(width: narrowWidth, height: 400))
    hosted.pane.frame = NSRect(x: 0, y: 0, width: narrowWidth, height: 400)
    hosted.pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { (hosted.pane.itemButtonFrame?.width ?? 0) > 0 }, "項目ボタンの枠が測れる")
    let allChangesWidth = try XCTUnwrap(hosted.pane.itemButtonFrame).width
    XCTAssertGreaterThanOrEqual(
      allChangesWidth, allChangesFloor + decoration - 0.5,
      "狭幅でも「すべての変更」ボタンが「…」のみへ潰れず読める下限幅を保つ")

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
      stagedWidth, stagedFloor + decoration - 0.5,
      "狭幅でも区分一覧ボタンが読める下限幅を保つ")
  }

  /// status 再構築中（`changesArePending == true`）に帯「すべて表示」・⌘P 親行（`openScmList`）・
  /// 個別の「一覧」を押しても、左列の選択同期が黙殺されず本体の一覧と揃う。初回構築前の一覧開きも行の到着時に揃う。
  func testListRevealSyncsSelectionWhileChangesArePending() throws {
    let repo = try TempGitRepo()
    try repo.write("s.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "s.txt"]).isSuccess)
    try repo.write("a.txt", "edited\n")
    let hosted = host(repo)
    pumpMain(
      until: { hosted.pane.shownScmList == .allChanges && !hosted.scm.changesArePending },
      "前提: すべての変更一覧が揃う")

    // 1. 帯「すべて表示」: ステージ済み一覧で status 再構築中に押しても .allChanges が選ばれる。
    hosted.scm.click(
      try XCTUnwrap(hosted.scm.layout.index[.section(.staged)]), in: hosted.scm.layout)
    XCTAssertEqual(hosted.scm.selection, .section(.staged))
    let lead = try XCTUnwrap(hosted.pane.diffList?.lead)
    hosted.scm.statusDidChange()
    XCTAssertTrue(hosted.scm.changesArePending, "前提: status 再構築中")
    lead.zone(.pressed(ScmListLead.Action.showAll))
    XCTAssertEqual(hosted.pane.shownScmList, .allChanges)
    XCTAssertEqual(hosted.scm.selection, .allChanges, "再構築中でも「すべて表示」で左列が同期する")
    pumpMain(until: { !hosted.scm.changesArePending }, "再構築完了後も同期を保つ")
    XCTAssertEqual(hosted.scm.selection, .allChanges)

    // 2. ⌘P 親行（openScmList）: 再構築中に区分一覧を開いても左列が同期する。
    hosted.scm.statusDidChange()
    XCTAssertTrue(hosted.scm.changesArePending)
    hosted.pane.openScmList(.section(.changes), .browse)
    XCTAssertEqual(hosted.pane.shownScmList, .section(.changes))
    XCTAssertEqual(hosted.scm.selection, .section(.changes), "再構築中でも openScmList で左列が同期する")
    pumpMain(until: { !hosted.scm.changesArePending }, "再構築完了")
    XCTAssertEqual(hosted.scm.selection, .section(.changes))

    // 3. 個別の「一覧」: 再構築中に戻っても左列が戻り先一覧へ同期する。
    hosted.scm.click(try row(hosted, .changes, "a.txt"), in: hosted.scm.layout)
    let single = try XCTUnwrap(hosted.pane.diffList)
    let key = try XCTUnwrap(hosted.pane.diff?.id)
    hosted.scm.statusDidChange()
    XCTAssertTrue(hosted.scm.changesArePending)
    try XCTUnwrap(single.header(of: key)).zone(.pressed(DiffHeaderControl.back))
    XCTAssertEqual(hosted.pane.shownScmList, .section(.changes))
    XCTAssertEqual(hosted.scm.selection, .section(.changes), "再構築中でも「一覧」で左列が同期する")
    pumpMain(until: { !hosted.scm.changesArePending }, "再構築完了")
    XCTAssertEqual(hosted.scm.selection, .section(.changes))

    // 4. 初回構築前（layout が空）に一覧を表示して revealListRow した場合は、最初の行の組が届いた時点で左列が同期する。
    let fresh = host(repo)
    XCTAssertTrue(fresh.scm.layout.items.isEmpty)
    XCTAssertTrue(fresh.scm.changesArePending)
    try fresh.tab.group.editor.showDiffList(.section(.staged), files: [], lead: nil)
    fresh.pane.revealListRow(.section(.staged))
    XCTAssertEqual(fresh.pane.shownScmList, .section(.staged))
    pumpMain(until: { !fresh.scm.changesArePending }, "初回の行の組が届く")
    XCTAssertEqual(fresh.scm.selection, .section(.staged), "初回構築後に保留していた一覧行が選ばれる")
  }

  /// status 再構築中（`changesArePending == true`）に行の無いファイルの `openDiff` を呼ぶと、古い選択が即座に外れ、
  /// 構築完了後も残留しない。
  func testRowlessOpenDiffWhileChangesArePendingClearsStaleSelection() throws {
    let repo = try TempGitRepo()
    try repo.write("clean.txt", "same\n")
    XCTAssertTrue(repo.git(["add", "clean.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "clean"]).isSuccess)
    try repo.write("dirty.txt", "changed\n")
    let hosted = host(repo)
    pumpMain(
      until: { hosted.scm.selection == .allChanges && !hosted.scm.changesArePending },
      "前提: 左列に「すべての変更」が選ばれている")

    hosted.scm.statusDidChange()
    XCTAssertTrue(hosted.scm.changesArePending, "前提: status 再構築中")
    let clean = EditorDiff.Key(root: repo.root, path: "clean.txt", kind: .workingTree)
    try hosted.tab.group.openDiff(clean)
    XCTAssertNil(hosted.scm.selection, "行の無いファイルを開いた時点で古い選択を外す")
    pumpMain(until: { !hosted.scm.changesArePending }, "再構築完了を待つ")
    XCTAssertNil(hosted.scm.selection, "構築完了後も古い選択が残留しない")
  }

  /// 区分の一覧の先頭の帯（`ScmListLead`）は、狭幅でも左のタイトル・件数と右寄せボタン群が重ならず枠内に収まる。
  func testScmListLeadNeverOverlapsLabelsAndButtonsAtNarrowWidths() {
    var entries: [String: GitStatus.Entry] = [:]
    for i in 0..<12 {
      entries["file\(i).swift"] = GitStatus.Entry(staged: .modified, unstaged: .modified)
    }
    let changes = ScmChanges.build(
      GitStatus(entries: entries, untrackedDirectories: [], branch: nil, stagedVersions: [:]))
    for language in [Language.ja, .en] {
      for section in ScmSection.allCases {
        let lead = ScmListLead(
          section: section, changes: { changes }, language: { language }, perform: { _ in },
          showAll: {})
        for width: CGFloat in [120, 200, 260, 320, 380, 420, 450, 500, 600] {
          assertLeadHasNoOverlap(lead, width: width, context: "\(language) \(section) w=\(width)")
        }
      }
    }

    let jaChanges = ScmListLead(
      section: .changes, changes: { changes }, language: { .ja }, perform: { _ in }, showAll: {})
    let wide = leadSnapshot(jaChanges, width: 600)
    XCTAssertEqual(wide.labels.map(\.text), ["未ステージの変更のみ表示", "12 ファイル"])
    XCTAssertEqual(wide.buttons.count, 3)
    let medium = leadSnapshot(jaChanges, width: 420)
    XCTAssertEqual(medium.labels.map(\.text), ["未ステージの変更のみ表示"])
    XCTAssertEqual(medium.buttons.count, 3)
    let narrow = leadSnapshot(jaChanges, width: 320)
    XCTAssertEqual(narrow.buttons.count, 3)
    XCTAssertEqual(narrow.labels.count, 1)
    XCTAssertTrue(narrow.labels[0].text.hasSuffix("…"), "320pt ではタイトル末尾が省略される")
  }

  private struct LeadLabel {
    let minX: CGFloat
    let maxX: CGFloat
    let text: String
  }

  private func leadSnapshot(_ lead: ScmListLead, width: CGFloat) -> (
    labels: [LeadLabel], buttons: [CGRect]
  ) {
    let elements = lead.picture(width: width).layers.flatMap { $0.layer.elements }
    let buttons = elements.compactMap { element -> CGRect? in
      if case .button(let button) = element { return button.frame }
      return nil
    }.sorted { $0.minX < $1.minX }
    let labels = elements.compactMap { element -> LeadLabel? in
      guard case .text(let line) = element, let run = line.runs.first else { return nil }
      guard !buttons.contains(where: { $0.minX <= line.origin.x && line.origin.x <= $0.maxX })
      else { return nil }
      let textWidth = DiffHeaderPicture.width(run.string, run.font)
      return LeadLabel(minX: line.origin.x, maxX: line.origin.x + textWidth, text: run.string)
    }.sorted { $0.minX < $1.minX }
    return (labels, buttons)
  }

  private func assertLeadHasNoOverlap(_ lead: ScmListLead, width: CGFloat, context: String) {
    let gap = Theme.Layout.editorScmBandGap
    let leading = Theme.Layout.editorScmBandLeading
    let trailing = Theme.Layout.editorScmBandTrailing
    let snap = leadSnapshot(lead, width: width)
    for (i, frame) in snap.buttons.enumerated() {
      XCTAssertGreaterThanOrEqual(frame.minX, leading - 0.01, context)
      XCTAssertLessThanOrEqual(frame.maxX, width - trailing + 0.01, context)
      if i > 0 {
        XCTAssertLessThanOrEqual(
          snap.buttons[i - 1].maxX + gap, frame.minX + 0.01, "ボタン同士が重ならない (\(context))")
      }
    }
    let rightLimit = snap.buttons.first.map { $0.minX - gap } ?? (width - trailing)
    for (i, label) in snap.labels.enumerated() {
      XCTAssertGreaterThanOrEqual(label.minX, leading - 0.01, context)
      XCTAssertLessThanOrEqual(
        label.maxX, rightLimit + 0.5, "ラベル「\(label.text)」が右ボタン群と重ならない (\(context))")
      if i > 0 {
        XCTAssertLessThanOrEqual(
          snap.labels[i - 1].maxX + gap, label.minX + 0.5, "タイトルと件数が重ならない (\(context))")
      }
    }
  }

  /// `view` が何も描かない（全画素が透明）。
  private func isBlank(_ view: NSView) throws -> Bool {
    let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: rep)
    let data = try XCTUnwrap(rep.bitmapData)
    return !(0..<(rep.bytesPerRow * rep.pixelsHigh)).contains { data[$0] != 0 }
  }
}
