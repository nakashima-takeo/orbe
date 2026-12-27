import XCTest

@testable import Orbe

@MainActor
extension WorktreePaletteTests {

  func makeCreatableModel(
    previous: String? = "origin/release/0.8", remoteBranchesLanded: Bool = true
  ) -> WorktreePaletteModel {
    makeModel(creatableSource(previous: previous, remoteBranchesLanded: remoteBranchesLanded))
  }

  func creatableSource(
    previous: String? = "origin/release/0.8", current: String? = "feat/issue-212",
    remoteBranchesLanded: Bool = true,
    _ edit: (inout WorktreeBranchListBuilder.Input) -> Void = { _ in }
  ) -> WorktreePaletteSource {
    let sample = WorktreePaletteRepository.designSample(edit)
    return .repository(
      WorktreePaletteRepository(
        name: sample.name, branches: sample.branches,
        baseFacts: WorktreeBaseFacts(
          previous: previous, defaultBranch: "origin/main", current: current),
        baseCandidates: sample.baseCandidates, defaultBranch: sample.defaultBranch,
        planner: sample.planner.with(remoteFetchLanded: remoteBranchesLanded),
        gitHub: sample.gitHub))
  }

  private var hasCreateRow: (WorktreePaletteModel) -> Bool {
    { p in p.items.contains { if case .create = $0.kind { true } else { false } } }
  }

  func type(_ name: String, into p: WorktreePaletteModel, valid: Bool? = true) {
    var asked: [String] = []
    p.onCheckBranchName = { asked.append($0) }
    p.query = name
    p.onQueryChanged()
    XCTAssertEqual(asked, name.isEmpty ? [] : [name], "打った名前を git に問う")
    if let valid { p.applyBranchNameCheck(name, isValid: valid) }
  }

