import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 行選択中の折りたたみ・一覧脱落スクロール維持、同ハンク範囲外部書き換え・末尾改行・3 層 index 変化での
/// 選択解除、および画面外 `documentDidSwitch` 時の遅延 `onPlanChange` 非再入の回帰テスト。
extension EditorDiffStageTests {
  /// 複数ファイル一覧で行選択中に区画折りたたみ・一覧からのファイル脱落が起きても、
  /// 同一取引内で `anchorShift` とバナー消失 `-remembered` が合成され、見えている残存区画の画面内位置が静止する。
  func testCollapseAndDropDuringLineSelectionKeepStableScroll() throws {
    let fixture = try makeThreeFileChangesList()
    let (pane, list, stack) = (fixture.pane, fixture.list, fixture.stack)
    let (keyA, keyB, keyC) = (fixture.keys[0], fixture.keys[1], fixture.keys[2])

    // b.txt・c.txt を準備し、b.txt の行を選択した状態で c.txt の本文を閲覧する
    stack.scroll(toSection: AnyHashable(keyB))
    stack.place.flush()
    pumpMain(until: { list.prepared[keyB]?.isCaughtUp == true }, "b 準備")
    try toggleLineSelection(in: list, key: keyB, line: 10)
    XCTAssertEqual(list.selectionScroll, Theme.Layout.editorDiffSelectionBanner)
    stack.scroll(toSection: AnyHashable(keyC))
    stack.place.flush()
    pumpMain(until: { list.prepared[keyC]?.isCaughtUp == true }, "c 準備")
    let indexC = try XCTUnwrap(stack.index(of: AnyHashable(keyC)))
    let baseC = stack.geometry.top(indexC) + 60
    stack.placePosition(SIMD2(0, baseC))
    stack.place.flush()
    let beforeCollapsePaneTopC = paneY(of: keyC, in: pane, stack: stack)

    // 1. 選択中区画 b.txt を折りたたむ → anchorShift とバナー消失 -32pt が合成され c.txt の画面内位置が静止する
    list.setCollapsed(true, of: keyB)
    stack.place.flush()
    XCTAssertNil(list.lineSelection)
    XCTAssertNil(list.selectionScroll)
    XCTAssertTrue(pane.selectionBannerHost.isHidden)
    XCTAssertEqual(
      paneY(of: keyC, in: pane, stack: stack), beforeCollapsePaneTopC, accuracy: 1.5,
      "折りたたみで anchorShift とバナー消失補正が合成され c.txt の画面内位置が静止する")

    // 2. b.txt を展開し再選択 → c.txt 閲覧中に setFiles で b.txt を脱落させても c.txt の画面内位置が静止する
    list.setCollapsed(false, of: keyB)
    stack.scroll(toSection: AnyHashable(keyB))
    stack.place.flush()
    pumpMain(until: { list.prepared[keyB]?.isCaughtUp == true }, "b 再準備")
    try toggleLineSelection(in: list, key: keyB, line: 10)
    XCTAssertEqual(list.selectionScroll, Theme.Layout.editorDiffSelectionBanner)
    let indexCAfterReopen = try XCTUnwrap(stack.index(of: AnyHashable(keyC)))
    stack.placePosition(SIMD2(0, stack.geometry.top(indexCAfterReopen) + 60))
    stack.place.flush()
    let beforeDropPaneTopC = paneY(of: keyC, in: pane, stack: stack)
    list.setFiles([keyA, keyC])
    stack.place.flush()
    XCTAssertNil(list.lineSelection)
    XCTAssertNil(list.selectionScroll)
    XCTAssertTrue(pane.selectionBannerHost.isHidden)
    XCTAssertEqual(
      paneY(of: keyC, in: pane, stack: stack), beforeDropPaneTopC, accuracy: 1.5,
      "ファイル脱落でも anchorShift とバナー消失補正が合成され c.txt の画面内位置が静止する")
  }

