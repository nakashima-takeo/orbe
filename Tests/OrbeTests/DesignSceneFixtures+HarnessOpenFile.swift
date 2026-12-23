import Foundation

@testable import Orbe

/// ログからファイルを開く「開く ›」の撮影用フィクスチャ。
extension DesignSceneFixtures {
  /// 実在するファイル・実在しないファイル・コマンド実行・検索が混ざる会話。まとめ行と CLI 切替は展開済み。
  static func harnessOpenFileModel() -> HarnessStreamModel {
    let cwd = "/Users/demo/github/orbe"
    let existing: Set<String> = [
      "\(cwd)/Sources/Orbe/Features/Harness/StreamUI/HarnessWorkGroup.swift",
      "\(cwd)/docs/spec/agent/harness-stream.md",
      "\(cwd)/docs/design/design-system.md",
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), cwd: cwd,
      sessions: [harnessLiveSession("s1", seq: 1, state: .idle)],
      entriesBySession: ["s1": harnessOpenFileEntries(cwd: cwd)],
      previewNow: designOpenedAt, previewTurnStartedAt: harnessPreviewTurnStartedAt,
      fileReferenceStore: HarnessFileReferenceStore(fileExists: { existing.contains($0) }))
    model.configurePreviewInteraction(isLive: true, hasRunningTurn: false)
    for item in model.displayedItems {
      switch item.kind {
      case .workGroup(let group) where group.steps.count > 1: model.toggleLogExpanded(group.id)
      case .parentHandoff: model.toggleLogExpanded(item.id)
      default: break
      }
    }
    return model
  }

  static func harnessReadTool(_ id: String, title: String, output: String = "") -> HarnessEntry {
    .tool(
      HarnessToolEntry(
        id: id, title: title, kind: "read", status: .completed, content: [], output: output))
  }

  static func harnessOpenFileHandoff(changedFiles: [HarnessHandoffChangedFile]) -> HarnessEntry {
    .parentHandoff(
      HarnessParentHandoffEntry(
        fromKind: .claude, fromModel: "claude-opus-4-7", toKind: .codex, toModel: "gpt-5.4",
        recentTurnCount: 6, changedFiles: changedFiles, totalChangedFileCount: changedFiles.count,
        resumableChildren: [], totalResumableChildCount: 0))
  }

  private static func harnessOpenFileEntries(cwd: String) -> [HarnessEntry] {
    [
      harnessOpenFileHuman("まとめ行の仕様と実装を確認してください。"),
      harnessReadTool(
        "r1",
        title: "Read Sources/Orbe/Features/Harness/StreamUI/HarnessWorkGroup.swift (120 - 160)",
        output: "struct HarnessWorkGroup { … }"),
      harnessReadTool("r2", title: "Read \(cwd)/docs/spec/agent/harness-stream.md"),
      harnessReadTool("r3", title: "Read docs/spec/agent/removed.md", output: "…"),
      .tool(
        HarnessToolEntry(
          id: "x1", title: "swift build", kind: "execute", status: .completed, content: [],
          output: "Build complete!")),
      .tool(
        HarnessToolEntry(
          id: "g1", title: "usesSingleStepDirectBody", kind: "search", status: .completed,
          content: [], output: "3 件")),
      .message(text: "仕様と実装は一致しています。"),
      harnessOpenFileHuman("デザインの規約も確認してください。"),
      harnessReadTool("r4", title: "Read docs/design/design-system.md", output: "# デザインシステム"),
      .message(text: "規約どおりです。"),
      harnessOpenFileHuman("仕様書をもう一度読んでください。"),
      harnessReadTool("r5", title: "Read docs/spec/agent/harness-stream.md (from line 55)"),
      .message(text: "55 行目以降を確認しました。"),
      harnessOpenFileHandoff(changedFiles: [
        HarnessHandoffChangedFile(
          path: "Sources/Orbe/Features/Harness/StreamUI/HarnessWorkGroupRowView.swift",
          addedLines: 112, removedLines: 4),
        HarnessHandoffChangedFile(
          path: "docs/spec/agent/harness-stream.md", addedLines: 9, removedLines: 3),
      ]),
    ]
  }

  private static func harnessOpenFileHuman(_ text: String) -> HarnessEntry {
    .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
  }
}
