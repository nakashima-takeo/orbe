import Foundation

@testable import Orbe

extension DesignSceneFixtures {
  enum HarnessAutoFallbackScene {
    case rootWaiting
    case childWaiting
    case rootStopped
  }

  private static func autoFallbackMillis(after minutes: Int) -> Int64 {
    HarnessConversationPersistence.millis(
      designOpenedAt.addingTimeInterval(TimeInterval(minutes * 60)))
  }

  static let harnessAutoFallbackExhaustedDetail = HarnessFallbackExhaustedDetail(
    earliestRecoveryAtMs: autoFallbackMillis(after: 42),
    candidates: [
      .init(
        kind: .claude, model: "claude-opus-4-7",
        reason: .quotaExhausted(poolLabel: "5h", resetAtMs: autoFallbackMillis(after: 42))),
      .init(
        kind: .codex, model: "gpt-5.4",
        reason: .quotaExhausted(poolLabel: "5h", resetAtMs: autoFallbackMillis(after: 72))),
      .init(kind: .agy, model: "gemini-4-neon", reason: .poolReserved),
    ])

  static let harnessAutoFallbackStoppedDetail = HarnessFallbackExhaustedDetail(
    earliestRecoveryAtMs: nil,
    candidates: [
      .init(kind: .claude, model: "claude-opus-4-7", reason: .poolReserved),
      .init(kind: .codex, model: "gpt-5.4", reason: .poolReserved),
      .init(kind: .agy, model: "gemini-4-neon", reason: .adapterUnavailable),
    ])

  private static func autoFallbackHandoff(
    recentTurnCount: Int, candidateRank: Int?, withChildren: Bool
  ) -> HarnessParentHandoffEntry {
    HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: "claude-opus-4-7", toKind: .codex, toModel: "gpt-5.4",
      recentTurnCount: recentTurnCount,
      changedFiles: [
        HarnessHandoffChangedFile(
          path: "Sources/Orbe/Features/Harness/HarnessFallbackResolver.swift", addedLines: 84,
          removedLines: 6)
      ],
      totalChangedFileCount: 1,
      resumableChildren: withChildren
        ? [
          HarnessHandoffResumableChild(
            id: "s2", role: "implementer", kind: .codex, model: "gpt-5.4"),
          HarnessHandoffResumableChild(id: "s3", role: nil, kind: .codex, model: "gpt-5.4"),
        ] : [],
      totalResumableChildCount: withChildren ? 2 : 0
    )
    .withReason(
      trigger: .quotaExhausted,
      meta: HarnessHandoffReasonMeta(
        poolLabel: "5h", thresholdPercent: nil, resetAtMs: autoFallbackMillis(after: 42),
        recoveredFromWait: false, candidateRank: candidateRank))
  }

  private static func autoFallbackExhaustedLog(
    _ scene: HarnessAutoFallbackScene
  ) -> (sessionId: String, entry: HarnessEntry) {
    switch scene {
    case .rootWaiting:
      (
        "s1",
        .fallbackExhausted(
          .init(mode: .waitingRecovery, detail: harnessAutoFallbackExhaustedDetail))
      )
    case .childWaiting:
      (
        "s2",
        .fallbackExhausted(
          .init(mode: .waitingRecovery, detail: harnessAutoFallbackExhaustedDetail))
      )
    case .rootStopped:
      ("s1", .fallbackExhausted(.init(mode: .stopped, detail: harnessAutoFallbackStoppedDetail)))
    }
  }

  static func harnessAutoFallbackStreamModel(_ scene: HarnessAutoFallbackScene)
    -> HarnessStreamModel
  {
    let waitSnapshot = HarnessRecoveryWaitSnapshot(
      earliestRecoveryAt: designOpenedAt.addingTimeInterval(42 * 60))
    let rootWaiting = scene == .rootWaiting
    let childWaiting = scene == .childWaiting
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .codex, parentId: nil, role: nil, roleSource: nil,
        model: "gpt-5.4", state: rootWaiting ? .waitingRecovery : .idle,
        recoveryWait: rootWaiting ? waitSnapshot : nil),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "implementer", roleSource: .user,
        model: "gpt-5.4", state: childWaiting ? .waitingRecovery : .idle,
        recoveryWait: childWaiting ? waitSnapshot : nil),
    ]
    var entries: [String: [HarnessEntry]] = [
      "s1": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "フォールバック解決の実装と単体テストを並列で進めて",
            shown: "フォールバック解決の実装と単体テストを並列で進めて")
        ]),
        .model(
          .init(
            result: .switched, requested: "claude-opus-4-7", current: "claude-opus-4-7",
            options: [], error: nil, trigger: .thresholdReached)),
        .parentHandoff(
          autoFallbackHandoff(recentTurnCount: 2, candidateRank: nil, withChildren: true)),
        .message(text: "gpt-5.4 (codex) へ引き継ぎました。implementer と s3 の完了を待って統合テストを回します。"),
      ],
      "s2": [
        .delivered(items: [
          HarnessDeliveredItem(
            kind: .human, summary: "HarnessFallbackResolver と単体テストを実装してください。",
            shown: "HarnessFallbackResolver と単体テストを実装してください。")
        ]),
        .parentHandoff(
          autoFallbackHandoff(recentTurnCount: 0, candidateRank: 2, withChildren: false)),
        .message(text: "変更済みの 1 ファイルを引き継ぎ、テスト実行から続けます。"),
      ],
    ]
    let exhausted = autoFallbackExhaustedLog(scene)
    entries[exhausted.sessionId, default: []].append(exhausted.entry)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/github/orbe", sessions: sessions,
      entriesBySession: entries, previewNow: designOpenedAt,
      previewTurnStartedAt: harnessPreviewTurnStartedAt,
      rootExhaustedStop: scene == .rootStopped ? harnessAutoFallbackStoppedDetail : nil)
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: false, approvalPolicy: .auto)
    return model
  }
}