  /// 行選択のバナーの分の補正が掛かった状態で、一覧から個別へ入って一覧へ戻ると、一覧はバナーが出る前の位置に戻る。
  func testEnteringASingleDiffDuringLineSelectionAndReturningKeepsTheListPosition() throws {
    let fixture = try makeThreeFileChangesList()
    let (pane, list, stack) = (fixture.pane, fixture.list, fixture.stack)
    let keyA = fixture.keys[0]
    stack.placePosition(SIMD2(0, 200))
    stack.place.flush()
    let before = stack.verticalPosition
    try toggleLineSelection(in: list, key: keyA, line: 10)
    XCTAssertEqual(
      stack.verticalPosition, before + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "前提: バナーの分の補正が掛かる")

    pane.headerDidPress(keyA, .path)
    XCTAssertFalse(pane.diffList === list, "前提: 個別へ入った")
    pane.headerDidPress(keyA, .back)
    pane.layoutSubtreeIfNeeded()
    stack.place.flush()
    XCTAssertIdentical(pane.diffList, list, "前提: 入ってきた一覧へ戻る")
    XCTAssertNil(list.selectionScroll)
    XCTAssertEqual(stack.verticalPosition, before, accuracy: 1.0, "バナーが出る前の位置に戻る")
  }

  /// `remake` で選択解除されたときは補正記憶を破棄し逆スクロール補正しない。
  func testRemakeDuringLineSelectionResetsScrollMemoryWithoutReverseScroll() throws {
    let fixture = try makeThreeFileChangesList()
    let (pane, list, stack) = (fixture.pane, fixture.list, fixture.stack)
    let keyA = fixture.keys[0]
    stack.placePosition(SIMD2(0, 200))
    stack.place.flush()
    try toggleLineSelection(in: list, key: keyA, line: 10)
    XCTAssertEqual(list.selectionScroll, Theme.Layout.editorDiffSelectionBanner)
    let beforeRemakeY = stack.verticalPosition
    XCTAssertTrue(list.remake(keyA))
    stack.place.flush()
    XCTAssertNil(list.lineSelection)
    XCTAssertNil(list.selectionScroll)
    XCTAssertEqual(stack.verticalPosition, beforeRemakeY, accuracy: 2.0)
  }

  private struct ThreeFileFixture {
    let pane: EditorPaneView
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let keys: [EditorDiff.Key]
  }

