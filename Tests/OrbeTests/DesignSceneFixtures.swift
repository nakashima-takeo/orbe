import SwiftUI

@testable import Orbe

@MainActor
enum DesignSceneFixtures {

  static func workspaceModel() -> PaletteModel {
    let model = PaletteModel()
    model.fieldVisible = true
    model.query = "orb"
    model.scrimStrength = .normal
    model.hint = "↵ 切替/作成   → 詳細   esc 閉じる"
    func row(
      _ name: String, _ rollup: [(state: String, count: Int)], _ path: String
    ) -> PaletteModel.RowItem {
      PaletteModel.RowItem(
        label: name,
        customContent: AnyView(WorkspaceSwitcherRow(name: name, rollup: rollup, path: path)))
    }
    model.rows = [
      row("orbe-core", [("working", 3), ("waiting", 1), ("done", 5)], "~/dev/orbe"),
      row("ghostty-fork", [("working", 1), ("idle", 1)], "~/dev/ghostty"),
      row("api-gateway", [("working", 2), ("done", 3)], "~/work/api-gw"),
      row("notes", [("idle", 1)], "~/notes"),
      row("api-docs", [("waiting", 1), ("done", 2)], "~/work/api-docs"),
      .init(label: "＋ 新規ワークスペース — パスから作成", createStyle: true),
    ]
    model.selected = 0
    return model
  }

  static func worktreePaletteModel() -> WorktreePaletteModel {
    worktreePaletteModel(from: .designSample)
  }

