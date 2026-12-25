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

  func testPictureRendersSelectableTextsMergeNoteEmptyAndFailureCards() {
    let l10n = LocalizationStore(language: .ja)
    let now = Date(timeIntervalSince1970: 1_700_003_600)
    let authored = Date(timeIntervalSince1970: 1_700_001_200)
    let ago = ElapsedText.ago(authored, now: now, language: .ja)

    let mergeValue = CommitOverviewValue(
      shortSha: "bf999e1", subject: "Merge branch 'main'",
      body: "1 行目\n2 行目", author: "mio", authoredAgo: ago, isUnpushed: true,
      firstParentShortSha: "10ad6ed",
      stats: .init(fileCount: 2, added: 22, deleted: 6), state: .ready, language: .ja)
    let mergePic = CommitOverviewPicture.render(mergeValue, hovered: nil, width: 900)
    XCTAssertEqual(mergePic.layers.count, 3, "ヘッダ・本文・フッタの 3 層へ分離する")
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

    let emptyValue = CommitOverviewValue(
      shortSha: "7be04d5", subject: "空コミット", body: "", author: "mio",
      authoredAgo: ago, isUnpushed: false, firstParentShortSha: nil,
      stats: .init(fileCount: 0, added: 0, deleted: 0), state: .empty, language: .ja)
    let emptyPic = CommitOverviewPicture.render(emptyValue, hovered: nil, width: 900)
    XCTAssertEqual(textIDs(in: emptyPic), ["sha", "title"], "本文が空なら body は出さない")
    XCTAssertTrue(lineStrings(in: emptyPic).contains(l10n.string(.editorCommitEmptyTitle)))
    XCTAssertTrue(controls(in: emptyPic).isEmpty)

    let failures: [GitCommitDetailFailure] = [
      .commitMissing, .shallowParentMissing, .parentMissing, .failed,
    ]
    let distinctMessages = Set(
      failures.map { CommitOverviewPicture.failureMessage($0, l10n: l10n) })
    XCTAssertEqual(distinctMessages.count, failures.count, "4 種の失敗は互いに異なる理由文を持つ")
    for failure in failures {
      let failedValue = CommitOverviewValue(
        shortSha: "3f2a91c", subject: "失敗", body: "", author: "sora",
        authoredAgo: ago, isUnpushed: false, firstParentShortSha: nil, stats: nil,
        state: .failed(failure), language: .ja)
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

    store.load(oid)
    XCTAssertEqual(store.entries[oid], .loading)
    let loadingPic = zone.picture(width: 900)
    XCTAssertTrue(lineStrings(in: loadingPic).contains(l10n.string(.commonLoading)))
    XCTAssertTrue(lineStrings(in: loadingPic).contains(l10n.string(.editorCommitUnpushed)))

    let beforeLoadRedraws = redraws
    pumpMain(until: { store.detail(oid: oid) != nil && redraws > beforeLoadRedraws }, "詳細確定で再描画")
    let loadedPic = zone.picture(width: 900)
    XCTAssertTrue(zone.isBodySettled, "空本文では詳細確定直後から isBodySettled == true")
    XCTAssertEqual(
      loadedPic.layers[0].layer.texts.first { $0.id == AnyHashable("title") }?.typeset.content
        .string, "表示優先の題", "題は CommitSummary を優先する")
    XCTAssertTrue(lineStrings(in: loadedPic).contains("t"), "summary.author が nil なら detail で補完する")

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
    weak var deinitTimer: Timer?
    do {
      let zone = CommitOverviewZone(
        summary: summary, store: store, isUnpushed: { unpushed.value }, language: { .ja })
      weakZone = zone

      var redraws = 0
      zone.redraw = { redraws += 1 }
      zone.setWatching(true)
      let startedTimer =
        Mirror(reflecting: zone).children.first { $0.label == "timer" }?.value
        as? Timer
      XCTAssertEqual(startedTimer?.isValid, true, "監視開始で 1 分タイマーが有効になる")
      _ = zone.picture(width: 900)

      let beforePushRedraws = redraws
      unpushed.value = false
      nextTurn()
      XCTAssertGreaterThan(
        redraws, beforePushRedraws,
        "監視中は isUnpushed 変化の次のターンで自動再描画される（これが待たずに成り立たなくなれば、setWatching(false) の観測停止確認も成り立たない）"
      )
      let pushedPic = zone.picture(width: 900)
      XCTAssertFalse(lineStrings(in: pushedPic).contains(l10n.string(.editorCommitUnpushed)))

      zone.setWatching(false)
      XCTAssertEqual(startedTimer?.isValid, false, "監視停止でタイマーが invalidate される")
      let stoppedRedraws = redraws
      unpushed.value = true
      nextTurn()
      XCTAssertEqual(redraws, stoppedRedraws, "監視停止後は isUnpushed 変化で再描画しない")

      zone.setWatching(true)
      let restartedTimer =
        Mirror(reflecting: zone).children.first { $0.label == "timer" }?.value
        as? Timer
      deinitTimer = restartedTimer
      XCTAssertEqual(restartedTimer?.isValid, true)
      _ = zone.picture(width: 900)
    }

    XCTAssertNil(weakZone, "監視中のまま参照を手放してもタイマーと観測がリークさせない")
    XCTAssertEqual(deinitTimer?.isValid ?? false, false, "解放時にタイマーが invalidate される")
  }
}

