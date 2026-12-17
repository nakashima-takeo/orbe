import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 見出しの誤破棄防止（`DiffHeaderZone` × `EditorDiffList` × `MetalSurfaceStack` × `OrbeWindowFake`）の結合テスト。
/// 折りたたみ区画の `redrawZone` 同期再評価・抑止中 `.arrow` カーソル・全解除経路
/// （枠外離脱・枠外押下・キー・ホイール・窓非アクティブ）・`.staged` 別スロット非誤発動を実経路で検証する。
extension EditorDiffStageTests {
  /// 折りたたみ区画で `redrawZone` 経由の同期ホバー再評価だけで `.blocking` と `.arrow` カーソルが成立し、
  /// 枠外離脱および枠外押下の双方で解除・復帰することを検証する。
  func testHeaderGuardSyncsOnRedrawZoneAndClearsOnExitAndOutsideClick() throws {
    let f = try makeHeaderGuardFixture()
    let pt = try f.controlCenter(.unstageFile)
    let winPt = f.windowPoint(pt)
    let outsideWinPt = f.windowPoint(CGPoint(x: 20, y: 18))

    // 1. `.partial` の `−` 押下 → `.unstaged` 差し替え（手動 stack.hover なしで redrawZone が同期再評価）
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    XCTAssertEqual(f.pressed, [.unstageFile])
    XCTAssertNil(f.zone.hovered, "差し替え直後はホバー強調を抑止する")
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.arrow, "抑止中は .arrow カーソルにする")

    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed, [.unstageFile], "枠内の連続クリックによる誤破棄を抑止する")
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.arrow)

    // 2. ポインタ枠外離脱で解除され、再進入後は通常通りホバー・指カーソル・押下が効く
    f.movePointer(to: outsideWinPt)
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand, "枠外離脱で .pointingHand へ戻る")
    f.movePointer(to: winPt)
    XCTAssertEqual(f.zone.hovered, .discardFile)
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand)
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed, [.unstageFile, .discardFile])

    // 3. 枠外押下（ポインタ座標はボタン上に残ったまま枠外をクリック）でも解除される
    f.resetToPartial()
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    deliverClick(at: outsideWinPt, in: f.window)
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand, "枠外押下で解除される")
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)
  }

  /// 抑止中にポインタを動かさずキー操作・ホイール（スクロール）・窓非アクティブを行っても解除され、
  /// キー・ホイールでは即座にホバー強調と `.pointingHand` が復帰することを検証する。
  func testHeaderGuardClearsOnKeyWheelAndWindowResignKey() throws {
    let f = try makeHeaderGuardFixture()
    let pt = try f.controlCenter(.unstageFile)
    let winPt = f.windowPoint(pt)

    // 1. キー操作: ポインタを動かさず即座にホバー強調・.pointingHand へ復帰し押下可能
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    try sendKeyA(in: f.window)
    XCTAssertEqual(f.zone.hovered, .discardFile, "キー操作でホバー強調が即復帰")
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand, "キー操作で .pointingHand へ即復帰")
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)

    // 2. ホイール（スクロール）: `DiscardGuardWatcher` 経由で解除・復帰する
    XCTAssertTrue(DiscardGuardWatcher.monitoredEvents.contains(.scrollWheel))
    f.resetToPartial()
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    XCTAssertNotNil(f.zone.guardWatcher)
    try f.deliverWheel(lines: -2)
    XCTAssertNil(f.zone.guardWatcher)
    XCTAssertEqual(f.zone.hovered, .discardFile, "ホイール操作でホバー強調が即復帰")
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand, "ホイール操作で .pointingHand へ即復帰")
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)

    // 3. 窓非アクティブ（didResignKeyNotification）: 解除され、再アクティブ後は初回クリックから通る
    f.resetToPartial()
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    f.window.isKey = false
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand, "窓非アクティブで抑止が解除される")
    f.window.isKey = true
    f.stack.place.view.refreshPointer()
    XCTAssertEqual(f.zone.hovered, .discardFile)
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)
  }

  /// 抑止中の枠内 `.leftMouseDown` を `DiscardGuardWatcher` が消費して `mouseUp` 誤破棄を防ぎ、
  /// 反転座標のボタン上端境界（`frame.minY`）の連打でもバイパスされないことを検証する。
  func testHeaderGuardSwallowsInsideDownAndProtectsTopEdgeBoundary() throws {
    let f = try makeHeaderGuardFixture()
    let pt = try f.controlCenter(.unstageFile)
    let winPt = f.windowPoint(pt)
    let outsideWinPt = f.windowPoint(CGPoint(x: 20, y: 18))

    // 1. 抑止中の枠内押下は消費されるため、押下中に枠外ドラッグや打鍵で解除されても mouseUp で誤破棄しない
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    NSApp.sendEvent(.mouse(.leftMouseDown, at: winPt, in: f.window))
    XCTAssertNil(f.stack.press, "抑止中の枠内押下は消費して下層へ通さない")
    NSApp.sendEvent(.mouse(.leftMouseDragged, at: outsideWinPt, in: f.window))
    NSApp.sendEvent(.mouse(.leftMouseUp, at: winPt, in: f.window))
    XCTAssertEqual(f.pressed, [.unstageFile], "枠外ドラッグ解除後の mouseUp で誤破棄しない")

    f.resetToPartial()
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    NSApp.sendEvent(.mouse(.leftMouseDown, at: winPt, in: f.window))
    XCTAssertNil(f.stack.press)
    try sendKeyA(in: f.window)
    NSApp.sendEvent(.mouse(.leftMouseUp, at: winPt, in: f.window))
    XCTAssertEqual(f.pressed, [.unstageFile, .unstageFile], "押下中キー解除後の mouseUp で誤破棄しない")

    // 2. 2 番目見出し（`rulesTop == true`、整数 `frame.minY`）の上端境界連打でも枠内判定が一致し抑止される
    let f2 = try makeHeaderGuardFixture(fileCount: 2, targetIndex: 1)
    let frame = try f2.controlFrame(.unstageFile)
    let topEdge = CGPoint(x: frame.midX, y: frame.minY)
    let topEdgeWin = f2.windowPoint(topEdge)
    triggerPartialToUnstagedBlock(f2, winPt: topEdgeWin)
    XCTAssertEqual(f2.stack.cursor(at: topEdge), NSCursor.arrow)
    deliverClick(at: topEdgeWin, in: f2.window)
    XCTAssertEqual(f2.pressed, [.unstageFile], "上端境界の連打で誤破棄防止をバイパスしない")
    XCTAssertEqual(f2.stack.cursor(at: topEdge), NSCursor.arrow)
  }

  /// `EditorDiffList.setWatching(false)` と `dismiss()` の双方で誤破棄防止の監視が即終了し、
  /// 窓離脱後の旧窓操作によるホバー焼き付きや再表示後の抑止残留が起きないことを検証する。
  func testHeaderGuardClearsOnSetWatchingFalseAndDismiss() throws {
    let f = try makeHeaderGuardFixture()
    let pt = try f.controlCenter(.unstageFile)
    let winPt = f.windowPoint(pt)

    // 1. setWatching(false) で監視を終了し、窓離脱後の旧窓キー操作でホバーが焼き付かない
    f.list.setWatching(true)
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    XCTAssertNotNil(f.zone.guardWatcher)
    f.list.setWatching(false)
    XCTAssertNil(f.zone.guardWatcher, "非表示・窓離脱時に監視を終了する")
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand)
    f.window.contentView = nil
    try sendKeyA(in: f.window)
    XCTAssertNil(f.zone.hovered, "窓離脱後の旧窓キー操作でホバー強調が焼き付かない")
    f.window.contentView = f.stack.view
    f.list.setWatching(true)
    f.movePointer(to: winPt)
    XCTAssertEqual(f.zone.hovered, .discardFile)
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed, [.unstageFile, .discardFile])

    // 2. dismiss() で cancelDiscardGuard() が走り、再表示後の初回クリックで .discardFile が通る
    f.resetToPartial()
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    XCTAssertNotNil(f.zone.guardWatcher)
    f.list.dismiss()
    XCTAssertNil(f.zone.guardWatcher, "dismiss() で監視を終了する")
    f.list.present(.inline, widths: DiffSideSplit.Widths(left: 424, right: 424))
    f.stack.place.flush()
    f.movePointer(to: winPt)
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand)
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)
  }

  /// 全ステージ済み `.staged`（別スロット）からの解除遷移や、差し替え前の非アクティブ・枠外離脱・
  /// 同期 `.entered(.discardFile)` 不着では誤破棄防止が誤発動・残留せず、初回クリックがそのまま通る。
  func testHeaderGuardIgnoresStagedSlotTransitionAndPreSwapClearPaths() throws {
    let f = try makeHeaderGuardFixture()
    let outsideWinPt = f.windowPoint(CGPoint(x: 20, y: 18))

    // 1. `.staged` の `✓`（スロット 0）→ `.unstaged(canStage: true, canDiscard: true)`（`↶` はスロット 1）は非発動
    f.setStageState(.staged)
    let stagedPt = try f.controlCenter(.unstageFile)
    let stagedWinPt = f.windowPoint(stagedPt)
    f.movePointer(to: stagedWinPt)
    deliverClick(at: stagedWinPt, in: f.window)
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
    let discardPt = try f.controlCenter(.discardFile)
    let discardWinPt = f.windowPoint(discardPt)
    XCTAssertNotEqual(stagedPt.x, discardPt.x, "前提: .staged の ✓ と .unstaged の ↶ は別スロット")
    f.movePointer(to: discardWinPt)
    XCTAssertEqual(f.zone.hovered, .discardFile, "別スロット遷移では抑止しない")
    deliverClick(at: discardWinPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)

    // 2. `.partial` で押下後、差し替え前に窓が非アクティブになると didResignKeyNotification で .armed が即解除される
    f.resetToPartial()
    let partialPt = try f.controlCenter(.unstageFile)
    let partialWinPt = f.windowPoint(partialPt)
    f.movePointer(to: partialWinPt)
    deliverClick(at: partialWinPt, in: f.window)
    f.window.isKey = false
    XCTAssertNil(f.zone.guardWatcher)
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
    XCTAssertEqual(f.stack.cursor(at: partialPt), NSCursor.pointingHand, "非アクティブ後の差し替えで残留しない")
    f.window.isKey = true

    // 3. `.partial` で押下後、差し替え前にポインタが枠外離脱すると .armed が解除され残留しない
    f.resetToPartial()
    f.movePointer(to: partialWinPt)
    deliverClick(at: partialWinPt, in: f.window)
    f.movePointer(to: outsideWinPt)
    XCTAssertNil(f.zone.guardWatcher)
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
    f.movePointer(to: partialWinPt)
    XCTAssertEqual(f.zone.hovered, .discardFile, "差し替え前の枠外離脱後は通常通りホバーできる")
    deliverClick(at: partialWinPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)

    // 4. `.armed` のまま差し替え時にポインタが枠外へ移っており同期 `.entered(.discardFile)` が届かなければ即解除する
    f.resetToPartial()
    f.movePointer(to: partialWinPt)
    deliverClick(at: partialWinPt, in: f.window)
    f.window.pointer = outsideWinPt
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
    XCTAssertNil(f.zone.guardWatcher, "同期 .entered(.discardFile) 不着で即解除する")
    XCTAssertEqual(f.stack.cursor(at: partialPt), NSCursor.pointingHand)
    f.movePointer(to: partialWinPt)
    XCTAssertEqual(f.zone.hovered, .discardFile)
    deliverClick(at: partialWinPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)
  }

  /// 全折りたたみ一覧および表示不可区画（`.picture`）のみの一覧（テキスト面 0 枚）で、
  /// ホイール解除後のスクロールにより見出しがポインタから離れたとき破棄ボタンホバー・指カーソルが残留しない。
  func testHeaderGuardWheelScrollClearsHoverInCollapsedAndUnavailableLists() throws {
    // 1. 全折りたたみ一覧（mounted == 0、pictureIndices == 0）
    let collapsed = try makeHeaderGuardFixture(fileCount: 20, targetIndex: 0)
    let pt0 = try collapsed.controlCenter(.unstageFile)
    let winPt0 = collapsed.windowPoint(pt0)
    triggerPartialToUnstagedBlock(collapsed, winPt: winPt0)
    XCTAssertTrue(collapsed.stack.mounted.isEmpty)
    try collapsed.deliverWheel(lines: -6)
    XCTAssertGreaterThan(collapsed.stack.verticalPosition, 0, "前提: 全折りたたみ一覧がスクロールした")
    XCTAssertNil(collapsed.zone.hovered, "スクロールで離れた見出しの破棄ボタンホバーが残留しない")
    XCTAssertNil(collapsed.stack.hoveredButton)
    XCTAssertEqual(collapsed.stack.cursor(at: pt0), NSCursor.arrow, "指カーソルが残留しない")

    // 2. 全表示不可区画一覧（mounted == 0、pictureIndices 非空、先頭に張り付かない 2 番目見出し）
    let unavailable = try makeHeaderGuardFixture(
      fileCount: 8, targetIndex: 1, collapsed: false, unavailable: .notText)
    let pt1 = try unavailable.controlCenter(.unstageFile)
    let winPt1 = unavailable.windowPoint(pt1)
    triggerPartialToUnstagedBlock(unavailable, winPt: winPt1)
    XCTAssertTrue(unavailable.stack.mounted.isEmpty)
    XCTAssertFalse(unavailable.stack.pictureIndices.isEmpty)
    try unavailable.deliverWheel(lines: -3)
    XCTAssertGreaterThan(unavailable.stack.verticalPosition, 0, "前提: 表示不可区画一覧がスクロールした")
    XCTAssertNil(unavailable.zone.hovered, "スクロールで離れた表示不可区画見出しの破棄ボタンホバーが残留しない")
    XCTAssertNil(unavailable.stack.hoveredButton)
    XCTAssertEqual(unavailable.stack.cursor(at: pt1), NSCursor.arrow, "指カーソルが残留しない")
  }

  @MainActor
  private final class HeaderGuardFixture {
    let key: EditorDiff.Key
    let list: EditorDiffList
    let stack: MetalSurfaceStack
    let zone: DiffHeaderZone
    let window: OrbeWindowFake
    var stageState: DiffHeaderStageState
    var pressed: [DiffHeaderControl] = []

    init(
      key: EditorDiff.Key, list: EditorDiffList, stack: MetalSurfaceStack, zone: DiffHeaderZone,
      window: OrbeWindowFake, initialState: DiffHeaderStageState
    ) {
      self.key = key
      self.list = list
      self.stack = stack
      self.zone = zone
      self.window = window
      self.stageState = initialState
    }

    func setStageState(_ next: DiffHeaderStageState) {
      stageState = next
      list.refreshHeader(key)
    }

    func resetToPartial() {
      setStageState(.partial(DiffStageProgress(staged: 1, total: 2), canStage: true))
    }

    func controlFrame(_ control: DiffHeaderControl) throws -> CGRect {
      try XCTUnwrap(stack.buttonFrame(of: AnyHashable(control), in: zone))
    }

    func controlCenter(_ control: DiffHeaderControl) throws -> CGPoint {
      let frame = try controlFrame(control)
      return CGPoint(x: frame.midX, y: frame.midY)
    }

    func windowPoint(_ viewPoint: CGPoint) -> NSPoint {
      stack.view.convert(viewPoint, to: nil)
    }

    func movePointer(to windowPoint: NSPoint) {
      window.pointer = windowPoint
      NSApp.sendEvent(.mouse(.mouseMoved, at: windowPoint, in: window))
      stack.place.view.refreshPointer()
    }

    func deliverWheel(lines: Int32) throws {
      let cgWheel = try XCTUnwrap(
        CGEvent(
          scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1,
          wheel1: lines, wheel2: 0, wheel3: 0))
      let wheelEvent = try XCTUnwrap(NSEvent(cgEvent: cgWheel))
      _ = zone.guardWatcher?.handleInWindow(wheelEvent)
      stack.view.scrollWheel(with: wheelEvent)
    }
  }

  private func sendKeyA(in window: NSWindow) throws {
    let keyEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, characters: "a",
        charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    NSApp.sendEvent(keyEvent)
  }

  private func triggerPartialToUnstagedBlock(_ f: HeaderGuardFixture, winPt: NSPoint) {
    f.movePointer(to: winPt)
    XCTAssertEqual(f.zone.hovered, .unstageFile)
    deliverClick(at: winPt, in: f.window)
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
  }

  private func makeHeaderGuardFixture(
    fileCount: Int = 1, targetIndex: Int = 0, collapsed: Bool = true,
    unavailable: EditorDiff.Unavailable? = nil
  ) throws -> HeaderGuardFixture {
    let base = EditorSurfaces(queriesRoot: nil)
    let fileKeys = (0..<fileCount).map {
      EditorDiff.Key(root: "/work", path: "f\($0).swift", kind: .allChanges)
    }
    let targetKey = fileKeys[targetIndex]
    let list = try EditorDiffList(
      shape: .files, files: fileKeys, usesActionGutter: true, surfaces: base,
      documentStack: { _ in preconditionFailure("no text surface expected") },
      makeDiff: { key in
        let source: any EditorDiffSource
        if let unavailable {
          let mutable = MutableStageSource(old: nil, new: nil)
          mutable.setUnavailable(unavailable)
          source = mutable
        } else {
          source = FixedStageSource()
        }
        return EditorDiff(id: key, source: source, surfaces: base)
      })
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = stack.view
    placeOffscreen(window)
    holdUntilTestEnds(window)
    addTeardownBlock { @MainActor in
      window.contentView = nil
      list.close()
    }

    let initial: DiffHeaderStageState = .partial(
      DiffStageProgress(staged: 1, total: 2), canStage: true)
    let zone = try XCTUnwrap(list.header(of: targetKey))
    let fixture = HeaderGuardFixture(
      key: targetKey, list: list, stack: stack, zone: zone, window: window, initialState: initial)
    list.headerFacts = { [weak fixture] key, _, _ in
      guard let fixture else { return nil }
      let header = DiffFileHeader(
        key, facts: .changes(nil, usesDocument: true), mark: .none)
      return DiffHeaderFacts(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: key == targetKey ? fixture.stageState : .staged)
    }
    list.onHeaderPress = { [weak fixture] _, control in fixture?.pressed.append(control) }
    if collapsed {
      for key in fileKeys { list.setCollapsed(true, of: key) }
    }
    list.present(.inline, widths: DiffSideSplit.Widths(left: 424, right: 424))
    window.isKey = true
    stack.place.flush()
    if !collapsed {
      list.prepareToShow()
      stack.place.flush()
    }
    for key in fileKeys { list.refreshHeader(key) }
    stack.place.flush()
    return fixture
  }
}
