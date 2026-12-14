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
    let keyEvent = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: f.window.windowNumber, context: nil, characters: "a",
        charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    NSApp.sendEvent(keyEvent)
    XCTAssertEqual(f.zone.hovered, .discardFile, "キー操作でホバー強調が即復帰")
    XCTAssertEqual(f.stack.cursor(at: pt), NSCursor.pointingHand, "キー操作で .pointingHand へ即復帰")
    deliverClick(at: winPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)

    // 2. ホイール（スクロール）: 張り付き見出し上でポインタを動かさずホイールしても解除・復帰
    f.resetToPartial()
    triggerPartialToUnstagedBlock(f, winPt: winPt)
    let cgWheel = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .line, wheelCount: 1, wheel1: -2,
        wheel2: 0, wheel3: 0))
    f.stack.view.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: cgWheel)))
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

  /// 全ステージ済み `.staged`（別スロット）からの解除遷移や、差し替え前の非アクティブ・枠外離脱では
  /// 誤破棄防止が誤発動・残留せず、意図的な初回クリックがそのまま通る。
  func testHeaderGuardIgnoresStagedSlotTransitionAndInactiveRedraw() throws {
    let f = try makeHeaderGuardFixture()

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
    XCTAssertEqual(f.stack.cursor(at: discardPt), NSCursor.pointingHand)
    deliverClick(at: discardWinPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)

    // 2. `.partial` で押下後、差し替え前に窓が非アクティブになると同期 .entered が来ず即解除
    f.resetToPartial()
    let partialPt = try f.controlCenter(.unstageFile)
    let partialWinPt = f.windowPoint(partialPt)
    f.movePointer(to: partialWinPt)
    deliverClick(at: partialWinPt, in: f.window)
    f.window.isKey = false
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
    XCTAssertEqual(f.stack.cursor(at: partialPt), NSCursor.pointingHand, "非アクティブ時の差し替えでは残留しない")
    f.window.isKey = true
    f.movePointer(to: partialWinPt)
    XCTAssertEqual(f.zone.hovered, .discardFile)
    deliverClick(at: partialWinPt, in: f.window)
    XCTAssertEqual(f.pressed.last, .discardFile)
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

    func controlCenter(_ control: DiffHeaderControl) throws -> CGPoint {
      let frame = try XCTUnwrap(stack.buttonFrame(of: AnyHashable(control), in: zone))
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
  }

  private func triggerPartialToUnstagedBlock(_ f: HeaderGuardFixture, winPt: NSPoint) {
    f.movePointer(to: winPt)
    XCTAssertEqual(f.zone.hovered, .unstageFile)
    deliverClick(at: winPt, in: f.window)
    f.setStageState(.unstaged(canStage: true, canDiscard: true))
  }

  private func makeHeaderGuardFixture() throws -> HeaderGuardFixture {
    let base = EditorSurfaces(queriesRoot: nil)
    let fileKey = EditorDiff.Key(root: "/work", path: "a.swift", kind: .allChanges)
    let list = try EditorDiffList(
      shape: .files, files: [fileKey], usesActionGutter: true, surfaces: base,
      documentStack: { _ in preconditionFailure("collapsed") },
      makeDiff: { EditorDiff(id: $0, source: FixedStageSource(), surfaces: base) })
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
    let zone = try XCTUnwrap(list.headers[fileKey])
    let fixture = HeaderGuardFixture(
      key: fileKey, list: list, stack: stack, zone: zone, window: window, initialState: initial)
    let header = DiffFileHeader(
      fileKey, facts: .changes(nil, usesDocument: true), mark: .none)
    list.headerFacts = { [weak fixture] _, _, _ in
      guard let fixture else { return nil }
      return DiffHeaderFacts(
        header: header, lineCounts: nil, navigation: .path, unresolvedCount: 0,
        stageState: fixture.stageState)
    }
    list.onHeaderPress = { [weak fixture] _, control in fixture?.pressed.append(control) }
    list.setCollapsed(true, of: fileKey)
    list.present(.inline, widths: DiffSideSplit.Widths(left: 424, right: 424))
    window.isKey = true
    stack.place.flush()
    list.refreshHeader(fileKey)
    stack.place.flush()
    return fixture
  }
}
