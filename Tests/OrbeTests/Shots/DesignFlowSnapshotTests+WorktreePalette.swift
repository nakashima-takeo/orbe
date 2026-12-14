import SwiftUI
import XCTest

@testable import Orbe

/// worktree パレットの flow（ファイル分割の拡張）。撮り方・出力先は本体の `flow` を共有する。キー操作は入力欄・
/// カードの本物のキーの判断（`WorktreePaletteFieldKeys` / `WorktreePaletteCardKeys`）に通す。
extension DesignFlowSnapshotTests {
  private static let worktreePaletteSize = NSSize(width: 800, height: 620)

  private func worktreePaletteFlow(
    _ name: String, _ palette: WorktreePaletteModel, steps: [(label: String, action: () -> Void)]
  ) throws {
    try flow(
      name, size: Self.worktreePaletteSize,
      render: {
        ZStack {
          BackgroundGlow()
          WorktreePaletteOverlay(model: palette)
        }
      },
      steps: steps)
  }

  /// 入力欄が受けるキー。
  private func field(
    _ palette: WorktreePaletteModel, _ key: KeyEquivalent, _ modifiers: EventModifiers = []
  )
    -> () -> Void
  {
    { _ = WorktreePaletteFieldKeys.handle(KeyInput(key, modifiers: modifiers), model: palette) }
  }

  /// カードが受けるキー（掃除）。
  private func card(
    _ palette: WorktreePaletteModel, _ key: KeyEquivalent, _ modifiers: EventModifiers = []
  )
    -> () -> Void
  {
    { _ = WorktreePaletteCardKeys.handle(KeyInput(key, modifiers: modifiers), model: palette) }
  }

  /// ペインの移動とカテゴリの切り替え: 空の検索欄で `←` が左レールへ移り、`↑↓` がカテゴリを替え（掃除を通ると
  /// 右ペインが掃除になる）、`→` で一覧へ戻り、`⌘[` / `⌘]` が一覧のままカテゴリを替える、までを撮る。
  func testWorktreePane() throws {
    let palette = DesignSceneFixtures.worktreePaletteModel()
    palette.classification = DesignSceneFixtures.cleanRows
    try worktreePaletteFlow(
      "worktree_pane", palette,
      steps: [
        ("all", {}),
        ("rail", field(palette, .leftArrow)),
        ("branches", field(palette, .downArrow)),
        ("clean", { for _ in 0..<3 { palette.moveCategory(1) } }),
        ("list", card(palette, .rightArrow)),
        ("next", card(palette, KeyEquivalent("]"), .command)),
        ("previous", field(palette, KeyEquivalent("["), .command)),
      ])
  }

  /// ブランチ名の入力: 打った名前が既存のブランチに一致しない間、git の答えが届くと作成行が出て選ばれ、
  /// 既存のブランチの名前を打つと作成行が消えてその行が選ばれる、までを撮る。
  func testWorktreeBranchName() throws {
    let palette = DesignSceneFixtures.worktreePaletteModel()
    func type(_ query: String) {
      palette.query = query
      palette.onQueryChanged()
    }
    try worktreePaletteFlow(
      "worktree_branch_name", palette,
      steps: [
        ("empty", {}),
        ("typing", { type("feat/new-thing") }),
        ("answered", { palette.applyBranchNameCheck("feat/new-thing", isValid: true) }),
        ("existing", { type("fix/ime-caret") }),
      ])
  }

  /// 新しいブランチのベース: 作成行で ⇧⇥ がベースを巡回し、「ほか…」の ↵ でベースを選ぶ画面へ入り、
  /// 絞り込んで決めると「ほか…」の直前に選んだ名前が出て選ばれる、までを撮る。
  func testNewBranchBase() throws {
    let palette = DesignSceneFixtures.worktreePaletteNewBranchModel()
    try worktreePaletteFlow(
      "new_branch_base", palette,
      steps: [
        ("previous", {}),
        ("default", field(palette, .backtab)),
        ("current", field(palette, .backtab)),
        ("other", field(palette, .backtab)),
        ("picker", { palette.submit() }),
        ("filter", { palette.basePicker?.query = "session" }),
        ("picked", { palette.submit() }),
      ])
  }

  /// 掃除のブランチの扱い: 確認行をチェックし、`⇧⇥` で `削除` にすると行に「ブランチも削除」が出てフッターの
  /// ローカルブランチの件数が増え、`残す` に戻すと消え、チェックを外すと下部プレビューの選択も消える、までを撮る。
  func testCleanBranch() throws {
    let palette = DesignSceneFixtures.worktreeCleanModel()
    let clean = palette.clean
    // 最初の確認行（ブランチを持つ行）へ本物の move() で降りる。
    let target = clean.selectableRows.firstIndex { $0.group == .caution && $0.branch != nil } ?? 0
    try worktreePaletteFlow(
      "clean_branch", palette,
      steps: [
        ("start", {}),
        ("cursor", { for _ in 0..<target { clean.move(1) } }),
        ("check", card(palette, .space)),
        ("delete", card(palette, .backtab)),
        ("keep", card(palette, .backtab)),
        ("uncheck", card(palette, .space)),
      ])
  }

