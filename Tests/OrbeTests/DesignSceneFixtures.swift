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

extension DesignSceneFixtures {
  static let updateNestedSampleNotes = """
    ### 新機能
    - `⌘E` でエディター面を開いたときに、変更箇所とプレビューを並べて確認できるようになりました
      - マークダウンの整形表示とソースコードを同じペイン内で素早く切り替えられます
      - 変更のあるファイルだけを左の列へ絞り込んで順に追えるようにしました
    ### 改善
    - 入れ子の箇条書きを見やすく整理しました
      - 親項目の左端に揃えて階層が伝わるようにしました

    ソース: https://github.com/nakashima-takeo/orbe/tree/v0.9.0
    """

  static let updateNestedDeepNotes = """
    ### 修正
    - 1 段目の修正項目
      - 2 段目の内訳（塗り丸）
        - 3 段目の詳細（中抜き丸）
          - 4 段目の頭打ち境界
            - 5 段目の項目は 4 段目と同じ左端で頭打ちになり、長い説明文でも折り返しが本文左端に揃います
    ### 既知の問題
    - 中立見出しの親項目
      - 中立見出し配下の子項目（塗り丸）
    ### 改善
    - 起動直後の設定読み込みを見直し、初回表示までの待ち時間を短縮しました
    - ワークスペース切り替え時のフォーカス復帰が安定しました
    - ステータス行のタブ件数表示をコンパクトに整えました
    - 変更内容シートから Web リンクを既定アプリで開けるようにしました

    詳細の変更履歴はリポジトリのタグページを参照してください。
    """

  static let updateMarkdownBlocksNotes = """
    ## 移行手順
    1. 既存の設定ファイルを確認します
    2. 新しいコマンドを実行します
       - 必要に応じて `--dry-run` を付けて事前確認します

    - [x] 自動更新の署名検証を確認済み
    - [ ] 新機能のショートカットを試す

    > **太字**・*italic*・~~取消線~~・[リリースノート](https://github.com/nakashima-takeo/orbe)

    ---

    ```bash
    orb workspace list --format json --include-dormant-sessions --filter active-only
    ```
    """

  static let updateMarkdownTableNotes = """
    #### ショートカット一覧

    | 操作 | キー |
    | :--- | ---: |
    | エディターを開く | `⌘E` |
    | 設定を開く | `⌘,` |

    | コンポーネント | 対象プラットフォーム | 最小要件 | 既定の挙動 | 移行時の確認事項 |
    | :--- | :--- | :---: | :---: | :--- |
    | Markdown 描画 | macOS 15.7 以降 | Apple Silicon | 有効（自動切替） | 複数列の長い表は横スクロールで確認できます |

    ![画面](https://example.com/a.png)<!-- hidden --> を平文で表示します
    """
}
