import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

extension DesignFlowSnapshotTests {
  func testHarnessNextTurnModelFlow() throws {
    let codex = HarnessModelTargetSelection(kind: .codex, model: .explicit("gpt-6.3-astra"))
    let sonnet = HarnessModelTargetSelection(kind: .claude, model: .explicit("sonnet"))
    let longName = HarnessModelTargetSelection(
      kind: .claude, model: .explicit("claude-sonnet-4-5-20250929-long-context"))
    for (name, size) in [
      ("harness_next_turn_model_flow", NSSize(width: 920, height: 680)),
      ("harness_next_turn_model_narrow", NSSize(width: 470, height: 680)),
    ] {
      let scene = try HarnessEffortScene()
      var palette: HarnessModelPaletteModel?
      var anchor: HarnessPopoverShotAnchor?
      func open(_ selection: HarnessModelTargetSelection? = nil) {
        scene.state = HarnessModelTargetState(
          currentKind: .claude, currentModel: "opus", nextTurnSelection: selection,
          modelSwitchBlocker: nil, cliSelectionBlocker: nil)
        palette = scene.makePalette()
        anchor = HarnessPopoverShotAnchor(stream: scene.stream, kind: .model)
      }
      func show(_ stage: NextTurnStage, _ selection: HarnessModelTargetSelection? = nil) {
        palette = nil
        anchor = nil
        scene.stream.activePopoverKind = nil
        scene.stream.popoverAnchorHost.stopTracking()
        self.report(stage, selection: selection, in: scene)
      }
      try flow(
        name, size: size,
        render: { nextTurnModelStage(scene.stream, anchor: anchor, palette: palette) },
        until: { anchor?.isShown ?? true }, appearances: [true, false],
        steps: [
          ("running", { show(.running) }),
          ("open", { open() }),
          ("move_codex", { palette?.move(4) }),
          ("picked_codex", { show(.running, codex) }),
          ("queued", { show(.queued, codex) }),
          ("reopen", { open(codex) }),
          ("switching", { show(.switching, codex) }),
          ("applied", { show(.applied, codex) }),
          ("failed", { show(.failed, codex) }),
          ("picked_same_cli", { show(.queued, sonnet) }),
          ("applied_same_cli", { show(.applied, sonnet) }),
          ("long_name", { show(.running, longName) }),
          ("failed_same_cli", { show(.failed, sonnet) }),
          ("handing_off", { show(.handingOff, codex) }),
          ("handoff_failed", { show(.handoffFailed, codex) }),
        ])
    }
  }

  private enum NextTurnStage {
    case running
    case queued
    case switching
    case applied
    case failed
    case handingOff
    case handoffFailed
  }

  private func report(
    _ stage: NextTurnStage, selection: HarnessModelTargetSelection?, in scene: HarnessEffortScene
  ) {
    let next = "テストも追加してください"
    let isApplied = stage == .applied
    let hasFailed = stage == .failed || stage == .handoffFailed
    let kind = isApplied ? selection?.kind ?? .claude : .claude
    let model = isApplied ? selection?.modelId ?? "opus" : "opus"
    let effort = isApplied ? (kind == .codex ? "ultra" : "medium") : "high"
    scene.report(
      kind: kind, model: model, effort: effort,
      hasRunningTurn: !hasFailed,
      isModelSwitching: stage == .switching, state: stage == .switching ? .connecting : nil)
    guard var source = scene.stream.previewSource else { return }
    source.entriesBySession["s1"] = entries(
      at: stage, next: next, kind: kind, model: model, selection: selection)
    source.nextTurnModel = isApplied ? nil : selection.map { HarnessNextTurnModel(selection: $0) }
    switch stage {
    case .switching:
      source.nextTurnModel?.phase = .applying
      source.refusesSteering = true
    case .handingOff:
      source.nextTurnModel?.phase = .applying
      source.refusesSteering = true
      source.isRootTurnRunning = true
    case .failed, .handoffFailed:
      source.nextTurnModel?.phase = .failed(
        .init(
          changesCLI: selection?.kind == .codex, returnsInput: true,
          stopsTurn: stage == .handoffFailed))
    case .running, .queued, .applied: break
    }
    source.queuedHumanInputs =
      switch stage {
      case .queued, .switching: [HarnessQueuedInput(next)]
      case .handingOff:
        [HarnessQueuedInput(next), HarnessQueuedInput("最後に変更点をまとめてください")]
      case .running, .applied, .failed, .handoffFailed: []
      }
    scene.stream.previewSource = source
    scene.stream.composer.replaceDraftProgrammatically(
      hasFailed ? next : "", discardUndo: true)
    scene.stream.reloadAll()
  }

