import Foundation

@testable import Orbe

/// Stash のツールバー・ポップオーバーの撮影用フィクスチャ。
extension DesignSceneFixtures {
  static let harnessSampleStashItems = harnessStashItems([
    "/code-review 直近の差分だけを対象にしてください。",
    "Light テーマのコントラストを確認してください。\n・発話カードの枠\n・確認カードのボタン文字",
    "レビュー指摘の 2 点目を反映し、境界ケース（空文字・IME 変換中・過去ログ閲覧中）の回帰テストを追加してください。",
  ])

  /// 4 行以上の本文・折り返せない長い 1 語・名前だけのスキルを含み、一覧が内部スクロールする件数。
  static let harnessCrowdedStashItems = harnessStashItems(
    [
      "docs/spec/agent/harness-stream.md の Stash 節を次の観点で見直してください。\n1. 保存の時機\n2. 送信の行き先\n3. 確認待ちの扱い\n4. 終了時の確認",
      "https://example.com/" + String(repeating: "harness-stash-visual-check/", count: 5),
      "/code-review",
    ] + (1...6).map { "積んである確認事項 \($0) 件目を片付けてください。" })

  private static func harnessStashItems(_ texts: [String]) -> [HarnessStashItem] {
    texts.enumerated().map { HarnessStashItem(seq: texts.count - $0.offset, text: $0.element) }
  }

  /// 入力欄に送信前の文があり、Stash に項目が残っている会話。
  static func harnessStashComposingModel(hasRunningTurn: Bool = false) -> HarnessStreamModel {
    let model = harnessUsageStreamModel(
      hasRunningTurn: hasRunningTurn, stashItems: harnessSampleStashItems)
    model.composer.updateDraftFromUser("この文を後で送るために控えておきます。")
    return model
  }

  /// 確認待ちの間に Stash から予約へ送った会話。確認カードの下に予約の行だけが並ぶ。
  static func harnessStashQueuedDuringInquiryModel() -> HarnessStreamModel {
    let model = harnessLiveStageModel(
      sessions: [harnessLiveSession("s1", seq: 1, state: .working)],
      inquiries: [harnessSamplePermissionInquiry()],
      hasRunningTurn: true, queuedHumanInputs: harnessSampleQueuedInputs)
    model.stash.load(harnessSampleStashItems)
    return model
  }
}