  private func makeThreeFileChangesList() throws -> ThreeFileFixture {
    let body = (0..<30).map { "line \($0)" }.joined(separator: "\n") + "\n"
    for name in ["a.txt", "b.txt", "c.txt"] { try repo.write(name, body) }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "three"]).isSuccess)
    let edited =
      (0..<30).map { $0 % 5 == 0 ? "EDIT \($0)" : "line \($0)" }.joined(separator: "\n") + "\n"
    for name in ["a.txt", "b.txt", "c.txt"] { try repo.write(name, edited) }

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    pane.scm.isLive = true
    pane.scm.isShown = true
    pumpMain(until: { pane.scm.changes.changes.count == 3 }, "3 ファイル検知")
    try pane.showScmList(.section(.changes))
    tab.group.editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let keys = ["a.txt", "b.txt", "c.txt"].map { key($0, .workingTree) }
    pumpMain(until: { list.prepared[keys[0]]?.isCaughtUp == true }, "a 準備")
    return ThreeFileFixture(pane: pane, list: list, stack: stack, keys: keys)
  }

  private func paneY(
    of key: EditorDiff.Key, in pane: EditorPaneView, stack: MetalSurfaceStack
  ) -> Double {
    let index = stack.index(of: AnyHashable(key))!
    return Double(pane.diffStackRect.minY) + stack.geometry.top(index) - stack.verticalPosition
  }

  private func toggleLineSelection(in list: EditorDiffList, key: EditorDiff.Key, line: Int) throws {
    let diff = try XCTUnwrap(list.prepared[key])
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(line), group: DiffStageBucket.unstaged.rawValue))
  }

  /// 同ハンク範囲の外部書き換え・末尾改行変化（`ValidLines`）・3 層 `index` の同位置外部更新で
  /// 行選択とバナーが確実に解除され幽霊バナーや進捗リング陳腐化を残さない。
  func testSameRangeRewriteTrailingNewlineAndLayeredIndexChangeClearSelection() throws {
    // 1. 末尾改行なし未追跡ファイル（"a\nb"）の行 1 を部分破棄 → "a\n" で行数・ハンク範囲不変でも選択解除
    try repo.write("untracked_no_nl.txt", "a\nb")
    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "untracked_no_nl.txt")
    opened.diff.surface(
      try XCTUnwrap(opened.diff.newSurface),
      didSelectNumbers: .toggle(.document(1), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNotNil(opened.list.lineSelection, "前提: 行 1 を選択中")
    XCTAssertFalse(pane.selectionBannerHost.isHidden)
    opened.list.performSelectedAction(.discard)
    XCTAssertTrue(pane.confirm.isShown)
    pane.confirm.confirm()
    pumpMain(
      until: {
        pane.scm.control.operations.isEmpty && opened.list.lineSelection == nil
          && pane.selectionBannerHost.isHidden
      }, "末尾改行変化で ValidLines が変わり幽霊バナーが消える")
    XCTAssertEqual(try String(contentsOf: repo.url("untracked_no_nl.txt"), encoding: .utf8), "a\n")

    // 2. 作業ツリー diff で同ハンク範囲を外部書き換え（"AAA" -> "BBB"）→ 行選択とバナーが解除される
    try repo.write("a.txt", "AAA\nline 1\n")
    let wtDiff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    pumpMain(until: { wtDiff.isCaughtUp }, "作業ツリー準備")
    let wtList = try XCTUnwrap(pane.diffList)
    let wtSurf = try XCTUnwrap(wtDiff.newSurface as? MetalTextSurface)
    wtDiff.surface(
      wtSurf, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNotNil(wtList.lineSelection)
    try repo.write("a.txt", "BBB\nline 1\n")
    try XCTUnwrap(wtDiff.document).reconcileWithDisk()
    pumpMain(
      until: { wtList.lineSelection == nil && pane.selectionBannerHost.isHidden }, "同範囲書き換えで解除")
    XCTAssertNil(wtSurf.rows.lineSpan(ofLine: 0)?.override, "面の選択ハイライトも消えている")

    // 3. 3 層 index が同位置の別内容へ外部更新されたときも選択解除される
    try repo.write("a.txt", "IDX_1\nline 1\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "WORK_1\nline 1\n")
    let layeredDiff = try tab.group.editor.openDiff(key("a.txt", .allChanges))
    pumpMain(until: { layeredDiff.isCaughtUp && layeredDiff.resolved.layeredIndex != nil }, "3 層準備")
    let layeredList = try XCTUnwrap(pane.diffList)
    layeredDiff.surface(
      try XCTUnwrap(layeredDiff.newSurface),
      didSelectNumbers: .toggle(
        .inserted(source: 1, line: 0), group: DiffStageBucket.staged.rawValue))
    XCTAssertNotNil(layeredList.lineSelection)
    try repo.write("a.txt", "IDX_2\nline 1\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "WORK_1\nline 1\n")
    RootFiles.shared(for: repo.root).requestStatusRefresh()
    RootFiles.shared(for: repo.root).requestVersionRefresh()
    pumpMain(
      until: {
        layeredDiff.resolved.layeredIndex?.hasPrefix("IDX_2") == true
          && layeredList.lineSelection == nil
      }, "3 層 index の同位置更新で選択解除")
  }

  /// 画面外で選択保持中の作業ツリー区画が削除されて `resolve()` 中に `documentDidSwitch` が走っても、
  /// 同期 `detach` で破棄済み `EditorDiff` へ再入せず、取引確定後に選択解除と区画解放が完了する。
  func testOffscreenDocumentSwitchDuringResolveDefersPlanChangeWithoutReentrancy() throws {
    let keys = (0..<40).map {
      EditorDiff.Key(root: repo.root, path: "f\($0).txt", kind: .workingTree)
    }
    for i in 0..<40 { try repo.write("f\(i).txt", "orig \(i)\n") }
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "forty"]).isSuccess)
    for i in 0..<40 { try repo.write("f\(i).txt", "edit \(i)\n") }
    let (list, cleanup) = try makeStandaloneWorkingTreeList(keys: keys)
    defer { cleanup() }
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 300), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    list.setWatching(true)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 374, right: 374))
    list.prepareToShow()
    pumpMain(until: { list.prepared[keys[1]]?.isCaughtUp == true }, "keys[1] 準備")

    let diff1 = try XCTUnwrap(list.prepared[keys[1]])
    diff1.surface(
      try XCTUnwrap(diff1.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    stack.scroll(toSection: AnyHashable(keys[39]))
    stack.place.flush()
    pumpMain(until: { !list.stack.nearbySections.contains(AnyHashable(keys[1])) }, "keys[1] 画面外")
    XCTAssertNotNil(list.prepared[keys[1]], "前提: 選択保持で画面外生存")

    struct ReleasedState {
      let content: EditorDiff.Content
      let hasPlan: Bool
      let surfacesChanged: Bool
    }
    var releasedState: ReleasedState?
    list.onRelease = { diff in
      guard diff === diff1 else { return }
      releasedState = ReleasedState(
        content: diff.content, hasPlan: diff.applied?.plan != nil,
        surfacesChanged: diff.surfacesChanged)
    }

    // ファイル削除 → resolve() 中に documentDidSwitch が走るが同期 detach せず取引確定後に選択解除＆解放
    try FileManager.default.removeItem(at: repo.url("f1.txt"))
    RootFiles.shared(for: repo.root).requestStatusRefresh()
    diff1.sourcesDidChange()
    pumpMain(until: { list.lineSelection == nil && list.prepared[keys[1]] == nil }, "遅延解除と解放")
    let state = try XCTUnwrap(releasedState, "diff1 の解放が観測された")
    XCTAssertEqual(state.content, .ready, "resolve() 完了後の遅延解放である")
    XCTAssertTrue(state.hasPlan, "applyRows() 完了後の遅延解放である")
    XCTAssertFalse(state.surfacesChanged, "settleSurfaces() 完了後の遅延解放である")
    XCTAssertNil(diff1.presented, "解放後は dismiss 済み")
  }

  func makeStandaloneWorkingTreeList(keys: [EditorDiff.Key]) throws -> (
    EditorDiffList, () -> Void
  ) {
    let base = EditorSurfaces(queriesRoot: nil)
    var owned: [URL: EditorDocument] = [:]
    var links: [DocumentLink] = []
    let docs = EditorDiff.Documents(
      open: { url in
        if let doc = owned[url] { return doc }
        let surface = try XCTUnwrap(base.make())
        let doc = EditorDocument(
          url: url, contents: try EditorDocument.read(url), surface: surface,
          registry: base.registry)
        owned[url] = doc
        links.append(DocumentLink(document: doc))
        return doc
      },
      switched: { _ in })
    var stacks: [ObjectIdentifier: DocumentStack] = [:]
    var rawStacks: [any SurfaceStack] = []
    let list = try EditorDiffList(
      shape: .files, files: keys, usesActionGutter: true, surfaces: base,
      documentStack: { doc in
        let id = ObjectIdentifier(doc)
        if let existing = stacks[id] { return existing }
        let raw = base.makeStack(.document)!
        rawStacks.append(raw)
        let made = DocumentStack(document: doc, stack: raw)
        stacks[id] = made
        return made
      },
      makeDiff: { try EditorDiff(id: $0, documents: docs, surfaces: base) })
    return (
      list,
      {
        list.close()
        for raw in rawStacks { raw.close() }
        _ = (owned, links)
      }
    )
  }
}
