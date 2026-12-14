import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PrOverviewZoneTests {
  /// 説明を開いたまま本文が書き換わっても、新しい本文を組み終えるまで前の説明の層と本文を出したままにし、組み終えたら新しい
  /// 層と本文へ差し替える。
  func testEditingDescriptionKeepsPreviousBodyUntilNewBodyIsTypeset() throws {
    let f = try makeFixture(body: "最初の説明文")
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    f.zone.setWatching(true)
    f.panel.isDescriptionOpen = true
    redraws = 0
    _ = f.zone.picture(width: 900)
    let before = waitForDescriptionSettled(
      f.zone, redraws: { redraws }, "前提: 最初の説明を組み終える")
    XCTAssertEqual(before.layers.count, 4, "前提: 頭・説明・状態・スレッドの 4 層がある")
    XCTAssertEqual(
      before.layers[1].layer.texts.map(\.typeset.content.string), ["最初の説明文"])
    XCTAssertTrue(f.zone.isDescriptionSettled)

    let head = try XCTUnwrap(f.state.content?.headCommit)
    f.gitHub.content = .success(makeContent(body: "書き換えた説明文", head: head))
    f.state.reload()
    pumpMain(until: { f.state.content?.body == "書き換えた説明文" }, "前提: PR の本文が書き換わる")
    redraws = 0
    let whileTypesetting = f.zone.picture(width: 900)
    XCTAssertEqual(whileTypesetting.layers.count, 4, "新しい本文の組版完了前も前の説明を残す")
    XCTAssertIdentical(
      whileTypesetting.layers[1].layer, before.layers[1].layer, "組版中は前の説明の層参照を保つ")
    XCTAssertEqual(
      whileTypesetting.layers[1].layer.texts.map(\.typeset.content.string), ["最初の説明文"])
    XCTAssertFalse(f.zone.isDescriptionSettled, "新しい本文の組版中は settled でない")

    let after = waitForDescriptionSettled(
      f.zone, redraws: { redraws }, "新しい本文を組み終えて再描画する")
    XCTAssertEqual(after.layers.count, 4, "組版完了後は 4 層に戻る")
    XCTAssertNotIdentical(after.layers[1].layer, before.layers[1].layer, "組版完了後は新しい説明層へ差し替わる")
    XCTAssertEqual(
      after.layers[1].layer.texts.map(\.typeset.content.string), ["書き換えた説明文"])
    XCTAssertTrue(f.zone.isDescriptionSettled)
  }

  /// `setWatching(false)` の間は、状態の変化でも説明の組版完了でも再描画を発火しない。
  func testNotWatchingSuppressesObservationAndBodyTypesetRedraws() throws {
    let f = try makeFixture(body: "非表示中に組版される説明文")
    var redraws = 0
    f.zone.redraw = { redraws += 1 }
    f.zone.setWatching(true)
    _ = f.zone.picture(width: 900)

    f.zone.setWatching(false)
    redraws = 0
    f.panel.isChecksOpen = true
    nextTurn()
    XCTAssertEqual(redraws, 0, "観測停止中は状態変化で再描画しない")

    f.panel.isDescriptionOpen = true
    pumpMain(
      until: {
        _ = f.zone.picture(width: 900)
        return f.zone.isDescriptionSettled
      }, "前提: 観測停止中でも裏の説明組版は完了する")
    XCTAssertEqual(redraws, 0, "観測停止中は説明の組版完了でも再描画しない")

    f.zone.setWatching(true)
    XCTAssertEqual(redraws, 1, "観測を再開すると再描画する")
    _ = f.zone.picture(width: 900)
    redraws = 0
    f.panel.isChecksOpen.toggle()
    nextTurn()
    XCTAssertEqual(redraws, 1, "観測再開後は状態変化で再び再描画する")
  }

  /// PR 概要の題にはデザインシステムの負の字間（`editorPrOverviewTitleTracking`）が適用される。
  func testOverviewTitleAppliesNegativeTracking() throws {
    let f = try makeFixture()
    let picture = f.zone.picture(width: 900)
    let title = try XCTUnwrap(
      picture.layers[0].layer.texts.first { $0.id == AnyHashable("title") }, "題の選べる文がある")
    XCTAssertEqual(
      title.typeset.content.styles.first?.kern, Theme.Typography.editorPrOverviewTitleTracking)
    let untracked = ZoneTextLayout.typeset(
      ZoneStyledText([
        (
          title.typeset.content.string,
          ZoneTextStyle(
            font: Theme.Typography.editorPrOverviewTitle, color: Theme.Color.textPrimary)
        )
      ]),
      width: PrOverviewPicture.contentWidth(900))
    let trackedWidth = try XCTUnwrap(title.typeset.lines.first?.width)
    let untrackedWidth = try XCTUnwrap(untracked.lines.first?.width)
    XCTAssertLessThan(trackedWidth, untrackedWidth, "負の字間で題の行幅が詰まる")
  }

  /// 見せている状態のまま解放されても、1 分ごとのタイマーが RunLoop に残留しない。
  func testDeinitializingWhileWatchingInvalidatesTheMinuteTimer() throws {
    let f = try makeFixture(body: "")
    var leaked: Timer?
    do {
      let zone = PrOverviewZone(panel: f.panel, state: f.state, language: { .ja })
      zone.setWatching(true)
      leaked = timer(in: zone)
    }
    let active = try XCTUnwrap(leaked)
    addTeardownBlock { @MainActor in active.invalidate() }
    XCTAssertFalse(active.isValid, "解放時にタイマーが invalidate される")
  }
}
