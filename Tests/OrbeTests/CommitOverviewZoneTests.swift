import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor @Observable
private final class UnpushedBox {
  var value: Bool
  init(_ value: Bool) { self.value = value }
}

/// コミット概要の先頭の絵の区画（`CommitOverviewZone`・`CommitOverviewPicture`）——`EditorDiffLead` 契約、
/// 選べる文（SHA・題・本文）、マージ注記、空/エラー/読み込み中カード、再読込ボタン、`isUnpushed` の自動観測、
/// 監視停止後の観測解除と解放時のリーク不在。
@MainActor
final class CommitOverviewZoneTests: OrbeTestCase {

  private func controls(in picture: ZonePicture) -> [CommitOverviewControl] {
    picture.layers.flatMap(\.layer.elements).compactMap { element in
      guard case .button(let button) = element else { return nil }
      return button.id.base as? CommitOverviewControl
    }
  }

  private func textIDs(in picture: ZonePicture) -> [String] {
    picture.layers.flatMap(\.layer.texts).compactMap { $0.id.base as? String }
  }

  private func lineStrings(in picture: ZonePicture) -> [String] {
    picture.layers.flatMap(\.layer.elements).compactMap { element in
      guard case .text(let line) = element else { return nil }
      return line.runs.map(\.string).joined()
    }
  }

  /// 通常・マージ・空・失敗 4 種の各状態で正しい選べる文・注記・状態カード・再読込ボタンが組まれる。
  func testPictureRendersSelectableTextsMergeNoteEmptyAndFailureCards() {
    let l10n = LocalizationStore(language: .ja)
    let now = Date(timeIntervalSince1970: 1_700_003_600)
    let authored = Date(timeIntervalSince1970: 1_700_001_200)

    // 通常＋マージ＋本文あり。
    let mergeValue = CommitOverviewValue(
      oid: "bf999e1234567890", shortSha: "bf999e1", subject: "Merge branch 'main'",
      body: "1 行目\n2 行目", author: "mio", authoredAt: authored, isUnpushed: true,
      firstParentShortSha: "10ad6ed",
      stats: .init(fileCount: 2, added: 22, deleted: 6), state: .ready, now: now, language: .ja)
    let mergePic = CommitOverviewPicture.render(mergeValue, hovered: nil, width: 900)
    XCTAssertEqual(textIDs(in: mergePic), ["sha", "title", "body"])
    let mergeLines = lineStrings(in: mergePic)
    XCTAssertTrue(mergeLines.contains(l10n.string(.editorCommitUnpushed)))
    XCTAssertTrue(
      mergeLines.contains(
        l10n.plural(
          2, one: .editorCommitChangedFilesOne, other: .editorCommitChangedFilesOther)))
    XCTAssertTrue(mergeLines.contains("+22"))
    XCTAssertTrue(mergeLines.contains("−6"))
    XCTAssertTrue(
      mergeLines.contains { $0.contains("10ad6ed") },
      "1 つ目の親 SHA を含むマージ注記が出る")
    XCTAssertTrue(controls(in: mergePic).isEmpty)

    // 空コミット。
    let emptyValue = CommitOverviewValue(
      oid: "7be04d5", shortSha: "7be04d5", subject: "空コミット", body: "", author: "mio",
      authoredAt: authored, isUnpushed: false, firstParentShortSha: nil,
      stats: .init(fileCount: 0, added: 0, deleted: 0), state: .empty, now: now, language: .ja)
    let emptyPic = CommitOverviewPicture.render(emptyValue, hovered: nil, width: 900)
    XCTAssertEqual(textIDs(in: emptyPic), ["sha", "title"], "本文が空なら body は出さない")
    XCTAssertTrue(lineStrings(in: emptyPic).contains(l10n.string(.editorCommitEmptyTitle)))
    XCTAssertTrue(controls(in: emptyPic).isEmpty)

    // 失敗 4 種はいずれも固有の理由文と再読込ボタンを出す。
    let failures: [GitCommitDetailFailure] = [
      .commitMissing, .shallowParentMissing, .parentMissing, .failed,
    ]
    let distinctMessages = Set(
      failures.map { CommitOverviewPicture.failureMessage($0, l10n: l10n) })
    XCTAssertEqual(distinctMessages.count, failures.count, "4 種の失敗は互いに異なる理由文を持つ")
    for failure in failures {
      let failedValue = CommitOverviewValue(
        oid: "3f2a91c", shortSha: "3f2a91c", subject: "失敗", body: "", author: "sora",
        authoredAt: authored, isUnpushed: false, firstParentShortSha: nil, stats: nil,
        state: .failed(failure), now: now, language: .ja)
      let failedPic = CommitOverviewPicture.render(failedValue, hovered: .reload, width: 900)
      let lines = lineStrings(in: failedPic)
      XCTAssertTrue(lines.contains(l10n.string(.editorCommitUnavailableTitle)))
      let normalized = lines.joined().replacingOccurrences(of: " ", with: "")
      let expected = CommitOverviewPicture.failureMessage(failure, l10n: l10n)
        .replacingOccurrences(of: " ", with: "")
      XCTAssertTrue(normalized.contains(expected))
      XCTAssertEqual(controls(in: failedPic), [.reload])
    }
  }

