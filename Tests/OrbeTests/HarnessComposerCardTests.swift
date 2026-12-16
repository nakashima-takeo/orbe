import Foundation
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 浮遊コンポーザーカードを支えるモデル層の契約（完了メタ行の生成条件とロケール非依存の所要時間、
/// ライブ表示の粗い観測フラグ同期、確認待ち到着時の入力欄折りたたみ、経過秒・状態表示の整形）を守る。
///
/// 壊れると何が起きるか。完了メタが途中完了や子待ちの区切りにも出る、`60.0s` のような繰り上がり表記が出る。
/// ライブキャップや生成中キャレットが消えない・出ない。裏エージェントの確認要求が届いた瞬間に入力欄へ
/// 打ち込んでいたキーが確認カードの承認として扱われる、または入力中の下書きが画面から消える。
@MainActor
final class HarnessComposerCardTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  /// 所要時間は 1 分未満を 0.1 秒単位、1 時間未満を分秒、それ以上を時分で表し、丸めの繰り上がりで
  /// `60.0s` や `60m` を出さない。
  func testTurnDurationFormatIsLocaleIndependentAcrossRoundingBoundaries() {
    let cases: [(Int, String)] = [
      (-5, "0.0s"),
      (0, "0.0s"),
      (49, "0.0s"),
      (50, "0.1s"),
      (14_240, "14.2s"),
      (59_949, "59.9s"),
      (59_950, "1m 0s"),
      (61_499, "1m 1s"),
      (3_599_499, "59m 59s"),
      (3_599_500, "1h 0m"),
      (7_325_000, "2h 2m"),
    ]
    for (ms, expected) in cases {
      XCTAssertEqual(
        HarnessStreamEntryMapper.formatTurnDuration(ms: ms), expected, "\(ms) ms の表記")
    }
  }

  /// 完了メタ行は待ち条件なしの着地完了だけに出し、種別・モデル・所要時間を ` · ` と ` / ` で結ぶ。
  func testTurnMetaAppearsOnlyForLandedCompletionWithRecordedMeta() {
    let meta = HarnessTurnMeta(kind: .claude, model: "claude-opus-4-6", durationMs: 14_240)
    XCTAssertEqual(
      HarnessStreamEntryMapper.turnMetaText(meta), "claude / claude-opus-4-6 · 14.2s")
    XCTAssertEqual(
      HarnessStreamEntryMapper.turnMetaText(
        HarnessTurnMeta(kind: .codex, model: nil, durationMs: 900)),
      "codex · 0.9s", "モデル未記録なら種別と所要時間だけを出す")

    let landed = HarnessStreamEntryMapper.mapOutcome(
      id: "o1", outcome: .completed(waits: [], reportedTo: nil, held: false, meta: meta))
    XCTAssertEqual(landed.count, 1)
    guard case .turnMeta(let text) = landed.first?.kind else {
      return XCTFail("着地完了は完了メタ行になる")
    }
    XCTAssertEqual(text, "claude / claude-opus-4-6 · 14.2s")
    XCTAssertFalse(landed[0].isTurnAnchor, "完了メタ行はターンジャンプの錨にしない")

    let waiting = HarnessStreamEntryMapper.mapOutcome(
      id: "o2",
      outcome: .completed(
        waits: [.child("s2")], reportedTo: nil, held: false, meta: meta))
    XCTAssertTrue(waiting.isEmpty, "子待ちへ入る途中完了には完了メタを出さない")

    let noMeta = HarnessStreamEntryMapper.mapOutcome(
      id: "o3", outcome: .completed(waits: [], reportedTo: nil, held: false, meta: nil))
    XCTAssertTrue(noMeta.isEmpty, "メタ未記録の完了は何も出さない")

    let held = HarnessStreamEntryMapper.mapOutcome(
      id: "o4", outcome: .completed(waits: [], reportedTo: nil, held: true, meta: meta))
    guard case .log = held.first?.kind else {
      return XCTFail("報告先送りはメタではなくログ行で示す")
    }
  }

  /// ライブ表示の粗い観測フラグ（キャップ表示・生成中）は詳細と差分同期し、表示内容の消去で必ず畳む。
  func testLiveActivityCoarseFlagsFollowDetailAndClearOnStreamContentReset() {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil),
      sessions: [Self.rootSession(state: .working)],
      pendingBySession: ["s1": [.message(text: "生成中の回答")]],
      previewNow: Date(timeIntervalSinceReferenceDate: 1_000),
      previewTurnStartedAt: Date(timeIntervalSinceReferenceDate: 986)
    )
    XCTAssertTrue(model.showsLiveStrip)
    XCTAssertTrue(model.isDisplayedStreaming)
    XCTAssertEqual(model.liveActivity.displayedPhase, .streaming)
    XCTAssertEqual(model.liveActivity.startedAt, Date(timeIntervalSinceReferenceDate: 986))
    XCTAssertTrue(model.makeSessionStreamData().isDisplayedStreaming)
    XCTAssertTrue(model.makeSessionStreamData().isStaticPreview, "固定時刻プレビューは静止描画")

    model.clearStreamContent()
    XCTAssertEqual(model.liveActivity, .hidden)
    XCTAssertFalse(model.showsLiveStrip, "表示内容の消去でライブキャップを畳む")
    XCTAssertFalse(model.isDisplayedStreaming, "表示内容の消去で生成中キャレットを消す")
  }

  /// 問い合わせ 0→1 到着時、空の下書きなら入力欄を畳み、入力中の下書きがあれば展開を保つ。
  /// 全解消で展開状態を戻し、確認待ちが無いときの展開操作は無視する。
  func testInquiryArrivalCollapsesEmptyComposerButKeepsDraftExpanded() {
    let collapsing = Self.liveModel()
    XCTAssertTrue(collapsing.showsComposerInput)
    collapsing.setComposerExpandedDuringInquiry(true)
    XCTAssertFalse(collapsing.isComposerExpandedDuringInquiry, "確認待ちが無ければ展開状態を持たない")

    collapsing.inquiries = [Self.permissionInquiry()]
    collapsing.syncRuntimeSnapshot()
    XCTAssertTrue(collapsing.hasActiveInquiry)
    XCTAssertFalse(collapsing.showsComposerInput, "空の下書きで到着したら入力欄を畳む")
    collapsing.setComposerExpandedDuringInquiry(true)
    XCTAssertTrue(collapsing.showsComposerInput, "予約入力を明示的に展開できる")
    collapsing.setComposerExpandedDuringInquiry(false)
    XCTAssertFalse(collapsing.showsComposerInput)

    collapsing.inquiries = []
    collapsing.syncRuntimeSnapshot()
    XCTAssertTrue(collapsing.showsComposerInput, "全解消で入力欄を戻す")
    XCTAssertFalse(collapsing.isComposerExpandedDuringInquiry)

    let drafting = Self.liveModel()
    drafting.composer.updateDraftFromUser("次の指示")
    drafting.inquiries = [Self.permissionInquiry()]
    drafting.syncRuntimeSnapshot()
    XCTAssertTrue(drafting.showsComposerInput, "下書き入力中の到着では展開を保つ")
    XCTAssertEqual(drafting.composer.draft, "次の指示")
  }

  /// 経過秒は 1 時間未満を `m:ss`、以上を `h:mm:ss` で表し、開始時刻より前の時刻は 0 に丸める。
  func testElapsedTimeFormat() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    XCTAssertEqual(HarnessElapsedTimeText.format(since: start, now: start), "0:00")
    XCTAssertEqual(
      HarnessElapsedTimeText.format(since: start, now: start.addingTimeInterval(14.9)), "0:14")
    XCTAssertEqual(
      HarnessElapsedTimeText.format(since: start, now: start.addingTimeInterval(3_725)), "1:02:05")
    XCTAssertEqual(
      HarnessElapsedTimeText.format(since: start, now: start.addingTimeInterval(-3)), "0:00")
  }

  /// セッション短縮名は親を「親」、子を無害化済み役割名、役割が無ければ ID とし、状態ピルは休止軸と独立に
  /// 状態軸だけで決まる（`.idle` はピルを持たない）。
  func testSessionPresentationShortNameAndStatePill() {
    let localization = LocalizationStore(language: .ja)
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s1", isRoot: true, role: "planner", localization: localization), "親")
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s2", isRoot: false, role: "reviewer", localization: localization), "reviewer")
    XCTAssertEqual(
      HarnessSessionPresentation.shortName(
        id: "s3", isRoot: false, role: nil, localization: localization), "s3")

    XCTAssertNil(HarnessSessionPresentation.statePill(for: .idle))
    let states: [HarnessSessionState] = [
      .connecting, .working, .waitingChild, .waitingParent, .permission, .waitingUser, .done,
      .failed, .cancelled,
    ]
    for state in states {
      let pill = HarnessSessionPresentation.statePill(for: state)
      XCTAssertNotNil(pill, "\(state) は状態ピルを持つ")
      XCTAssertEqual(pill?.label, HarnessSessionPresentation.stateLabelKey(state))
    }
    XCTAssertEqual(
      HarnessSessionPresentation.statePill(for: .done)?.foreground, Color.theme.textMuted,
      "完了は緑で塗らず控えめな文字色で示す")
  }

  private static func rootSession(state: HarnessSessionState) -> HarnessStreamSessionSummary {
    HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
      model: "claude-opus-4-6", state: state, isConnected: true)
  }

  private static func liveModel() -> HarnessStreamModel {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [rootSession(state: .working)])
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: true)
    return model
  }

  private static func permissionInquiry() -> HarnessInquiry {
    HarnessInquiry(
      id: "p1", sessionId: "s1",
      kind: .permission(
        HarnessPermissionInquiry(
          toolCallId: "tc1", title: "Run",
          options: [HarnessACPPermissionOption(optionId: "allow", name: "Allow", kind: .allowOnce)])
      ))
  }
}
