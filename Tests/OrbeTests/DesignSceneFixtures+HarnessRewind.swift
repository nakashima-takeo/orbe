import Foundation

@testable import Orbe

extension DesignSceneFixtures {
  struct HarnessRewindTurn {
    var kind = HarnessAgentKind.claude
    let prompt: String
    var reads = 0
    var edits = 0
    var runs = 0
    var added = 0
    var removed = 0
    let answer: String
    let durationMs: Int
  }

  static let harnessRewindModels: [HarnessAgentKind: String] = [
    .claude: "opus-5-6", .codex: "gpt-6.3-astra",
  ]

  static let harnessRewindTurns = [
    HarnessRewindTurn(
      prompt: "設定画面に、通知音の音量を変えるスライダーを追加して", reads: 4, edits: 3, runs: 2,
      added: 86, removed: 4,
      answer: "設定画面の「通知」に音量スライダーを追加しました。動かしている間は、今の音量で確認音を鳴らします。",
      durationMs: 72_000),
    HarnessRewindTurn(
      prompt: "既定値は 60% にして。0 は消音として扱う", edits: 2, runs: 1, added: 12, removed: 3,
      answer: "既定値を 60% に変え、0 のときは再生処理そのものを呼ばないようにしました。", durationMs: 24_600),
    HarnessRewindTurn(
      prompt: "/review 音量まわりの差分だけ", reads: 5,
      answer: """
        指摘は 2 件です。

        1. スライダーを動かすたびに設定を保存しています。離したときの 1 回で足ります。
        2. `VolumeStore` の読み込みに失敗すると、音量が 0 になります。
        """, durationMs: 38_100),
    HarnessRewindTurn(
      prompt: """
        2 件とも直して。あわせて次の点もお願い。
        ・キーボードの左右キーでは 5% ずつ動かす
        ・VoiceOver で「音量 60 パーセント」と読み上げる
        ・スライダーの右に今の値を数字で出す
        """, reads: 3, edits: 6, runs: 2, added: 74, removed: 21,
      answer: "すべて対応しました。設定の保存は、スライダーを離したときの 1 回だけになります。", durationMs: 123_000),
    HarnessRewindTurn(
      kind: .codex, prompt: "別の視点で、テストの抜けがないか見て", reads: 3, runs: 1,
      answer: """
        抜けは 2 点あります。

        1. 消音から音量を上げたときに、確認音が鳴ることを確かめていません。
        2. 保存した値が範囲外だったときの扱いを確かめていません。
        """, durationMs: 41_900),
    HarnessRewindTurn(
      kind: .codex, prompt: "2 点目だけテストを足して", reads: 4, edits: 8, runs: 2,
      added: 212, removed: 97,
      answer: "範囲外の値のテストを追加しました。あわせて `VolumeStore` を読み込み用と保存用の 2 つに分け、"
        + "呼び出し側もすべて新しい形に書き換えています。", durationMs: 200_000),
  ]

  static func harnessRewindEntries(
    _ turns: [HarnessRewindTurn] = harnessRewindTurns,
    models: [HarnessAgentKind: String] = harnessRewindModels, turnsWithoutPosition: Int = 0
  ) -> [HarnessEntry] {
    var entries: [HarnessEntry] = []
    var previous: HarnessRewindTurn?
    for (index, turn) in turns.enumerated() {
      if let previous, previous.kind != turn.kind {
        entries.append(
          .parentHandoff(
            HarnessParentHandoffEntry(
              fromKind: previous.kind, fromModel: models[previous.kind], toKind: turn.kind,
              toModel: models[turn.kind], recentTurnCount: index, changedFiles: [],
              totalChangedFileCount: 0, resumableChildren: [], totalResumableChildCount: 0)))
      }
      entries += harnessRewindEntries(of: turn, model: models[turn.kind], at: index)
      if index >= turnsWithoutPosition {
        entries.append(
          .contextPosition(
            HarnessContextPosition(
              kind: turn.kind, sessionId: "saved-\(turn.kind.rawValue)", id: "after:\(index)")))
      }
      previous = turn
    }
    return entries
  }