  /// `CommitSummary` 優先・`isUnpushed` の読み込み後反映・ホバー・再読込ボタン押下を検証する。
  func testZoneObservationAndReload() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let store = CommitDetailStore(root: repo.root, files: repo.files())
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }

    let l10n = LocalizationStore(language: .ja)
    let unpushed = UnpushedBox(true)
    let summary = CommitSummary(
      oid: oid, subject: "表示優先の題", author: nil, authoredAt: nil, isMerge: false,
      isUnpushed: true)
    let zone = CommitOverviewZone(
      summary: summary, store: store, isUnpushed: { unpushed.value }, language: { .ja })
    addTeardownBlock { @MainActor in zone.setWatching(false) }

    XCTAssertTrue(zone.coversTop)
    XCTAssertTrue(zone.rulesFirstHeader)
    var redraws = 0
    zone.redraw = { redraws += 1 }
    zone.setWatching(true)
    XCTAssertEqual(redraws, 1, "監視開始で即時再描画を 1 回求める")

    let loadingPic = zone.picture(width: 900)
    XCTAssertTrue(lineStrings(in: loadingPic).contains(l10n.string(.commonLoading)))
    XCTAssertTrue(lineStrings(in: loadingPic).contains(l10n.string(.editorCommitUnpushed)))

    let beforeLoadRedraws = redraws
    store.load(oid)
    pumpMain(until: { store.detail(oid: oid) != nil && redraws > beforeLoadRedraws }, "詳細確定で再描画")
    let loadedPic = zone.picture(width: 900)
    XCTAssertEqual(
      loadedPic.layers[0].layer.texts.first { $0.id == AnyHashable("title") }?.typeset.content
        .string, "表示優先の題", "題は CommitSummary を優先する")
    XCTAssertTrue(lineStrings(in: loadedPic).contains("t"), "summary.author が nil なら detail で補完する")

    // ホバーと再読込押下。
    let beforeHover = redraws
    zone.zone(.entered(CommitOverviewControl.reload))
    XCTAssertEqual(zone.hovered, .reload)
    XCTAssertGreaterThan(redraws, beforeHover)
    zone.zone(.exited(CommitOverviewControl.reload))
    XCTAssertNil(zone.hovered)

    let beforeReloadVersion = store.version
    zone.zone(.pressed(CommitOverviewControl.reload))
    XCTAssertGreaterThan(store.version, beforeReloadVersion, "再読込で force load が走る")
    pumpMain(until: { store.detail(oid: oid) != nil }, "再読込完了")
  }

  /// `setWatching(true)` 中は `isUnpushed` 変化で自動再描画し、`setWatching(false)` で停止する。
  /// また監視中のままスコープを抜けてもタイマー・観測が強参照せず解放される。
  func testZoneStopWatchingStopsRedrawAndDeallocates() throws {
    let repo = try TempGitRepo()
    let oid = repo.head()
    let store = CommitDetailStore(root: repo.root, files: repo.files())
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }

    let l10n = LocalizationStore(language: .ja)
    let unpushed = UnpushedBox(true)
    let summary = CommitSummary(
      oid: oid, subject: "監視テスト", author: "A", authoredAt: nil, isMerge: false, isUnpushed: true)

    weak var weakZone: CommitOverviewZone?
    do {
      let zone = CommitOverviewZone(
        summary: summary, store: store, isUnpushed: { unpushed.value }, language: { .ja })
      weakZone = zone

      var redraws = 0
      zone.redraw = { redraws += 1 }
      zone.setWatching(true)
      _ = zone.picture(width: 900)

      // 対: 監視中は isUnpushed 変化の次のターンで自動再描画が走る。
      let beforePushRedraws = redraws
      unpushed.value = false
      nextTurn()
      XCTAssertGreaterThan(
        redraws, beforePushRedraws,
        "監視中は isUnpushed 変化の次のターンで自動再描画される（これが待たずに成り立たなくなれば、setWatching(false) の観測停止確認も成り立たない）"
      )
      let pushedPic = zone.picture(width: 900)
      XCTAssertFalse(lineStrings(in: pushedPic).contains(l10n.string(.editorCommitUnpushed)))

      // setWatching(false) 後は isUnpushed が変わっても自動再描画されない。
      zone.setWatching(false)
      let stoppedRedraws = redraws
      unpushed.value = true
      nextTurn()
      XCTAssertEqual(redraws, stoppedRedraws, "監視停止後は isUnpushed 変化で再描画しない")

      // 再度監視開始したままスコープを抜けてもタイマー・観測が強参照せず解放される。
      zone.setWatching(true)
      _ = zone.picture(width: 900)
    }

    XCTAssertNil(weakZone, "監視中のまま参照を手放してもタイマーと観測がリークさせない")
  }
}