  static func worktreePaletteBranchModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.selectCategory(.branches)
    if let index = model.items.firstIndex(where: { $0.isBranch(named: "feat/mcp-automation") }) {
      model.select(index)
    }
    return model
  }

  static func worktreePaletteNewBranchModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.query = "feat/base-picker"
    model.onQueryChanged()
    model.applyBranchNameCheck("feat/base-picker", isValid: true)
    return model
  }

  static func worktreePaletteBasePickerModel() -> WorktreePaletteModel {
    let model = worktreePaletteNewBranchModel()
    if let index = model.items.firstIndex(where: \.isCreate) {
      model.enterBasePicker(forRowAt: index)
    }
    return model
  }

  static func worktreePaletteDirectoryModel() -> WorktreePaletteModel {
    worktreePaletteModel(from: .directory(NSHomeDirectory() + "/Downloads"))
  }

  static func worktreePalettePreparingModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.isPreparing = true
    return model
  }

  static func worktreePaletteSkeletonModel() -> WorktreePaletteModel {
    let model = WorktreePaletteModel(openedAt: designOpenedAt)
    setDesignTargets(model)
    return model
  }

  static func worktreePaletteFilteredModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.query = "feat"
    model.onQueryChanged()
    return model
  }

  static func worktreePaletteNoMatchModel() -> WorktreePaletteModel {
    let model = worktreePaletteModel()
    model.query = "zzz no match"
    model.onQueryChanged()
    return model
  }

  static func worktreePaletteRailModel() -> WorktreePaletteModel {
    let model = worktreePaletteBranchModel()
    model.focusRail()
    return model
  }

  static func worktreePaletteManyModel() -> WorktreePaletteModel {
    let home = NSHomeDirectory()
    let model = worktreePaletteModel(
      from: .repository(
        .designSample { input in
          input.worktrees += (0..<6).map {
            GitWorktree(
              path: "\(home)/wt/feature-\($0)", branch: "feature/very-long-branch-name-\($0)",
              head: "h\($0)", isMain: false)
          }
          input.localBranches += (0..<10).map {
            GitBranch(
              name: "topic/some-fairly-long-local-branch-\($0)", relativeDate: "\($0)d ago",
              upstream: nil)
          }
          input.remoteBranches += (0..<4).map {
            GitRemoteBranch(
              remote: "origin", branch: "release/candidate-\($0)",
              relativeDate: "user\($0) · \($0)h ago")
          }
        }))
    model.jump(1)
    return model
  }

  static func worktreePaletteModel(from source: WorktreePaletteSource) -> WorktreePaletteModel {
    let model = WorktreePaletteModel(openedAt: designOpenedAt)
    setDesignTargets(model)
    model.setSource(source)
    return model
  }

  static let designOpenedAt = Date(timeIntervalSince1970: 1_780_000_000)

  private static func setDesignTargets(_ model: WorktreePaletteModel) {
    model.setTargets(
      agents: ["claude", "codex", "agy"].map {
        .cli(ResolvedAgent(command: $0, source: .detected(path: "/usr/bin/\($0)")))
      },
      defaultCommand: "claude")
  }

  static func completionModel() -> CompletionListModel {
    let model = CompletionListModel()
    model.query = "ch"
    model.choices = CompletionList.displayOrdered([
      CompletionChoice(value: "checkout", description: "", insertValue: nil, type: "subcommand"),
      CompletionChoice(value: "cherry-pick", description: "", insertValue: nil, type: "subcommand"),
      CompletionChoice(value: "cherry", description: "", insertValue: nil, type: "subcommand"),
      CompletionChoice(value: "switch", description: "", insertValue: nil, type: "subcommand"),
    ])
    model.selected = 0
    return model
  }

  static func completionSideCard() -> CompletionSideCard {
    CompletionSideCard(
      name: "git checkout <branch>", kind: .subcommand,
      description: "ブランチを切り替える。最近のブランチ:")
  }

  static let updateSampleNotes = """
    ### 新機能
    - タブからそのまま使える `orbe` コマンドを同梱しました
    ### 改善
    - タブ補完の候補表示が速くなりました
    - ワークスペースの切り替えでエージェントのタブ順が保たれるようになり、復帰したときに前と同じ並びで再開できます
    ### 修正
    - エージェント実行中にタブ表示が止まる問題を修正しました

    v0.1.0 をお使いの方へ: 自動更新はこの版から有効になります。今回だけ手動でダウンロードして入れ替えてください。

    ソース: https://github.com/nakashima-takeo/orbe/tree/v0.2.0
    """

  static let updateLongSampleNotes = """
    ### 新機能
    - タブからそのまま使える `orbe` コマンドを同梱しました
    - ワークスペースを跨いでタブを検索できるようになりました
    - エージェントの状態をステータス行にまとめて出すようにしました
    - 差分パネルからコミットの詳細を開けるようになりました
    ### 改善
    - タブ補完の候補表示が速くなりました
    - ワークスペースの切り替えでエージェントのタブ順が保たれるようになり、復帰したときに前と同じ並びで再開できます
    - パレットの絞り込みが日本語入力中でも追従するようになりました
    - 起動直後のフォント読み込みを速くしました
    ### 修正
    - エージェント実行中にタブ表示が止まる問題を修正しました
    - ワークツリーの削除に失敗したときに孤児が残る問題を修正しました
    - 設定を閉じたあとフォーカスが戻らない問題を修正しました

    ソース: https://github.com/nakashima-takeo/orbe/tree/v0.2.0
    """

  static let updateFixOnlyNotes = """
    ### 修正
    - エージェント実行中にタブ表示が止まる問題を修正しました
    - 設定を閉じたあとフォーカスが戻らない問題を修正しました
    """

  static let updateNeutralNotes = """
    - 見出しより前の項目
    ### 既知の問題
    - 全画面の切り替え中にタブ行が一瞬ちらつきます
    ### 修正
    - エージェント実行中にタブ表示が止まる問題を修正しました
    """

  private static func baseUpdateState() -> UpdateState {
    let state = UpdateState(currentVersion: "0.1.0")
    state.seedLastCheck(Date(timeIntervalSinceNow: -300))
    return state
  }

  static func updateReadyState(notes: String = updateSampleNotes) -> UpdateState {
    let state = baseUpdateState()
    state.markReady(
      UpdateState.ReadyInfo(
        version: "0.2.0", notes: notes,
        date: DateComponents(
          calendar: .init(identifier: .gregorian), year: 2026, month: 7, day: 13
        ).date,
        size: 13_000_000))
    return state
  }

  static func updateCheckingState() -> UpdateState {
    let state = baseUpdateState()
    state.beginCheck()
    return state
  }

  static func updateDownloadingState() -> UpdateState {
    let state = baseUpdateState()
    state.beginDownload(version: "0.2.0")
    state.setExpectedLength(13_000_000)
    state.receiveData(length: 8_300_000)
    state.setCheckAvailability(.busy)
    return state
  }

  static func updateReadyBusyState() -> UpdateState {
    let state = updateReadyState()
    state.setCheckAvailability(.busy)
    return state
  }

  static func updateBackgroundCheckingState() -> UpdateState {
    let state = baseUpdateState()
    state.setCheckAvailability(.busy)
    return state
  }

  static func updateUnavailableState() -> UpdateState {
    let state = UpdateState(currentVersion: "0.1.0")
    state.setCheckAvailability(.unavailable)
    return state
  }

  static func updateUpToDateState() -> UpdateState {
    let state = baseUpdateState()
    state.markUpToDate()
    return state
  }

  static func updateFailedState() -> UpdateState {
    let state = baseUpdateState()
    state.fail(message: "接続に失敗しました")
    return state
  }

  static func updateNeverCheckedState() -> UpdateState {
    UpdateState(currentVersion: "0.1.0")
  }

  static func updateSettingsModel(_ state: UpdateState, selectCheckNow: Bool = false)
    -> SettingsPaletteModel
  {
    let model = SettingsPaletteModel(
      values: ScopedSettingsValues(global: SettingsLayer(), override: SettingsLayer()),
      fontNames: [], agents: ["claude"], localization: LocalizationStore(language: .ja),
      update: state)
    model.drillIntoUpdate()
    if selectCheckNow { model.render.selected = model.render.rows.count - 1 }
    return model
  }
}
