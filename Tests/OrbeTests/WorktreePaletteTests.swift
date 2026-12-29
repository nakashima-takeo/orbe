import XCTest

@testable import Orbe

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

  func testShellSelectableWithoutAgents() {
    let p = makeModel(agents: [])
    XCTAssertEqual(p.targets, [.shell])
    XCTAssertEqual(p.selectedTarget, .shell)
    XCTAssertNil(p.defaultTarget)
  }

  func testChooseTargetByClick() {
    let p = makeModel()
    p.chooseTarget(at: 2)
    XCTAssertEqual(p.selectedTargetName, "shell")
    p.isPreparing = true
    p.chooseTarget(at: 1)
    XCTAssertEqual(p.selectedTargetName, "shell", "作成中は変えない")
  }

  func testActivateAtRowSelectsAndExecutesSameRow() {
    let p = makeModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    p.activate(at: 4)
    XCTAssertEqual(p.selected, 4, "タップで選択もその行へ移る")
    XCTAssertEqual(executed, [.localBranch(name: "feat/mcp-automation")])

    var byEnter: [WorktreeDestination] = []
    p.onExecute = { destination, _ in byEnter.append(destination) }
    p.activate()
    XCTAssertEqual(byEnter, executed)
  }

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

  func testActivateOutOfRangeIsSafe() {
    let p = makeModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    p.activate(at: 99)
    XCTAssertEqual(executed, 0)
    XCTAssertEqual(p.selected, 0)
  }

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

  func testHoverFollowsSelectionWithoutExecuting() {
    let p = makeModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    p.inputModality = .pointer
    p.hoverSelect(3)
    XCTAssertEqual(p.selected, 3, "ホバーで選択が追従する")
    XCTAssertEqual(executed, 0, "ホバーでは決定が走らない")
  }

  func testHoverIgnoresBlockedStates() {
    let p = makeModel()
    p.inputModality = .pointer
    p.hoverSelect(99)
    XCTAssertEqual(p.selected, 0, "範囲外は no-op")
    p.isPreparing = true
    p.hoverSelect(2)
    XCTAssertEqual(p.selected, 0, "作成中はキー操作と同様に受け付けない")
  }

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

  func testUntouchedSelectionFollowsTheInputRuleAcrossRebuilds() {
    let p = makeModel(.repository(.designSample { $0.worktrees.removeAll(where: \.isMain) }))
    XCTAssertEqual(p.selectedItem?.label, "perf/scroll", "本体が無ければ作成でない最初の行")
    p.setSource(.designSample)
    XCTAssertEqual(p.selectedItem?.label, "main")
  }

  func testHarnessTargetOffersFirstInputHidesDefaultBadgeWhenPendingAndLocalizes() {
    let repo = WorktreePaletteRepository.designSample().withDesignGitHub(
      now: Date(timeIntervalSince1970: 1_780_000_000))
    let p = makeModel(.repository(repo))
    p.query = "#221"
    p.onQueryChanged()
    p.setTargets(agents: [.harness], defaultCommand: nil)
    XCTAssertEqual(p.selectedTarget, .agent(.harness))
    XCTAssertTrue(p.offersFirstInput, "harness ターゲットは Issue/PR の最初の入力を受け取る")
    XCTAssertNil(p.defaultTarget, "既定未確定（defaultCommand == nil）は既定印を出さない")
    XCTAssertEqual(
      p.selectedTargetDisplayName(l10n: LocalizationStore(language: .ja)), "harness")
    XCTAssertEqual(
      p.selectedTargetDisplayName(l10n: LocalizationStore(language: .en)), "harness")

    p.cycleTarget()
    XCTAssertEqual(p.selectedTarget, .shell)
    XCTAssertFalse(p.offersFirstInput, "対の検証: shell では offersFirstInput が偽になる")

    p.setTargets(agents: [.harness], defaultCommand: "harness")
    XCTAssertEqual(p.defaultTarget, .agent(.harness))
  }
}
