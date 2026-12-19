import Foundation

@testable import Orbe

/// 自動引き継ぎ・全候補枯渇の表示（境界線の契機と理由・同一 CLI の切替注記・枯渇ログ・回復待ちと停止のバナー）。
extension DesignSceneFixtures {
  enum HarnessAutoFallbackScene {
    /// 親が回復待ち（上端に回復待ちバナー、末尾に待機中の枯渇ログ）。
    case rootWaiting
    /// 子 `s2` が回復待ちで、親は待機していない。
    case childWaiting
    /// 親が全候補枯渇で即停止した直後（停止バナーと停止ログ）。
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

  /// 即停止は回復を待てる候補が無いときだけ起きるため、最短回復時刻を持たない。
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

  /// 場面の末尾に置く枯渇ログと、それを記録したセッション。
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

  /// 親 `s1` が `claude` の上限で `codex` へ自動引き継ぎし、子 `s2`（implementer）も役割の第 2 候補へ移った会話。
  static func harnessAutoFallbackStreamModel(_ scene: HarnessAutoFallbackScene)
    -> HarnessStreamModel
  {
    let waitSnapshot = HarnessRecoveryWaitSnapshot(
      earliestRecoveryAt: designOpenedAt.addingTimeInterval(42 * 60), isDelivered: true)
    let rootWaiting = scene == .rootWaiting
    let childWaiting = scene == .childWaiting
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .codex, parentId: nil, role: nil, roleSource: nil,
        model: "gpt-5.4", state: rootWaiting ? .waitingRecovery : .idle, isConnected: true,
        recoveryWait: rootWaiting ? waitSnapshot : nil),
      HarnessStreamSessionSummary(
        id: "s2", seq: 2, kind: .codex, parentId: "s1", role: "implementer", roleSource: .user,
        model: "gpt-5.4", state: childWaiting ? .waitingRecovery : .idle, isConnected: true,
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
