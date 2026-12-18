import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 概要の一覧での、区画をまたぐコメントの欄の焦点と、書き込みの結果の出し方。
///
/// 壊れると何が起きるか。キーの行き先でない区画に新しいコメントの欄を開くと、欄は焦点の姿で描かれるのに、打った字と ⌘↵ が
/// 別のファイルの区画へ届く。返信が通らなかったとき、送信中に利用者が移った別の区画からキーの行き先を奪う。返信の結果を
/// 待つ間にその区画を畳む（確認済みにする）と、「返信して解決」の解決だけの失敗・返信の失敗・競合が伝わらない。畳んで開き
/// 直すと、送信中の返信のボタンが送信中の姿でなくなる。
extension EditorDiffListPullRequestTests {
  /// キーの行き先が README.md の区画のまま、StateHooks.swift の行の頭の印から新しいコメントの欄を開くと、StateHooks.swift の
  /// 区画がキーの行き先になり、打った字と ⌘↵ がその欄へ届く。
  func testOpeningADraftInASectionThatIsNotTheKeyMovesTheKeyToIt() throws {
    let hooks = try key(PrFixtureReview.path)
    let readme = try key("README.md")
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let (hooksDiff, hooksSurface) = try preparedSection(hooks)
    let (_, readmeSurface) = try preparedSection(readme)
    scene.pane.focusDiff(readmeSurface)
    XCTAssertIdentical(stack.keySurface, readmeSurface, "前提: README.md の区画がキーの行き先")

    let layer = try XCTUnwrap(hooksDiff.comments)
    layer.surface(hooksSurface, didMarkFrom: .document(11), to: .document(11))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 11)), "欄が開く")
    pumpMain(
      until: { hooksSurface.primary == .field(draft.composer.field.id) }, "開いた欄に焦点が入る")
    XCTAssertIdentical(stack.keySurface, hooksSurface, "欄を開いた区画がキーの行き先になる")
    XCTAssertEqual(stack.place.primary, .keySurface)

    stack.place.view.insertText("指摘")
    XCTAssertEqual(draft.composer.text, "指摘", "打った字は開いた欄に届く")
    scene.review.writes = .hold
    XCTAssertTrue(window.performKeyEquivalent(with: .key("\r")))
    let serial = try XCTUnwrap(draft.draftSerial)
    XCTAssertTrue(
      try XCTUnwrap(scene.panel.state).isWritingReview(.comment(serial)), "⌘↵ は開いた欄を送る")
  }

  /// 見せ方を替えて欄が別の面へ移っても、キーの行き先の区画の欄だけが、移った面で焦点とキーの行き先を保つ。キーの行き先で
  /// ない区画の欄は、移ってもキーの行き先を奪わない。
  func testSwitchingTheModeKeepsTheKeyOnlyWithTheFieldThatHadIt() throws {
    let readme = try key("README.md")
    let hooks = try key(PrFixtureReview.path)
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let widths = scene.pane.diffWidths(for: list)
    list.present(.inline, widths: widths)
    let (readmeDiff, readmeSurface) = try preparedSection(readme)
    let (_, hooksSurface) = try preparedSection(hooks)
    scene.pane.focusDiff(readmeSurface)
    let layer = try XCTUnwrap(readmeDiff.comments)
    layer.surface(readmeSurface, didMarkFrom: .source(2), to: .source(2))
    let draft = try XCTUnwrap(layer.draft(at: .at(.old, 2)), "前提: 削除行に欄が開く")
    pumpMain(
      until: { readmeSurface.primary == .field(draft.composer.field.id) }, "前提: 欄に焦点が入る")
    stack.place.view.insertText("書きかけ")

    // キーの行き先を移した後に見せ方を替えると、欄は古い側の面へ移るが、キーの行き先は移した区画のまま。
    scene.pane.focusDiff(hooksSurface)
    list.present(.side, widths: widths)
    let oldSurface = try XCTUnwrap(readmeDiff.oldSurface as? MetalTextSurface)
    pumpMain(until: { draft.surface === oldSurface }, "前提: 欄が古い側の面へ移る")
    XCTAssertIdentical(stack.keySurface, hooksSurface, "キーの行き先でない区画の欄は、キーの行き先を奪わない")

    // 欄に焦点を戻してから見せ方を替えると、欄は新しい側の面へ移り、キーの行き先も付いてくる。
    oldSurface.focus(draft.composer.field)
    XCTAssertIdentical(stack.keySurface, oldSurface, "前提: 欄の面がキーの行き先")
    list.present(.inline, widths: widths)
    pumpMain(until: { draft.surface === readmeSurface }, "前提: 欄が新しい側の面へ移る")
    XCTAssertIdentical(stack.keySurface, readmeSurface, "キーの行き先は欄に付いてくる")
    XCTAssertEqual(readmeSurface.primary, .field(draft.composer.field.id))
    stack.place.view.insertText("続き")
    XCTAssertTrue(draft.composer.text.contains("続き"), "打った字は移った欄に届く")
  }

  /// 返信を送っている間に利用者が別の区画（README.md）の本文へ移っていれば、返信が通らなくても、キーの行き先と焦点を返信欄へ
  /// 戻さない。
  func testAFailedReplyDoesNotTakeTheKeyFromTheSectionTheUserMovedTo() throws {
    scene.review.dropPendingReview()
    let hooks = try sendReplyAndHoldTheAnswer(.reply(.published, resolve: false))
    let stack = try XCTUnwrap(list.stack as? MetalSurfaceStack)
    let (hooksDiff, hooksSurface) = try preparedSection(hooks)
    let zone = try XCTUnwrap(hooksDiff.comments?.zone(thread: "T_sora"))
    let (_, readmeSurface) = try preparedSection(try key("README.md"))
    scene.pane.focusDiff(readmeSurface)

    scene.review.writes = .fail(.unreachable)
    scene.review.release()
    pumpMain(until: { zone.band != nil }, "前提: 失敗が届く")
    XCTAssertIdentical(stack.keySurface, readmeSurface, "移った区画がキーの行き先のまま")
    XCTAssertNotEqual(hooksSurface.primary, .field(zone.composer.field.id), "返信欄を主に戻さない")
  }

  /// 「返信して解決」の結果を待つ間にその区画を畳み、返信だけが通って解決が通らなければ、区画が開き、作り直した層が解決できな
  /// かったことを帯で知らせる（確認済みの印は変えない）。
  func testAResolveFailureArrivingWhileTheSectionIsFoldedOpensItAndShowsTheBand() throws {
    scene.review.dropPendingReview()
    scene.review.resolveFailure = .unreachable
    let band = try bandAfterFolding(
      .reply(.published, resolve: true), answer: .succeed)
    let language = scene.pane.localization.language
    XCTAssertEqual(
      band,
      .failure(
        L10n.format(
          .editorPrThreadPublishedNotResolved, language,
          PrPanelText.writeFailure(.unreachable, language))))
  }

  /// 返信の結果を待つ間にその区画を畳み、返信が通らなければ、区画が開き、作り直した層が失敗の帯を出す（書きかけは欄に残る）。
  func testAFailedReplyArrivingWhileTheSectionIsFoldedOpensItAndShowsTheBand() throws {
    scene.review.dropPendingReview()
    let band = try bandAfterFolding(
      .reply(.published, resolve: false), answer: .fail(.unreachable))
    XCTAssertEqual(
      band, .failure(PrPanelText.writeFailure(.unreachable, scene.pane.localization.language)))
    let layer = list.diff(of: try key(PrFixtureReview.path))?.comments
    let zone = try XCTUnwrap(layer?.zone(thread: "T_sora"))
    XCTAssertEqual(zone.composer.text, "返信", "書きかけは欄に残る")
  }

  /// すぐ公開する返信の結果を待つ間にその区画を畳み、未送信のレビューがあって競合すれば、区画が開き、作り直した層が競合の帯を出す。
  func testAConflictArrivingWhileTheSectionIsFoldedOpensItAndShowsTheBand() throws {
    let band = try bandAfterFolding(.reply(.published, resolve: false), answer: .succeed)
    XCTAssertEqual(band, .conflict)
  }

  /// 返信の結果を待つ間に区画を畳んで開き直すと、作り直した層の押したボタンが送信中の姿のまま。結果が届けば外れる。
  func testReopeningASectionWhileAReplyIsSendingKeepsTheSendingButton() throws {
    scene.review.dropPendingReview()
    let control = PrCommentControl.reply(.published, resolve: false)
    let hooks = try sendReplyAndHoldTheAnswer(control)
    try foldReleasingTheLayer(hooks)

    list.setCollapsed(false, of: hooks)
    let list = list!
    let zone = { list.diff(of: hooks)?.comments?.zone(thread: "T_sora") }
    pumpMain(until: { zone()?.isWriting == true }, "作り直した層がスレッドを書き込みの最中の姿で置く")
    XCTAssertEqual(zone()?.sendingReply, control, "押したボタンは送信中の姿のまま")

    scene.review.writes = .succeed
    scene.review.release()
    pumpMain(until: { zone()?.isWriting == false }, "結果が届く")
    XCTAssertNil(zone()?.sendingReply)
    XCTAssertNil(zone()?.band)
  }

  // MARK: - 補助

  /// 区画 `key` の差分とコメント層が揃うのを待ち、差分と新しい側の面を返す。
  private func preparedSection(_ key: EditorDiff.Key) throws -> (EditorDiff, MetalTextSurface) {
    let list = list!
    pumpMain(
      until: {
        list.diff(of: key)?.content == .ready && list.diff(of: key)?.comments?.isSettled == true
      },
      "前提: \(key.path) の差分とコメント層が揃う")
    let diff = try XCTUnwrap(list.diff(of: key))
    return (diff, try XCTUnwrap(diff.newSurface as? MetalTextSurface))
  }

  /// StateHooks.swift の区画の T_sora の返信欄に「返信」を打ち、答えを保留して `control` を押す（送信中にする）。区画の識別を返す。
  private func sendReplyAndHoldTheAnswer(_ control: PrCommentControl) throws -> EditorDiff.Key {
    let hooks = try key(PrFixtureReview.path)
    let (diff, surface) = try preparedSection(hooks)
    let zone = try XCTUnwrap(diff.comments?.zone(thread: "T_sora"))
    pumpMain(
      until: { surface.rows.block(ofZone: ObjectIdentifier(zone)) != nil }, "前提: スレッドが置かれる")
    scene.pane.focusDiff(surface)
    surface.focus(zone.composer.field)
    surface.replaceText(of: zone.composer.field, with: "返信")
    scene.review.writes = .hold
    zone.zone(.pressed(control))
    XCTAssertEqual(zone.sendingReply, control, "前提: 押したボタンが送信中")
    return hooks
  }

  /// 区画 `key` を確認済みの印に合わせて畳み、区画の差分とコメントの層が手放されたことを確かめる。
  private func foldReleasingTheLayer(_ key: EditorDiff.Key) throws {
    weak var layer = list.diff(of: key)?.comments
    XCTAssertNotNil(layer, "前提: コメントの層がある")
    list.followMarks { $0 == key }
    XCTAssertTrue(list.isCollapsed(key), "前提: 区画を畳む")
    XCTAssertNil(list.diff(of: key), "前提: 畳んだ区画の差分を手放す")
    XCTAssertNil(layer, "前提: コメントの層も手放す")
  }

  /// StateHooks.swift の T_sora へ `control` で返信し、結果を待つ間に区画を畳んでから、答え方 `answer` で結果を返す。区画が
  /// 開き、作り直した層のスレッドに出た帯を返す。
  private func bandAfterFolding(
    _ control: PrCommentControl, answer: PrFixtureReview.Writes
  ) throws -> PrCommentBand? {
    let hooks = try sendReplyAndHoldTheAnswer(control)
    try foldReleasingTheLayer(hooks)

    scene.review.writes = answer
    scene.review.release()
    let list = list!
    pumpMain(until: { !list.isCollapsed(hooks) }, "帯が届いた区画を開く")
    let zone = { list.diff(of: hooks)?.comments?.zone(thread: "T_sora") }
    pumpMain(until: { zone()?.band != nil }, "作り直した層が帯を出す")
    XCTAssertNil(zone()?.sendingReply, "送信中の姿は外れる")
    XCTAssertFalse(
      try XCTUnwrap(scene.panel.state).isViewed(PrFixtureReview.path), "確認済みの印は変えない")
    return zone()?.band
  }
}
