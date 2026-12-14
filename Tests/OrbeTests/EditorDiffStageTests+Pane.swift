import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// `EditorPaneView` の行選択バナー配置・同一取引スクロール補正・`Esc` 優先順・見出し `stageState` 導出と
/// ファイル単位操作配線・PR/Files 非退行の統合テスト。
///
/// 壊れると何が起きるか。選択バナーが張り付き見出しや失敗札と重なる、スクロール補正でクリック行が見出し裏に潜る、
/// `Esc` が確認ダイアログ・IME・⌘P・検索欄を飛び越えて行選択を消す、見出しのファイル操作が誤作動する、PR/Files に退行する。
extension EditorDiffStageTests {
  /// `scrollY == 0` での選択バナー出現は `stack.view.frame` を 32pt 押し下げ、`shell.bodyBandHeight` に加算し、
  /// 非フォーカス性を保ちつつスクロール補正を 0 に抑える。
  func testSelectionBannerLayoutAndZeroScrollPosition() throws {
    let fixture = try makeLongScrollDiff()
    let stack = fixture.stack
    stack.placePosition(.zero)
    stack.place.flush()
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5)

    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(2), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertFalse(fixture.pane.selectionBannerHost.isHidden, "選択バナーが表示される")
    XCTAssertFalse(fixture.pane.selectionBannerHost.acceptsFirstResponder, "選択バナーは非フォーカス")
    XCTAssertEqual(fixture.pane.selectionBanner.bucket, .unstaged)
    XCTAssertEqual(fixture.pane.selectionBanner.count, 1)
    XCTAssertEqual(
      fixture.pane.selectionBannerHost.frame.height, Theme.Layout.editorDiffSelectionBanner)
    XCTAssertEqual(
      stack.view.frame.minY, fixture.pane.bodyRect.minY + Theme.Layout.editorDiffSelectionBanner,
      "SurfaceStack 上端が 32pt 押し下がる")
    XCTAssertEqual(
      stack.view.frame.height,
      fixture.pane.bodyRect.height - Theme.Layout.editorDiffSelectionBanner,
      "SurfaceStack 高さが 32pt 縮む")
    XCTAssertEqual(
      fixture.pane.shell.bodyBandHeight,
      Theme.Layout.editorDiffSelectionBanner + Theme.Layout.editorDiffHeader,
      "実消費者 shell.bodyBandHeight に選択バナー高さを加算")
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5, "scrollY == 0 ではスクロール補正しない")

    fixture.list.clearLineSelection()
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
    XCTAssertEqual(stack.view.frame, fixture.pane.bodyRect)
    XCTAssertEqual(
      fixture.pane.shell.bodyBandHeight, Theme.Layout.editorDiffHeader,
      "解除後は shell.bodyBandHeight が見出し高さへ戻る")
    XCTAssertEqual(stack.verticalPosition, 0, accuracy: 0.5)
  }

  /// `scrollY > 0` での選択バナー出現・消失のスクロール補正不変条件（十分下は +32 戻り、2 行目追加は二重補正しない、
  /// 張り付き見出し直下では補正後 `viewY >= 36`・`clickedY <= 36` は逆スクロールしない、別差分切替で補正記憶を忘れる）。
  func testSelectionBannerCompensatesScrollWithHeaderCapAndForgetsOnSwitch() throws {
    let fixture = try makeLongScrollDiff()
    let stack = fixture.stack
    let row22ContentY = try XCTUnwrap(
      fixture.surface.contentTop(of: .document(22), group: DiffStageBucket.unstaged.rawValue))

    // 1. 十分下の行: +32 補正、2 行目追加で二重補正しない、解除で元の scrollY へ戻る
    stack.placePosition(SIMD2(0, max(60, row22ContentY - 100)))
    stack.place.flush()
    let beforeScrollY = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0)
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(23), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "選択追加（非空→非空）では二重補正しない")
    fixture.list.clearLineSelection()
    XCTAssertEqual(stack.verticalPosition, beforeScrollY, accuracy: 1.0, "解除時は元の位置へ戻る")

    // 2. 張り付き見出し直下（36 < viewY < 68）: 補正後も行 22 が見出し裏（y < 36）へ潜らない
    stack.placePosition(SIMD2(0, max(40, row22ContentY - 16)))
    stack.place.flush()
    let beforeNear = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    let viewYAfterNear = try XCTUnwrap(
      stack.viewY(of: .document(22), group: DiffStageBucket.unstaged.rawValue, in: fixture.surface))
    XCTAssertGreaterThanOrEqual(
      viewYAfterNear, Theme.Layout.editorDiffHeader - 0.5, "補正後もクリック行が見出し裏に潜らない")
    XCTAssertGreaterThan(stack.verticalPosition, beforeNear, "見出しに余裕がある分だけは補正する")
    XCTAssertLessThan(
      stack.verticalPosition - beforeNear, Theme.Layout.editorDiffSelectionBanner,
      "32pt まるごと引かずに上限で抑える")
    fixture.list.clearLineSelection()

    // 3. clickedY <= 36（すでに見出し境界上）では逆スクロールせず補正 0
    stack.placePosition(SIMD2(0, max(40, row22ContentY + 6)))
    stack.place.flush()
    let beforeAtHeader = stack.verticalPosition
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(stack.verticalPosition, beforeAtHeader, accuracy: 0.5, "見出し上では逆スクロールしない")
    XCTAssertEqual(fixture.pane.selectionScrollAmount, 0)
    fixture.list.clearLineSelection()

    // 4. +32pt 補正が掛かった状態から別差分へ切り替えると記憶がリセットされ前一覧の補正を引き継がない
    stack.placePosition(SIMD2(0, max(60, row22ContentY - 100)))
    stack.place.flush()
    fixture.diff.surface(
      fixture.surface,
      didSelectNumbers: .toggle(.document(22), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertEqual(
      fixture.pane.selectionScrollAmount, Theme.Layout.editorDiffSelectionBanner,
      "前提: +32pt 補正が記憶されている")
    try repo.write("b.txt", "b1\nb2\n")
    let otherDiff = try fixture.tab.group.editor.openDiff(key("b.txt", .workingTree))
    pumpMain(until: { otherDiff.isCaughtUp }, "別差分")
    XCTAssertTrue(fixture.pane.selectionBannerHost.isHidden)
    XCTAssertNil(fixture.pane.diffList?.lineSelection)
    XCTAssertNil(fixture.pane.selectionScrollAmount, "別差分切替でスクロール補正記憶を忘れる")
  }

  private struct LongScrollDiffFixture {
    let tab: TerminalTab
    let pane: EditorPaneView
    let diff: EditorDiff
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let surface: MetalTextSurface
  }

  private func makeLongScrollDiff() throws -> LongScrollDiffFixture {
    let lines = (0..<120).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "many"]).isSuccess)
    var changed = lines
    for i in [2, 20, 21, 22, 23, 24, 118] { changed[i] = "CHANGED \(i)" }
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.appliedPlan != nil }, "diff 準備")
    diff.openFolds(diff.folding.placed.map(\.old))
    pane.layoutSubtreeIfNeeded()
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    return LongScrollDiffFixture(
      tab: tab, pane: pane, diff: diff, list: list, stack: stack, surface: surface)
  }

  /// `Esc` 優先順: `confirm` ＞ IME 変換中 ＞ `popup` / `itemList` ＞ `findField` ＞ `diffList.lineSelection` ＞ キャレット解除、
  /// 左列フォーカス中の `Esc` 解除、および `keyRepeatIsSwallowed` による押し続けリピート消費を検証する。
  func testEscapePriorityOrder() throws {
    try repo.write("a.txt", "CHANGED 0\nline 1\n")
    let (tab, window) = makeTab()
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pumpMain(until: { diff.content == .ready && diff.appliedPlan != nil }, "diff 準備")
    let list = try XCTUnwrap(pane.diffList)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    window.makeFirstResponder(list.stack.responder)
    XCTAssertTrue(pane.focusIsInside)

    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    let esc = try makeEscapeEvent(window: window, isRepeat: false)

    // 1. 確認ダイアログ表示中は消費しない
    pane.confirm.show(
      EditorConfirmContent(title: "確認", message: "本文", confirmTitle: "破棄", label: "破棄"),
      confirm: {})
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "確認ダイアログ優先")
    pane.confirm.close(.escape)

    // 2. IME 変換中（hasMarkedText == true）かつ行選択ありの同時状態では消費しない
    surface.placed.view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertTrue(
      (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true,
      "前提: firstResponder が IME 変換中")
    XCTAssertNotNil(list.lineSelection, "前提: IME 変換中かつ行選択あり")
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "IME 変換中優先")
    XCTAssertNotNil(list.lineSelection, "IME 変換中は行選択が維持される")
    surface.placed.view.unmarkText()
    // IME 確定で本文操作解除が走ったため行選択を再設定
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))

    // 3. popup・itemList（⌘P）・ソース管理パネルの絞り込み欄フォーカス中は消費しない
    pane.commitPopup.open()
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "ポップアップ優先")
    pane.popup.close(.escape)

    pane.sidebar.setOpen(false)
    pumpMain(until: { pane.sideWidth == 0 }, "左列を閉じる")
    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(pane.performKeyEquivalent(with: .key("p")))
    XCTAssertTrue(pane.itemList.isOpen)
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "一覧の器（⌘P）優先")
    pane.itemList.close(.escape)

    pane.sidebar.setOpen(true)
    pumpMain(until: { pane.sideWidth > 0 }, "左列を開く")
    pane.layoutSubtreeIfNeeded()
    let filterField = try findScmFilterField(in: pane.sideHost)
    window.makeFirstResponder(filterField)
    pumpMain(until: { pane.scm.isFilterFocused }, "左列絞り込み欄へフォーカス")
    XCTAssertFalse(pane.handleDiffEscapeKey(esc), "左列絞り込み欄フォーカス中は Esc を横取りしない")
    XCTAssertNotNil(list.lineSelection, "上位優先の間は行選択が維持される")
    window.makeFirstResponder(list.stack.responder)
    pumpMain(until: { !pane.scm.isFilterFocused }, "絞り込み欄からフォーカス解除")

    try verifyEscapeClearsBeforeCaretFromSidebarAndSwallowsRepeat(
      pane: pane, list: list, diff: diff, surface: surface, window: window)
  }

  private func findScmFilterField(in root: NSView) throws -> NSView {
    func collect(_ view: NSView) -> [NSView] {
      (view is EditorTextField.Field ? [view] : []) + view.subviews.flatMap(collect)
    }
    return try XCTUnwrap(collect(root).first, "ソース管理パネルの絞り込み欄が見つかる")
  }

  private func verifyEscapeClearsBeforeCaretFromSidebarAndSwallowsRepeat(
    pane: EditorPaneView, list: EditorDiffList, diff: EditorDiff, surface: MetalTextSurface,
    window: NSWindow
  ) throws {
    let esc = try makeEscapeEvent(window: window, isRepeat: false)
    let escRepeat = try makeEscapeEvent(window: window, isRepeat: true)

    // 本文選択が残る状態で Esc → 本文選択より先に lineSelection だけが解除される
    surface.selectedRange = NSRange(location: 0, length: 4)
    window.makeFirstResponder(list.stack.responder)
    XCTAssertTrue(pane.handleDiffEscapeKey(esc), "行選択を本文選択より先に消費")
    XCTAssertNil(list.lineSelection)
    XCTAssertEqual(surface.selectedRange, NSRange(location: 0, length: 4), "本文選択は消えない")
    XCTAssertTrue(pane.keyRepeatIsSwallowed(escRepeat), "押し続け Esc リピートを消費する")
    XCTAssertFalse(pane.keyRepeatIsSwallowed(esc), "非リピート Esc で消費状態が解ける")

    // 左列（scmList）フォーカス中でも focusIsInside == true のため Esc で解除できる
    window.makeFirstResponder(pane.scmList.list)
    XCTAssertTrue(pane.focusIsInSourceControl)
    diff.surface(
      surface, didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertTrue(pane.handleDiffEscapeKey(esc), "左列フォーカス中でも行選択を解除できる")
    XCTAssertNil(list.lineSelection)
  }

  private func makeEscapeEvent(window: NSWindow, isRepeat: Bool) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: isRepeat, keyCode: 53))
  }

  /// 一覧で最後の区画が畳まれて下端が本体下端に着いた状態でも、画面下部の変更行選択→解除で
  /// 同一取引の `frame` 縮小／拡大と `adjustScroll` が噛み合い、上へ跳ばず元の位置へ戻る。
  func testSelectionBannerAtCollapsedBottomEndReturnsToExactPositionOnClear() throws {
    let lines = (0..<60).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    try repo.write("z.txt", "z0\n")
    XCTAssertTrue(repo.git(["add", "a.txt", "z.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "two"]).isSuccess)
    var changed = lines
    changed[55] = "CHANGED 55"
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")
    try repo.write("z.txt", "Z0\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt")
    opened.diff.openFolds(opened.diff.folding.placed.map(\.old))
    opened.list.setCollapsed(true, of: key("z.txt", .allChanges))
    pane.layoutSubtreeIfNeeded()
    let stack = try XCTUnwrap(opened.list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(opened.diff.newSurface as? MetalTextSurface)
    let maxY = max(0, stack.limits().lastTop)
    stack.placePosition(SIMD2(0, maxY))
    stack.place.flush()
    let bottomY = stack.verticalPosition
    XCTAssertGreaterThan(bottomY, 100, "前提: 畳まれた末尾区画の下端までスクロールしている")

    opened.diff.surface(
      surface, didSelectNumbers: .toggle(.document(55), group: DiffStageBucket.unstaged.rawValue))
    stack.place.flush()
    XCTAssertEqual(
      stack.verticalPosition, bottomY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0,
      "同一取引で frame が 32pt 縮むため最下端でも +32pt 補正がクランプされない")
    opened.list.clearLineSelection()
    stack.place.flush()
    XCTAssertEqual(
      stack.verticalPosition, bottomY, accuracy: 1.0, "解除時は元の最下端位置へ正確に戻る")
  }

  /// 一覧で行選択中に見出しパスから個別 diff へ移り「一覧」で戻ったとき、古い選択とバナーは解除されている。
  func testSwitchingDiffTargetClearsHeldListLineSelection() throws {
    try repo.write("a.txt", "CHANGED\nline 1\n")
    let (tab, _) = makeTab(width: 900, height: 500)
    let pane = tab.group.view.editor
    let opened = try openAllChangesPane(pane, path: "a.txt")
    opened.diff.surface(
      try XCTUnwrap(opened.diff.newSurface),
      didSelectNumbers: .toggle(.document(0), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNotNil(opened.list.lineSelection, "前提: 一覧で行選択中")
    XCTAssertFalse(pane.selectionBannerHost.isHidden, "前提: バナー表示中")

    // 見出しパスを押して個別 diff へ遷移 → 「一覧」で戻る
    pane.headerDidPress(opened.key, .path)
    let singleDiff = try XCTUnwrap(pane.diff, "前提: 個別 diff へ切り替わった")
    XCTAssertNil(opened.list.lineSelection, "表示対象切替時に元の保持一覧の行選択が解除される")
    XCTAssertTrue(pane.selectionBannerHost.isHidden)

    pane.headerDidPress(singleDiff.id, .back)
    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(pane.diffList === opened.list, "保持一覧へ戻る")
    XCTAssertNil(opened.list.lineSelection, "一覧へ戻っても古い選択は復活しない")
    XCTAssertTrue(pane.selectionBannerHost.isHidden, "一覧へ戻っても古いバナーは復活しない")
  }

  /// 行選択中に `EditorDocument.receive()` 経由のハンク更新が届いても `prepareToShow()` 再入でクラッシュせず、
  /// 行選択・バナー・`bodyBandHeight`・スクロール位置が整合する。
  func testDocumentReceiveHunkUpdateDuringLineSelectionDoesNotCrashAndClearsBanner() throws {
    let lines = (0..<60).map { "line \($0)" }
    try repo.write("a.txt", lines.joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "many"]).isSuccess)
    // 畳み帯が入らない密度で変更行を置き、ハンク更新後も折り返し・畳み高の変動抜きでスクロール復帰を確かめる。
    var changed = lines
    for i in stride(from: 0, to: lines.count, by: 4) { changed[i] = "CHANGED \(i)" }
    try repo.write("a.txt", changed.joined(separator: "\n") + "\n")

    let (tab, _) = makeTab(width: 900, height: 420)
    let pane = tab.group.view.editor
    // 初回表示の `prepareToShow()` を済ませないまま diff を配置して行選択し、可視化直後に `receive()` を起こす。
    pane.isHidden = true
    let diff = try tab.group.editor.openDiff(key("a.txt", .workingTree))
    tab.group.editor.selectScreen(.changes)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { diff.content == .ready && diff.appliedPlan != nil && diff.placement == .placed },
      "非表示 pane で diff 準備完了")
    let list = try XCTUnwrap(pane.diffList)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let surface = try XCTUnwrap(diff.newSurface as? MetalTextSurface)
    let document = try XCTUnwrap(diff.document)
    XCTAssertFalse(diff.hasBeenShown, "前提: 初回 prepareToShow 未実行")

    let row24ContentY = try XCTUnwrap(
      surface.contentTop(of: .document(24), group: DiffStageBucket.unstaged.rawValue))
    stack.placePosition(SIMD2(0, max(60, row24ContentY - 100)))
    stack.place.flush()
    let beforeScrollY = stack.verticalPosition

    diff.surface(
      surface, didSelectNumbers: .toggle(.document(24), group: DiffStageBucket.unstaged.rawValue))
    XCTAssertNotNil(list.lineSelection, "前提: 行選択あり")
    XCTAssertFalse(pane.selectionBannerHost.isHidden, "前提: バナー表示中")
    XCTAssertEqual(
      stack.verticalPosition, beforeScrollY + Theme.Layout.editorDiffSelectionBanner, accuracy: 1.0)
    XCTAssertFalse(diff.hasBeenShown, "前提: まだ非表示なので hasBeenShown は false")

    // pane を可視化（次の `layout()` 前なので `hasBeenShown == false` かつ `isFaceVisible == true`）
    pane.isHidden = false
    XCTAssertTrue(pane.isFaceVisible)
    XCTAssertFalse(diff.hasBeenShown)

    // `baseline` 更新 → `waitUntilCaughtUp()` が `EditorDocument.receive()`（`isReceiving == true`）内で
    // `settleHunks` → `onPlanChange` → `clearLineSelection` → `diffLineSelectionDidChange` を駆動する。
    // 末尾側の行だけ差を変えることで、表示中の上端より上の行高を保ったまま `RowPlan` を変化させる。
    var updatedBase = lines
    updatedBase[58] = "BASE 58"
    document.baseline = updatedBase.joined(separator: "\n") + "\n"
    XCTAssertTrue(document.waitUntilCaughtUp(), "receive() 内でクラッシュせず追いつく")

    XCTAssertNil(list.lineSelection, "ハンク更新で行選択が解除される")
    XCTAssertTrue(pane.selectionBannerHost.isHidden, "選択バナーが閉じる")
    XCTAssertEqual(stack.view.frame, pane.bodyRect, "SurfaceStack の枠が本体全体へ戻る")
    XCTAssertEqual(
      pane.shell.bodyBandHeight, Theme.Layout.editorDiffHeader,
      "bodyBandHeight が見出し高さへ戻る")
    XCTAssertEqual(stack.verticalPosition, beforeScrollY, accuracy: 1.0, "スクロール補正が元に戻る")

    // `receive()` の外での通常配置で初めて `prepareToShow()` が完了する。
    pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(diff.hasBeenShown)
  }
}