extension CommitOverviewZoneTests {
  func testAsyncBodyTypesettingWidthCacheAndLayerReuse() throws {
    let repo = try TempGitRepo()
    try repo.write("body.txt", "hello\n")
    XCTAssertTrue(repo.git(["add", "body.txt"]).isSuccess)
    let longLine = String(repeating: "コミット本文の折り返し検証 ", count: 12)
    XCTAssertTrue(
      repo.git(["commit", "-qm", "subject line\n\n\(longLine)\n\nsecond paragraph"]).isSuccess)
    let oid = repo.head()

    let store = CommitDetailStore(root: repo.root, files: repo.files())
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }
    store.load(oid)
    pumpMain(until: { store.detail(oid: oid) != nil }, "本文ありコミット詳細読み込み")

    let unpushed = UnpushedBox(true)
    let summary = CommitSummary(
      oid: oid, subject: "subject line", author: "mio",
      authoredAt: Date(timeIntervalSinceNow: -86_400 * 3), isMerge: false, isUnpushed: true)
    let zone = CommitOverviewZone(
      summary: summary, store: store, isUnpushed: { unpushed.value }, language: { .ja })
    addTeardownBlock { @MainActor in zone.setWatching(false) }

    var redraws = 0
    zone.redraw = { redraws += 1 }
    zone.setWatching(true)
    XCTAssertFalse(zone.isBodySettled, "本文ありの初回描画前は未完了")

    let beforeTypeset = redraws
    let initialPic = zone.picture(width: 900)
    XCTAssertEqual(textIDs(in: initialPic), ["sha", "title"], "初回組版完了前は本文層なし")
    XCTAssertFalse(zone.isBodySettled)
    pumpMain(until: { redraws > beforeTypeset }, "本文の裏スレッド組版完了で redraw 発火")

    let settled900 = zone.picture(width: 900)
    XCTAssertTrue(zone.isBodySettled)
    XCTAssertEqual(textIDs(in: settled900), ["sha", "title", "body"])
    let bodyLayer900 = settled900.layers[1].layer

    zone.zone(.entered(CommitOverviewControl.reload))
    let hoveredPic = zone.picture(width: 900)
    XCTAssertTrue(hoveredPic.layers[1].layer === bodyLayer900, "ホバー変化で本文層を再組版しない")

    unpushed.value = false
    let pushedPic = zone.picture(width: 900)
    XCTAssertTrue(pushedPic.layers[1].layer === bodyLayer900, "ヘッダ更新で本文層を再組版しない")
    XCTAssertFalse(pushedPic.layers[0].layer === settled900.layers[0].layer, "ヘッダ層は更新される")

    let beforeResize = redraws
    let resizingPic = zone.picture(width: 420)
    XCTAssertFalse(zone.isBodySettled, "別幅の組版完了前は isBodySettled == false")
    XCTAssertTrue(resizingPic.layers[1].layer === bodyLayer900, "組版中は他幅キャッシュを仮層として返す")
    pumpMain(until: { redraws > beforeResize }, "幅 420 の本文組版完了")