  private static func harnessRewindEntries(
    of turn: HarnessRewindTurn, model: String?, at index: Int
  ) -> [HarnessEntry] {
    let isSkill = turn.prompt.hasPrefix("/")
    let summary =
      isSkill ? turn.prompt.split(separator: " ").first.map(String.init) ?? "" : turn.prompt
    let tools =
      (0..<turn.reads).map { harnessRewindTool("read", index: index, ordinal: $0) }
      + (0..<turn.edits).map { ordinal in
        harnessRewindTool(
          "edit", index: index, ordinal: ordinal,
          content: ordinal == 0
            ? [
              .diff(
                path: "Sources/VolumeStore.swift",
                oldText: harnessRewindLines(turn.removed, prefix: "old"),
                newText: harnessRewindLines(turn.added, prefix: "new"))
            ] : [])
      }
      + (0..<turn.runs).map { harnessRewindTool("execute", index: index, ordinal: $0) }
    return [
      .delivered(items: [
        HarnessDeliveredItem(
          kind: isSkill ? .skill : .human, summary: summary, shown: turn.prompt)
      ])
    ] + tools.map { .tool($0) } + [
      .message(text: turn.answer),
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(
            kind: turn.kind, model: model, effort: "high", durationMs: turn.durationMs))),
    ]
  }

  private static func harnessRewindLines(_ count: Int, prefix: String) -> String {
    (0..<count).map { "\(prefix) \($0)\n" }.joined()
  }

  private static func harnessRewindTool(
    _ kind: String, index: Int, ordinal: Int, content: [HarnessACPToolContent] = []
  ) -> HarnessToolEntry {
    HarnessToolEntry(
      id: "t\(index)-\(kind)-\(ordinal)", title: "VolumeStore.swift", kind: kind,
      status: .completed, content: content, output: "")
  }

  enum HarnessRewindStage {
    case idle
    case selecting(position: Int, hasFailed: Bool = false)
    case submitting(position: Int)
  }

  static func harnessRewindModel(
    _ stage: HarnessRewindStage, turnsWithoutPosition: Int = 0
  ) -> HarnessStreamModel {
    let entries = harnessRewindEntries(turnsWithoutPosition: turnsWithoutPosition)
    let session = HarnessStreamSessionSummary(
      id: "s1", seq: 1, kind: .codex, parentId: nil, agent: nil, agentSource: nil,
      model: "gpt-6.3-astra", effort: "high", state: .idle)
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: "/Users/demo/notes-app", sessions: [session],
      entriesBySession: ["s1": entries], previewNow: designOpenedAt,
      contextUsageBySession: [
        "s1": HarnessContextUsage(usedTokens: 64_000, contextWindowSize: 200_000, cost: nil)
      ],
      usageStore: harnessPreviewUsageStore(pools: harnessRewindQuotaPools()),
      workingLocation: HarnessWorkingLocation.make(
        cwd: "/Users/demo/notes-app", worktreeRoot: "/Users/demo/notes-app",
        branch: "feat/volume", home: "/Users/demo"),
      rewind: harnessPreviewRewind(stage, entries: entries))
    model.configurePreviewInteraction(isLive: true)
    return model
  }

  private static func harnessPreviewRewind(
    _ stage: HarnessRewindStage, entries: [HarnessEntry]
  ) -> HarnessStreamModel.PreviewRewind? {
    let history = HarnessSessionHistory(
      id: "s1", seq: 1, parentId: nil, kind: .codex, model: "gpt-6.3-astra", agentIdentity: nil,
      canSpawnChild: true, isResumable: true, entries: entries)
    let source = HarnessRewindSource(histories: [history])
    switch stage {
    case .idle:
      return nil
    case .selecting(let position, let hasFailed):
      guard var selection = HarnessRewindSelection.at(position: position, in: source) else {
        return nil
      }
      selection.failure = hasFailed ? .notConnected : nil
      return .selecting(selection)
    case .submitting(let position):
      return HarnessRewindSelection.at(position: position, in: source).map {
        .submitting(
          HarnessRewindSubmission(
            entryIndex: $0.point.entryIndex, text: $0.point.text, settings: $0.settings))
      }
    }
  }

  private static func harnessRewindQuotaPools() -> [HarnessAgentKind: [HarnessQuotaPool]] {
    let hour: TimeInterval = 3_600
    let fiveHour = quotaWindow(18, resetIn: 3 * hour)
    let weekly = quotaWindow(36, resetIn: 96 * hour)
    return [
      .claude: [
        HarnessQuotaPool(
          id: HarnessQuotaPool.claudeBasePoolId, label: nil, fiveHour: fiveHour, weekly: weekly)
      ],
      .codex: [HarnessQuotaPool(id: "codex", label: nil, fiveHour: fiveHour, weekly: weekly)],
    ]
  }
}