  func testValidNewNameShowsTheCreateRowFirstAndSelectsIt() {
    let p = makeCreatableModel()
    type("feat/base-picker", into: p)
    XCTAssertEqual(p.visibleSections.map(\.title), [.newBranch], "既存の行は無い")
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "feat/base-picker"))
    XCTAssertEqual(p.selectedItem?.action, .createBranch(name: "feat/base-picker"))
  }

  func testExistingMatchIsSelectedOverTheCreateRow() {
    let p = makeCreatableModel()
    type("caret", into: p)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "caret"))
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret")
  }

  func testExactBranchNameIsSelectedOverAnEarlierPartialMatch() {
    let p = makeModel(
      creatableSource {
        $0.localBranches.append(
          GitBranch(name: "fix/tab-plus-v2", relativeDate: "5d ago", upstream: nil))
      })
    type("fix/tab-plus", into: p)
    XCTAssertEqual(
      p.labels.first, "fix/tab-plus-v2", "前提: 一部一致の未 checkout のブランチが先に並ぶ")
    XCTAssertEqual(p.selectedItem?.label, "fix/tab-plus")
  }

  func testTakenNamesHaveNoCreateRow() {
    let p = makeCreatableModel()
    for name in [
      "fix/ime-caret", "feat/issue-212", "feat/session-restore", "origin/feat/session-restore",
    ] {
      type(name, into: p)
      XCTAssertFalse(hasCreateRow(p), "\(name) は作れない")
    }
  }

  func testNamesNestingWithALocalBranchHaveNoCreateRow() {
    let p = makeCreatableModel()
    for name in ["fix", "fix/ime-caret/sub"] {
      type(name, into: p)
      XCTAssertFalse(hasCreateRow(p), "\(name) は fix/ime-caret と親子")
    }
    type("fix/ime", into: p)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "fix/ime"))
  }

  func testCreateRowFollowsTheLastAnswerUntilTheNewOneArrives() {
    let p = makeCreatableModel()
    type("feat/a", into: p)
    type("feat/ab", into: p, valid: nil)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "feat/ab"), "直前の答え（有効）で出す")
    XCTAssertTrue(p.isCreateRowUndecided)

    p.applyBranchNameCheck("feat/a", isValid: false)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "feat/ab"), "古い問いの答えは捨てる")

    p.applyBranchNameCheck("feat/ab", isValid: false)
    XCTAssertFalse(hasCreateRow(p), "今の名前が無効と分かったら消える")
  }

  func testAnswerDoesNotMoveASelectionTheUserMoved() {
    let p = makeCreatableModel()
    type("caret", into: p, valid: nil)
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret")
    p.applyBranchNameCheck("caret", isValid: true)
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret", "既存の一致の先頭のまま")

    p.move(-1)
    XCTAssertEqual(
      p.selectedItem?.action, .createBranch(name: "caret"), "前提: ユーザーが作成行へ動かした")
    p.setSource(creatableSource())
    XCTAssertEqual(
      p.selectedItem?.action, .createBranch(name: "caret"), "データの到着でも同じ行のまま")
  }

  func testInitialBaseIsTheDefaultWithoutAPrevious() {
    let p = makeCreatableModel(previous: nil)
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/x", into: p)
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
    p.activate()
    XCTAssertEqual(executed, [.newBranch(name: "feat/x", base: .defaultBranch)])
  }

  func testEnterBeforeTheAnswerIsHeldThenCreates() {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/a", into: p)
    type("feat/quick", into: p, valid: nil)
    p.activate()
    XCTAssertTrue(executed.isEmpty, "答えが届くまで作らない")
    XCTAssertTrue(p.isLocked)

    p.applyBranchNameCheck("feat/quick", isValid: true)
    XCTAssertEqual(
      executed, [.newBranch(name: "feat/quick", base: .ref("origin/release/0.8"))])

    type("feat/tapped", into: p, valid: nil)
    p.activate(at: 0)
    XCTAssertTrue(p.hasPendingActivation, "作成行のタップも預かる")
    XCTAssertEqual(executed.count, 1, "まだ git が有効と答えていない名前では作らない")
  }

  func testHeldEnterDoesNothingWhenTheNameTurnsOutInvalid() {
    let p = makeCreatableModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    type("feat/a", into: p)
    type("feat/a..", into: p, valid: nil)
    p.activate()
    p.applyBranchNameCheck("feat/a..", isValid: false)
    XCTAssertEqual(executed, 0)
    XCTAssertFalse(p.isLocked)
  }

  func testNameStartingWithADashNeverCreates() {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("D", into: p)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "D"), "前提: 直前の名前では作成行が出ている")
    var asked: [String] = []
    p.onCheckBranchName = { asked.append($0) }

    p.query = "-D"
    p.onQueryChanged()

    XCTAssertEqual(asked, [], "git に問わない")
    XCTAssertFalse(p.items.contains { $0.action == .createBranch(name: "-D") })
    p.activate()
    p.activate(at: 0)
    XCTAssertFalse(
      executed.contains { if case .newBranch = $0 { true } else { false } }, "作成に進まない")
  }

  func testEnterOnAnExistingMatchDoesNotWaitForTheAnswer() {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("fix", into: p, valid: nil)
    p.activate()
    XCTAssertEqual(executed, [.localBranch(name: "fix/ime-caret")])
  }

  func testQuickCreateRowCreatesTheProvisionalNameFromTheSelectedBase() throws {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    let name = try XCTUnwrap(p.provisionalName)
    XCTAssertEqual(p.items[1].kind, .quickCreate(name: name))
    p.move(1)
    p.cycleBase()
    p.setSource(creatableSource())
    XCTAssertEqual(p.provisionalName, name)
    p.activate()
    XCTAssertEqual(executed, [.newBranch(name: name, base: .defaultBranch)])

    type("x", into: p)
    XCTAssertFalse(
      p.items.contains { if case .quickCreate = $0.kind { true } else { false } },
      "打つと消える")
  }

  func testCycleBaseWrapsAndIgnoresRowsWithoutBaseChoices() {
    let p = makeCreatableModel()
    XCTAssertEqual(
      p.baseChoices.map(\.role), [.previous, .defaultBranch, .current, .other])
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "本体の行では動かない")

    type("feat/x", into: p)
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .current)
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .other)
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "末尾から先頭へ")
  }

  func testEnterOnOtherAndTheRowBaseButtonOpenTheBasePicker() {
    let p = makeCreatableModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    type("feat/x", into: p)
    p.enterBasePicker(forRowAt: 0)
    XCTAssertEqual(p.mode, .basePicker, "クリックで開く")
    p.exitBasePicker()
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "esc で戻るとベースは変わらない")
    for _ in 0..<3 { p.cycleBase() }
    XCTAssertEqual(p.selectedBaseChoice?.role, .other)
    p.activate()
    XCTAssertEqual(p.mode, .basePicker)
    XCTAssertEqual(executed, 0)
  }

  func testPickedBaseAppearsBeforeOtherAndIsUsed() throws {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/x", into: p)
    p.enterBasePicker(forRowAt: 0)
    let picker = try XCTUnwrap(p.basePicker)
    picker.query = "mcp"
    XCTAssertEqual(picker.items.map(\.name), ["feat/mcp-automation"])
    p.submit()

    XCTAssertEqual(p.mode, .list)
    XCTAssertEqual(
      p.baseChoices.map(\.role), [.previous, .defaultBranch, .current, .picked, .other])
    XCTAssertEqual(p.selectedBaseChoice?.name, "feat/mcp-automation")
    p.activate()
    XCTAssertEqual(executed, [.newBranch(name: "feat/x", base: .ref("feat/mcp-automation"))])
  }

  func testPickingAnExistingChoiceSelectsThatChoice() {
    let p = makeCreatableModel()
    type("feat/x", into: p)
    p.enterBasePicker(forRowAt: 0)
    p.basePicker?.query = "origin/main"
    p.submit()
    XCTAssertEqual(p.baseChoices.map(\.role), [.previous, .defaultBranch, .current, .other])
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
  }

  func testBaseSelectionSurvivesRebuildsByRole() {
    let p = makeCreatableModel(previous: nil)
    type("feat/x", into: p)
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
    p.setSource(creatableSource())
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "未選択なら現れた前回を選ぶ")

    p.cycleBase()
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .current)
    p.setSource(creatableSource(current: nil))
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "現在が消えたら初期規則へ")
  }

  func testBasePickerFiltersAndMoves() throws {
    let p = makeCreatableModel()
    type("feat/x", into: p)
    p.enterBasePicker(forRowAt: 0)
    let picker = try XCTUnwrap(p.basePicker)
    XCTAssertEqual(
      picker.items.map(\.name),
      [
        "feat/issue-212", "fix/tab-plus", "main", "feat/mcp-automation", "perf/scroll",
        "fix/ime-caret", "feat/dispatch-delete", "origin/feat/session-restore", "origin/main",
        "origin/release/0.8",
      ])
    picker.move(-1)
    XCTAssertEqual(picker.selectedItem?.name, "origin/release/0.8")
    picker.query = "origin"
    XCTAssertEqual(picker.selected, 0)
    XCTAssertEqual(picker.items.count, 3)
  }

  func testBasePickerTapConfirms() {
    let p = makeCreatableModel()
    type("feat/x", into: p)
    p.enterBasePicker(forRowAt: 0)
    p.confirmBasePick(at: 1)
    XCTAssertEqual(p.mode, .list)
    XCTAssertEqual(p.selectedBaseChoice?.name, "fix/tab-plus")
  }

  func testSlashedRemoteBranchSelectionPreviewAndDefaultBranchHEADMatch() {
    let p = makeModel(
      creatableSource {
        $0.remoteBranches += [
          GitRemoteBranch(remote: "team/upstream", branch: "feat", relativeDate: "1h ago"),
          GitRemoteBranch(
            remote: "team/upstream", branch: "release/HEAD", relativeDate: "2h ago"),
        ]
      })

    type("feat", into: p)
    XCTAssertEqual(p.labels.first, "feat/dispatch-delete", "前提: 部分一致の行が先に並ぶ")
    XCTAssertEqual(p.selectedItem?.label, "team/upstream/feat")
    XCTAssertFalse(hasCreateRow(p))

    let l10n = LocalizationStore(language: .ja)
    XCTAssertEqual(
      WorktreePalettePreviewContent.make(p.selectedItem, l10n: l10n).body,
      l10n.format(.worktreePalettePreviewRemoteBody, "team/upstream/feat", "feat"))

    type("release/HEAD", into: p)
    XCTAssertEqual(p.selectedItem?.label, "team/upstream/release/HEAD")
    XCTAssertFalse(hasCreateRow(p))

    func mainOnDefault(_ mainBranch: String, defaultBranch: String) -> Bool {
      let sample = WorktreePaletteRepository.designSample {
        $0.worktrees[0] = GitWorktree(
          path: $0.worktrees[0].path, branch: mainBranch, head: "m0", isMain: true)
      }
      return WorktreePaletteRepository(
        name: sample.name, branches: sample.branches, baseFacts: sample.baseFacts,
        baseCandidates: sample.baseCandidates, defaultBranch: defaultBranch,
        planner: sample.planner, gitHub: sample.gitHub
      ).mainIsOnDefaultBranch
    }
    XCTAssertTrue(mainOnDefault("feat/HEAD", defaultBranch: "origin/feat/HEAD"))
    XCTAssertFalse(mainOnDefault("feat", defaultBranch: "origin/feat/HEAD"))
    XCTAssertTrue(mainOnDefault("\u{0301}main", defaultBranch: "origin/\u{0301}main"))
    XCTAssertFalse(mainOnDefault("main", defaultBranch: "team/main"))
  }
}
