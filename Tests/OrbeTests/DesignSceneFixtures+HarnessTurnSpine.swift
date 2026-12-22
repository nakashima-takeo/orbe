import Foundation

@testable import Orbe

/// 発言ジャンプバー（親ハンドオフ境界・作業ステップ・diff・失敗ターン・長大会話）の撮影用フィクスチャ。
extension DesignSceneFixtures {
  /// 6 ターンの会話。3 ターン目が失敗終了し、続いて Claude から Codex へ親を切り替える。
  static func harnessTurnSpineModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, kind: .codex, model: "gpt-5.4-codex", state: .idle)
      ],
      entriesBySession: ["s1": harnessTurnSpineEntries()],
      hasRunningTurn: false)
  }

  /// 60 ターンの長大会話（30 ターン目で親を切り替える）。
  static func harnessTurnSpineLongModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, kind: .codex, model: "gpt-5.4-codex", state: .idle)
      ],
      entriesBySession: ["s1": harnessLongConversationEntries()],
      hasRunningTurn: false)
  }

  /// 同じ長大会話の最終ターンを稼働中にした、キーボード移動の確認用モデル。
  static func harnessKeyboardScrollModel() -> HarnessStreamModel {
    harnessLiveStageModel(
      sessions: [
        harnessLiveSession("s1", seq: 1, kind: .codex, model: "gpt-5.4-codex", state: .working)
      ],
      entriesBySession: ["s1": harnessLongConversationEntries()],
      hasRunningTurn: true)
  }

  private static func harnessLongConversationEntries() -> [HarnessEntry] {
    var entries: [HarnessEntry] = []
    for turn in 0..<60 {
      if turn == 30 {
        entries.append(spineHandoff(from: .claude, to: .codex, toModel: "gpt-5.4-codex"))
      }
      entries.append(spineHuman("ターン \(turn + 1): 発言ジャンプバーの長大会話での振る舞いを確認してください。"))
      for step in 0..<(turn % 5) {
        entries.append(
          .tool(
            HarnessToolEntry(
              id: "long-\(turn)-\(step)", title: "HarnessTurnSpineLayout.swift", kind: "read",
              status: .completed, content: [], output: "struct HarnessTurnSpineLayout { … }")))
      }
      entries.append(.message(text: "ターン \(turn + 1) の確認結果です。区間は高さ内に収まっています。"))
      entries.append(
        spineCompleted(
          kind: turn < 30 ? .claude : .codex,
          model: turn < 30 ? "claude-opus-4-6" : "gpt-5.4-codex", durationMs: 3_000 + turn * 270))
    }
    return entries
  }

  private static func harnessTurnSpineEntries() -> [HarnessEntry] {
    [
      spineHuman("u3b の発言ジャンプバーの実装計画を読み、影響範囲を確認してください。"),
      .thought(text: "確定履歴の 1 パス走査でターンメタを集め、表示列と結合する。"),
      spineRead("p-1", "plan-u3b.md"),
      spineRead("p-2", "HarnessStreamEntryMapper.swift"),
      .message(text: "影響範囲は StreamUI の写像・スクロール追跡・オーバーレイ描画層とデザイントークンです。"),
      spineCompleted(kind: .claude, model: "claude-opus-4-6", durationMs: 18_400),
      spineHuman("HarnessTurnSpineLayout の比例圧縮とスライディングウィンドウを実装してください。"),
      .tool(
        HarnessToolEntry(
          id: "e-1", title: "HarnessTurnSpineTypes.swift", kind: "edit", status: .completed,
          content: [
            .diff(
              path: "Sources/Orbe/Features/Harness/StreamUI/HarnessTurnSpineTypes.swift",
              oldText: "struct HarnessTurnSpineLayout {\n}\n",
              newText:
                "struct HarnessTurnSpineLayout {\n  let slots: [Slot]\n  let totalHeight: CGFloat\n}\n"
            )
          ], output: "")),
      .tool(
        HarnessToolEntry(
          id: "b-1", title: "swift build --build-tests", kind: "execute", status: .completed,
          content: [], output: "Build complete!")),
      .message(text: "自然配置・比例圧縮・ヒステリシス付きウィンドウの 3 段で高さ内へ収めました。"),
      spineCompleted(kind: .claude, model: "claude-opus-4-6", durationMs: 64_200),
      spineHuman("テストを全件実行してください。"),
      .tool(
        HarnessToolEntry(
          id: "b-2", title: "swift test --filter HarnessTurnSpineTests", kind: "execute",
          status: .failed, content: [], output: "error: XCTAssertEqual failed")),
      .outcome(.failed(reason: "ACP プロセスが応答しませんでした", waits: [])),
      spineHandoff(from: .claude, to: .codex, toModel: "gpt-5.4-codex"),
      spineHuman("別 CLI の視点で差分をレビューし、懸念点を 3 つまで挙げてください。"),
      spineRead("r-1", "HarnessTurnSpineOverlayView.swift"),
      spineRead("r-2", "HarnessTurnSpineModel.swift"),
      spineRead("r-3", "HarnessStreamModel+Scroll.swift"),
      .message(
        text: """
          レビュー結果です。
          1. ホバーとタップが同じヒット写像を共有しており、ギャップ上の空振りはありません。
          2. 着地ハイライトの保持時間がスクロール時間を上回るため、遅延マウントでも点灯を確認できます。
          3. 長大会話のウィンドウはクリック直後に動かず、対象がポインタ下から逃げません。
          """),
      spineCompleted(kind: .codex, model: "gpt-5.4-codex", durationMs: 41_900),
      spineHuman("指摘の 2 点目は妥当ですか。"),
      .message(text: "妥当です。保持 0.25 秒はスクロール 0.18 秒より長く設定しています。"),
      spineCompleted(kind: .codex, model: "gpt-5.4-codex", durationMs: 4_100),
      spineHuman("Dark / Light の撮影結果を確認してください。"),
      .message(text: "両外観で見切れ・被り・コントラスト不良がないことを確認しました。"),
      spineCompleted(kind: .codex, model: "gpt-5.4-codex", durationMs: 9_600),
    ]
  }

  private static func spineHuman(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }

  private static func spineRead(_ id: String, _ title: String) -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: id, title: title, kind: "read", status: .completed, content: [], output: "…"))
  }

  private static func spineCompleted(
    kind: HarnessAgentKind, model: String, durationMs: Int
  ) -> HarnessEntry {
    .outcome(
      .completed(
        waits: [], reportedTo: nil, held: false,
        meta: HarnessTurnMeta(kind: kind, model: model, durationMs: durationMs)))
  }

  private static func spineHandoff(
    from: HarnessAgentKind, to: HarnessAgentKind, toModel: String
  ) -> HarnessEntry {
    .parentHandoff(
      HarnessParentHandoffEntry(
        fromKind: from, fromModel: "claude-opus-4-6", toKind: to, toModel: toModel,
        recentTurnCount: 3, changedFiles: [], totalChangedFileCount: 0, resumableChildren: [],
        totalResumableChildCount: 0))
  }
}
