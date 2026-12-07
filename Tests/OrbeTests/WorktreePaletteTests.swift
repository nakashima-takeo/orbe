import XCTest

@testable import Orbe

/// worktree パレット（WorktreePaletteModel）のロジック検証。libghostty 非依存（@Observable モデルのみ）。
/// live git/gh は呼び出さず、見本の一覧の元（`WorktreePaletteSource.designSample`）を通して行を組む。
@MainActor
final class WorktreePaletteTests: OrbeTestCase {

  func makeModel(
    _ source: WorktreePaletteSource = .designSample,
    agents: [AgentLaunchOption] = [
      .cli(ResolvedAgent(command: "claude", source: .detected(path: "/bin/claude"))),
      .cli(ResolvedAgent(command: "codex", source: .detected(path: "/bin/codex"))),
    ]
  ) -> WorktreePaletteModel {
    let model = WorktreePaletteModel()
    model.setTargets(agents: agents, defaultCommand: "claude")
    model.setSource(source)
    return model
  }

  /// すべての空入力の並びは、本体 → クイック作成 → タブの無い worktree → 未 checkout のブランチ（ローカルの
  /// 後にリモート）→ タブで開いている worktree。開いた直後は本体の行が選ばれる（開いてすぐの ↵ ＝本体で既定の agent）。
  func testInitialListStartsWithTheMainRowSelected() {
    let p = makeModel()
    XCTAssertEqual(
      p.labels,
      [
        "main", p.provisionalName ?? "", "perf/scroll", "feat/dispatch-delete",
        "feat/mcp-automation", "fix/ime-caret", "origin/feat/session-restore", "feat/issue-212",
        "fix/tab-plus",
      ])
    XCTAssertEqual(p.selected, 0)
  }

  func testMoveWrapsAcrossSections() {
    let p = makeModel()
    p.move(-1)
    XCTAssertEqual(p.selected, 8, "先頭で上 → 末尾へ wrap")
    XCTAssertEqual(p.selectedItem?.label, "fix/tab-plus", "末尾はタブで開いている worktree")
    p.move(1)
    XCTAssertEqual(p.selected, 0, "末尾から下 → 先頭へ wrap")
  }

  // MARK: - 起動先

  /// 並びは既定の agent、残りの agent（検出順）、shell。初期は既定の agent。
  func testTargetsPutDefaultFirstThenOtherAgentsThenShell() {
    let codex = AgentLaunchOption.cli(
      ResolvedAgent(command: "codex", source: .detected(path: "/bin/codex")))
    let claude = AgentLaunchOption.cli(
      ResolvedAgent(command: "claude", source: .detected(path: "/bin/claude")))
    let agy = AgentLaunchOption.cli(
      ResolvedAgent(command: "agy", source: .detected(path: "/bin/agy")))
    let p = WorktreePaletteModel()
    p.setTargets(agents: [codex, claude, agy], defaultCommand: "claude")
    XCTAssertEqual(p.targets, [.agent(claude), .agent(codex), .agent(agy), .shell])
    XCTAssertEqual(p.selectedTargetName, "claude", "初期は既定の agent")
    XCTAssertEqual(p.defaultTarget, .agent(claude), "「既定」の札は既定の agent")
  }

  func testTargetsFallBackToFirstAgentWhenDefaultIsAbsent() {
    let p = WorktreePaletteModel()
    p.setTargets(
      agents: [
        .cli(ResolvedAgent(command: "codex", source: .detected(path: "/bin/codex"))),
        .cli(ResolvedAgent(command: "claude", source: .detected(path: "/bin/claude"))),
      ], defaultCommand: "missing")
    XCTAssertEqual(p.selectedTargetName, "codex", "既定が検出に無ければ検出順の先頭")
  }

  func testCycleTarget() {
    let p = makeModel()
    XCTAssertEqual(p.selectedTargetName, "claude")
    p.cycleTarget()
    XCTAssertEqual(p.selectedTargetName, "codex", "⇥ 一回で既定の直後のほかの agent へ")
    p.cycleTarget()
    XCTAssertEqual(p.selectedTargetName, "shell")
    p.cycleTarget()
    XCTAssertEqual(p.selectedTargetName, "claude", "巡回は端で wrap")
  }