    let settled420 = zone.picture(width: 420)
    XCTAssertTrue(zone.isBodySettled)
    XCTAssertFalse(settled420.layers[1].layer === bodyLayer900, "幅 420 の新層へ切り替わる")
    XCTAssertGreaterThan(settled420.height, settled900.height, "狭幅折り返しで高さが増える")

    let backTo900 = zone.picture(width: 900)
    XCTAssertTrue(zone.isBodySettled, "直近 3 幅キャッシュから即座に復元される")
    XCTAssertTrue(backTo900.layers[1].layer === bodyLayer900)
  }

  func testBodyWidthCacheKeepsTheThreeMostRecentlyUsedWidths() throws {
    let repo = try TempGitRepo()
    let longLine = String(repeating: "コミット本文の折り返し検証 ", count: 12)
    let zone = try watchedBodyZone(in: repo, body: longLine)
    func settle(_ width: CGFloat) -> ZonePicture {
      pumpMain(
        until: {
          _ = zone.picture(width: width)
          return zone.isBodySettled
        }, "幅 \(width) の本文組版完了")
      return zone.picture(width: width)
    }

    let bodyLayer900 = settle(900).layers[1].layer
    let bodyLayer420 = settle(420).layers[1].layer
    XCTAssertTrue(zone.picture(width: 900).layers[1].layer === bodyLayer900, "前提: 900 を使い直す")
    _ = settle(600)
    _ = settle(700)

    let evicted420 = zone.picture(width: 420)
    XCTAssertFalse(zone.isBodySettled, "最も前に使った幅 420 は追い出されて組み直す")
    XCTAssertFalse(evicted420.layers[1].layer === bodyLayer420, "追い出した幅の層は返さない")
    XCTAssertTrue(
      zone.picture(width: 900).layers[1].layer === bodyLayer900, "使い直した幅 900 は組み直さない")
  }

  func testUnplacedZeroWidthDoesNotTypesetBody() throws {
    let repo = try TempGitRepo()
    let zone = try watchedBodyZone(in: repo, body: "body paragraph")
    let bodies = try XCTUnwrap(
      Mirror(reflecting: zone).children.first { $0.label == "bodies" }?.value
        as? CommitOverviewBodies)

    let unplaced = zone.picture(width: 0)
    XCTAssertFalse(textIDs(in: unplaced).contains("body"), "幅 0 では本文層を出さない")
    XCTAssertFalse(bodies.isTypesetting, "幅 0 では本文の組版を始めない")
    XCTAssertFalse(zone.isBodySettled)

    _ = zone.picture(width: 900)
    XCTAssertTrue(bodies.isTypesetting, "幅が決まると本文の組版を始める")
    pumpMain(
      until: {
        _ = zone.picture(width: 900)
        return zone.isBodySettled
      }, "幅 900 の本文組版完了")
    XCTAssertEqual(textIDs(in: zone.picture(width: 900)), ["sha", "title", "body"])
  }

  private func watchedBodyZone(in repo: TempGitRepo, body: String) throws -> CommitOverviewZone {
    try repo.write("body.txt", "hello\n")
    XCTAssertTrue(repo.git(["add", "body.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "subject line\n\n\(body)"]).isSuccess)
    let oid = repo.head()

    let store = CommitDetailStore(root: repo.root, files: repo.files())
    store.isLive = true
    addTeardownBlock { @MainActor in store.invalidate() }
    store.load(oid)
    pumpMain(until: { store.detail(oid: oid) != nil }, "本文ありコミット詳細読み込み")

    let summary = CommitSummary(
      oid: oid, subject: "subject line", author: "mio", authoredAt: nil, isMerge: false,
      isUnpushed: false)
    let zone = CommitOverviewZone(
      summary: summary, store: store, isUnpushed: { false }, language: { .ja })
    addTeardownBlock { @MainActor in zone.setWatching(false) }
    zone.setWatching(true)
    return zone
  }
}