  /// 掃除の選択の寿命: 安全行のチェックを外してほかのカテゴリへ移り、戻っても外したままであることを撮る。
  func testCleanSelection() throws {
    let palette = DesignSceneFixtures.worktreeCleanModel()
    try worktreePaletteFlow(
      "clean_selection", palette,
      steps: [
        ("start", {}),
        ("uncheck", card(palette, .space)),
        ("away", card(palette, KeyEquivalent("["), .command)),
        ("back", field(palette, KeyEquivalent("]"), .command)),
      ])
  }

  /// Issue・PR の一覧: すべてから `⌘]` 2 回で Issues へ移り、札をオンにして絞り、`↓` で次の Issue を選び、`⌘I` で
  /// プロンプトに渡すかを切り替え、`⇧⇥` でベースを替え、`⌘]` で PRs へ移る、までを撮る。
  func testWorktreeGithub() throws {
    let palette = DesignSceneFixtures.worktreePaletteAllGitHubModel()
    try worktreePaletteFlow(
      "worktree_github", palette,
      steps: [
        ("all", {}),
        (
          "issues",
          {
            for _ in 0..<2 {
              _ = WorktreePaletteFieldKeys.handle(
                KeyInput("]", modifiers: .command), model: palette)
            }
          }
        ),
        ("assigned", { palette.toggleFilter(.assigned) }),
        ("next", field(palette, .downArrow)),
        ("prompt_off", field(palette, KeyEquivalent("i"), .command)),
        ("base", field(palette, .backtab)),
        ("prs", field(palette, KeyEquivalent("]"), .command)),
      ])
  }

  /// フィルターのキーボード操作: Issues 先頭行から `↑` で先頭チップへ移り、`Space` でオン（フォーカス維持）、
  /// `→` で次チップ、`←`×2 で左レール、`→` で一覧、絞り込み 0 件から `↑` でフィルターへ復帰し `↵` で解除する。
  func testWorktreeFilterKeys() throws {
    let palette = DesignSceneFixtures.worktreePaletteIssuesModel()
    try worktreePaletteFlow(
      "worktree_filter_keys", palette,
      steps: [
        ("start", {}),
        ("focus_first", field(palette, .upArrow)),
        ("toggle_space", field(palette, .space)),
        ("next_chip", field(palette, .rightArrow)),
        (
          "rail",
          {
            for _ in 0..<2 {
              _ = WorktreePaletteFieldKeys.handle(KeyInput(.leftArrow), model: palette)
            }
          }
        ),
        ("list", field(palette, .rightArrow)),
        (
          "empty_up",
          {
            palette.query = "worktree"
            palette.onQueryChanged()
            _ = WorktreePaletteFieldKeys.handle(KeyInput(.upArrow), model: palette)
          }
        ),
        ("toggle_return", field(palette, .return)),
      ])
  }

  /// Issue・PR の検索: すべてで `#21` を打つと番号の前方一致で Issue・PR が残り、Issues で一致しない語を打つと
  /// すべてへの案内が出る、までを撮る。
  func testWorktreeGithubSearch() throws {
    let palette = DesignSceneFixtures.worktreePaletteAllGitHubModel()
    func type(_ query: String) {
      palette.query = query
      palette.onQueryChanged()
    }
    try worktreePaletteFlow(
      "worktree_github_search", palette,
      steps: [
        ("number", { type("#21") }),
        ("title", { type("パレット") }),
        ("issues", { palette.selectCategory(.issues) }),
        ("cross", { type("mcp-automation") }),
      ])
  }

  /// 最新化の選択画面: 遅れたローカルブランチの行から入り、↓ でカーソルが「そのまま」へ移り
  /// （フッターの前置句も追従する）、esc で一覧へ戻るとカーソルは入った行のまま、という遷移を撮る。
  func testRefresh() throws {
    let palette = DesignSceneFixtures.worktreePaletteModel(from: .staleSample)
    try worktreePaletteFlow(
      "refresh", palette,
      steps: [
        ("enter", { DesignSceneFixtures.enterStaleBranch(palette) }),
        ("down", card(palette, .downArrow)),
        ("up", card(palette, .upArrow)),
        ("exit", card(palette, .escape)),
      ])
  }
}