  /// agent 未検出でも shell が選ばれ、「既定」の札は付かない。
  func testShellSelectableWithoutAgents() {
    let p = makeModel(agents: [])
    XCTAssertEqual(p.targets, [.shell])
    XCTAssertEqual(p.selectedTarget, .shell)
    XCTAssertNil(p.defaultTarget)
  }

  /// ボタンのクリックでその起動先を選ぶ。入力ロック中は動かない。
  func testChooseTargetByClick() {
    let p = makeModel()
    p.chooseTarget(at: 2)
    XCTAssertEqual(p.selectedTargetName, "shell")
    p.isPreparing = true
    p.chooseTarget(at: 1)
    XCTAssertEqual(p.selectedTargetName, "shell", "作成中は変えない")
  }

  // MARK: - 決定

  /// ↵ は本体のディレクトリを開く。
  func testEnterOpensTheMainWorktree() {
    let p = makeModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.activate()
    XCTAssertEqual(executed, [.directory(path: NSHomeDirectory() + "/src/orbe")])
  }

  /// 行タップは ↵ と同じ決定 funnel を通り、選択をその行へ移したうえで同じ行を実行する。
  func testActivateAtRowSelectsAndExecutesSameRow() {
    let p = makeModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.activate(at: 4)  // feat/mcp-automation の行をタップ
    XCTAssertEqual(p.selected, 4, "タップで選択もその行へ移る")
    XCTAssertEqual(executed, [.localBranch(name: "feat/mcp-automation")])

    // ↵（選択行の決定）と同一の結果になる＝クリック用の別経路を持たない。
    var byEnter: [WorktreeDestination] = []
    p.onExecute = { destination, _ in byEnter.append(destination) }
    p.activate()
    XCTAssertEqual(byEnter, executed)
  }

  /// 作成中（worktree 作成待ち）はタップの重複実行を弾く。Enter 連打ガードと同じ関門を通る。
  func testActivateBlockedWhilePreparing() {
    let p = makeModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    p.isPreparing = true
    p.activate(at: 3)
    p.activate()
    XCTAssertEqual(executed, 0, "作成中は決定が走らない")
    XCTAssertEqual(p.selected, 0, "選択も動かさない")
  }

  /// 範囲外 index（行集合の入れ替えと競合したタップ）は no-op。
  func testActivateOutOfRangeIsSafe() {
    let p = makeModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    p.activate(at: 99)
    XCTAssertEqual(executed, 0)
    XCTAssertEqual(p.selected, 0)
  }

  // MARK: - 行が決まる前の ↵

  /// 初回の一覧が届く前の ↵ は預かり、届いた時点の選択（本体）で実行する。預かっている間は入力ロック。
  func testEnterBeforeTheFirstListIsHeldThenRunsOnTheMainWorktree() {
    let p = WorktreePaletteModel()
    p.setTargets(agents: [], defaultCommand: nil)
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }

    p.activate()
    XCTAssertTrue(executed.isEmpty, "行が決まるまで実行しない")
    XCTAssertTrue(p.isLocked, "預かっている間は入力ロック")

    p.setSource(.designSample)