  private func entries(
    at stage: NextTurnStage, next: String, kind: HarnessAgentKind, model: String,
    selection: HarnessModelTargetSelection?
  ) -> [HarnessEntry] {
    func human(_ text: String) -> HarnessEntry {
      .delivered(items: [HarnessDeliveredItem(kind: .human, summary: text, shown: text)])
    }
    func completed(_ durationMs: Int) -> HarnessEntry {
      .outcome(
        .completed(
          waits: [], reportedTo: nil, held: false,
          meta: HarnessTurnMeta(
            kind: .claude, model: "opus", effort: "high", durationMs: durationMs)))
    }
    var entries: [HarnessEntry] = [
      human("復元の競合を直してください"),
      .message(text: "スクロール位置の保存を 1 か所にまとめ、復元との競合を解消しました。"),
      completed(48_300),
      human("同じ競合がほかの画面にもないか調べてください"),
    ]
    if stage == .handingOff || stage == .handoffFailed {
      entries += [
        .message(text: "設定画面に同じ競合が 1 件あります。同じ方法で直します。")
      ]
      entries += toolsOfStoppedTurn()
    }
    if stage == .switching || stage == .applied || stage == .failed {
      entries += [.message(text: "設定画面に同じ競合が 1 件あり、同じ方法で直しました。"), completed(188_000)]
    }
    if stage == .applied {
      entries += [
        kind == .claude
          ? .model(
            HarnessModelEntry(
              result: .switched, requested: model, current: model, options: [], error: nil))
          : .parentHandoff(
            HarnessParentHandoffEntry(
              fromKind: .claude, fromModel: "opus", toKind: kind, toModel: model,
              recentTurnCount: 2, changedFiles: [], totalChangedFileCount: 0,
              resumableChildren: [], totalResumableChildCount: 0)),
        human(next),
      ]
    }
    if stage == .failed || stage == .handoffFailed {
      entries.append(
        .model(
          HarnessModelEntry(
            result: .failed, requested: selection?.modelId, current: "opus", options: [],
            error: selection?.kind == .codex
              ? HarnessACPError.spawnFailed(executable: "codex-acp", errno: EACCES)
                .errorDescription
              : HarnessMessages.modelNotInOptions("sonnet"))))
    }
    if stage == .handoffFailed {
      entries.append(.outcome(.cancelled(cause: .modelSwitchFailed)))
    }
    return entries
  }

  private func toolsOfStoppedTurn() -> [HarnessEntry] {
    let transcript = HarnessTranscript()
    func run(_ title: String, endingAs status: HarnessACPToolStatus, _ output: String) {
      for (status, content) in [(.inProgress, nil), (status, [.text(output)])]
        as [(HarnessACPToolStatus, [HarnessACPToolContent]?)]
      {
        transcript.apply(
          .toolCallUpdate(
            HarnessACPToolCallInfo(
              toolCallId: title, title: title, name: nil, kind: "execute", status: status,
              content: content, rawInput: nil, rawOutput: nil, meta: nil)),
          kind: .claude, excludedTools: [], isStoppedByHandoff: status == .failed)
      }
    }
    run(
      "grep -rn restoreScroll Sources", endingAs: .completed,
      "Sources/SettingsView.swift:42: restoreScroll()")
    run(
      "swift test --filter SettingsTests", endingAs: .failed,
      "Command was terminated by signal or canceled.")
    return transcript.committed
  }

  @ViewBuilder
  private func nextTurnModelStage(
    _ stream: HarnessStreamModel, anchor: HarnessPopoverShotAnchor?,
    palette: HarnessModelPaletteModel?
  ) -> some View {
    if let anchor, let palette {
      HarnessPopoverShotStage(stream: stream, anchor: anchor) {
        HarnessModelPopoverCard(model: palette, maxHeight: $0)
      }
    } else {
      HarnessTabScreenView(model: stream)
        .environment(\.chromeTranslucency, ChromeTranslucency())
        .environment(\.localization, LocalizationStore(language: .ja))
        .environment(\.chromeFontResolver, ChromeFontResolver())
    }
  }
}
