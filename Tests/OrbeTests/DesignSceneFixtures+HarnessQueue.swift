import Foundation

@testable import Orbe

extension HarnessQueuedInput {
  init(_ shown: String, isSendNowTarget: Bool = true, isRestored: Bool = false) {
    self.init(
      id: UUID(), shown: shown, isSendNowTarget: isSendNowTarget, isRestored: isRestored)
  }
}

extension DesignSceneFixtures {
  static let harnessQueueTexts = [
    "テストも書いてください", "README の手順も直してください", "/compact", "エラー文は日本語にしてください",
  ]

  static let harnessLongQueuedText =
    "ログイン画面と会員登録画面の入力チェックを同じ部品にまとめたうえで、既存のテストが通ることと、エラー文が画面幅に収まることを確認してください"

  static func harnessQueueModel(
    _ inputs: [HarnessQueuedInput],
    inquiries: [HarnessInquiry] = [],
    refusesSteering: Bool = false,
    hasRunningTurn: Bool = true,
    actions: HarnessStreamActions = .none
  ) -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [harnessLiveSession("s1", seq: 1, state: hasRunningTurn ? .working : .done)],
      entriesBySession: ["s1": harnessQueueConversationEntries],
      pendingBySession: hasRunningTurn ? ["s1": [harnessQueueRunningTool]] : [:],
      inquiries: inquiries,
      hasRunningTurn: hasRunningTurn,
      queuedHumanInputs: inputs,
      refusesSteering: refusesSteering,
      actions: actions)
  }

  static func harnessQueueHumanEntry(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  private static let harnessQueueConversationEntries: [HarnessEntry] = [
    harnessQueueHumanEntry("ログイン画面のバリデーションを直してください"),
    .message(text: "入力チェックを `LoginForm` にまとめます。まず既存のテストを実行します。"),
  ]

  private static let harnessQueueRunningTool = HarnessPendingEntry.tool(
    HarnessToolEntry(
      id: "t-queue", title: "swift test --filter LoginFormTests", kind: "execute",
      status: .inProgress, content: [], output: "Building for debugging..."))
}