    XCTAssertEqual(executed, [.directory(path: NSHomeDirectory() + "/src/orbe")])
    XCTAssertFalse(p.hasPendingActivation)
  }

  /// 非 git の場所では「このディレクトリ」の行が届き、預かった ↵ はそこを開く。
  func testEnterBeforeTheFirstListInANonGitPlaceOpensThisDirectory() {
    let p = WorktreePaletteModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.activate()

    p.setSource(.directory("/tmp/plain"))

    XCTAssertEqual(executed, [.directory(path: "/tmp/plain")])
  }

  // MARK: - ホバー追従（汎用パレットと共有する ModalSelection のガード）

  /// 実マウス移動後（`.pointer`）はホバーで選択がその行へ移る。決定（onExecute）は走らない。
  func testHoverFollowsSelectionWithoutExecuting() {
    let p = makeModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    p.inputModality = .pointer
    p.hoverSelect(3)
    XCTAssertEqual(p.selected, 3, "ホバーで選択が追従する")
    XCTAssertEqual(executed, 0, "ホバーでは決定が走らない")
  }

  /// 範囲外・作成中では追従しない。
  func testHoverIgnoresBlockedStates() {
    let p = makeModel()
    p.inputModality = .pointer
    p.hoverSelect(99)
    XCTAssertEqual(p.selected, 0, "範囲外は no-op")
    p.isPreparing = true
    p.hoverSelect(2)
    XCTAssertEqual(p.selected, 0, "作成中はキー操作と同様に受け付けない")
  }

  // MARK: - 選択復元（裏の git 列挙の引き直しによる一覧の元の差し替え）

  /// ユーザーが動かした選択は、ブランチが増えて index がずれても同じ行に追従する。
  func testRestoreSelectionFollowsRowAcrossIndexShift() {
    let p = makeModel()
    p.move(4)
    XCTAssertEqual(p.selectedItem?.label, "feat/mcp-automation")
    p.inputModality = .pointer
    p.setSource(
      .repository(
        .designSample {
          $0.localBranches.insert(GitBranch(name: "new", relativeDate: "now", upstream: nil), at: 0)
        }))
    XCTAssertEqual(p.selected, 5, "行が 1 本増えた分だけ index がずれても同じ行を指す")
    XCTAssertEqual(p.selectedItem?.label, "feat/mcp-automation")
    XCTAssertEqual(p.inputModality, .pointer, "index がずれても裏の更新はモダリティを奪わない")
  }

  /// 選択していた行が差し替えで消えたら範囲内に収める。
  func testRestoreSelectionClampsWhenRowDisappears() {
    let p = makeModel()
    p.jump(1)
    XCTAssertEqual(p.selectedItem?.label, "fix/tab-plus")
    p.setSource(
      .repository(
        .designSample { input in
          input.worktrees.removeAll { $0.branch == "fix/tab-plus" }
          input.localBranches.removeAll { $0.name == "fix/tab-plus" }
        }))
    XCTAssertEqual(p.selected, 7, "消えた行の代わりに範囲内の末尾へ収める")
  }

  /// 選択をまだ動かしていなければ、データの到着でも入力の規則で選び直す（初回の一覧より後に本体が分かった
  /// 場合も、本体の行が選ばれる）。
  func testUntouchedSelectionFollowsTheInputRuleAcrossRebuilds() {
    let p = makeModel(.repository(.designSample { $0.worktrees.removeAll(where: \.isMain) }))
    XCTAssertEqual(p.selectedItem?.label, "perf/scroll", "本体が無ければ作成でない最初の行")
    p.setSource(.designSample)
    XCTAssertEqual(p.selectedItem?.label, "main")
  }

  /// worktree パレットの `.harness` ターゲットは Issue/PR 行で最初の入力を許容し日英表示名を返し、
  /// 初回検出待ち（`showDefaultBadge: false`）では既定印を抑止する。
  func testHarnessTargetOffersFirstInputHidesDefaultBadgeWhenPendingAndLocalizes() {
    let repo = WorktreePaletteRepository.designSample().withDesignGitHub(
      now: Date(timeIntervalSince1970: 1_780_000_000))
    let p = makeModel(.repository(repo))
    p.query = "#221"
    p.onQueryChanged()
    p.setTargets(agents: [.harness], defaultCommand: "harness", showDefaultBadge: false)
    XCTAssertEqual(p.selectedTarget, .agent(.harness))
    XCTAssertTrue(p.offersFirstInput, "harness ターゲットは Issue/PR の最初の入力を受け取る")
    XCTAssertNil(p.defaultTarget, "初回検出待ち（showDefaultBadge == false）は既定印を出さない")
    XCTAssertEqual(
      p.selectedTargetDisplayName(l10n: LocalizationStore(language: .ja)), "ハーネス")
    XCTAssertEqual(
      p.selectedTargetDisplayName(l10n: LocalizationStore(language: .en)), "Harness")

    p.cycleTarget()
    XCTAssertEqual(p.selectedTarget, .shell)
    XCTAssertFalse(p.offersFirstInput, "対の検証: shell では offersFirstInput が偽になる")

    p.setTargets(agents: [.harness], defaultCommand: "harness", showDefaultBadge: true)
    XCTAssertEqual(p.defaultTarget, .agent(.harness))
  }
}
