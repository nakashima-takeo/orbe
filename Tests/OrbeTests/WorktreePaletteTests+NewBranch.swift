import XCTest

@testable import Orbe

/// 新しいブランチの作成行・クイック作成の行・ベースの選択肢・ベースを選ぶ画面（モデル）。作成行の有無は git の
/// 答え（有効なブランチ名か）と衝突の規則で決まり、選択は入力の規則に従う。ベースは役割で持ち、組み直しで別の
/// ベースを指さない。壊れると、打った名前で作成できない・別のベースから作る・既存の行を差し置いて
/// 作成してしまう、のどれかが起きる。
@MainActor
extension WorktreePaletteTests {

  /// 見本の衝突の規則（作成先は `~/wt/<slug>`）と、前回・既定・現在が揃ったベースの事実。
  func makeCreatableModel(
    previous: String? = "origin/release/0.8", remoteBranchesLanded: Bool = true
  ) -> WorktreePaletteModel {
    makeModel(creatableSource(previous: previous, remoteBranchesLanded: remoteBranchesLanded))
  }

  /// 見本の列挙（`edit` で手を入れられる）から組む一覧の元。衝突の規則とベースの事実はその列挙から組み直す。
  func creatableSource(
    previous: String? = "origin/release/0.8", current: String? = "feat/issue-212",
    remoteBranchesLanded: Bool = true,
    _ edit: (inout WorktreeBranchListBuilder.Input) -> Void = { _ in }
  ) -> WorktreePaletteSource {
    var input = WorktreeBranchListBuilder.Input()
    let sample = WorktreePaletteRepository.designSample {
      edit(&$0)
      input = $0
    }
    return .repository(
      WorktreePaletteRepository(
        name: sample.name, branches: sample.branches,
        rules: WorktreeNewBranchRules(
          localBranches: input.localBranches.map(\.name),
          remoteBranches: input.remoteBranches.map(\.name),
          remoteBranchesLanded: remoteBranchesLanded, worktreePaths: input.worktrees.map(\.path),
          template: "~/wt/{slug}", repoPath: NSHomeDirectory() + "/src/orbe"),
        baseFacts: WorktreeBaseFacts(
          previous: previous, defaultBranch: "origin/main", current: current),
        baseCandidates: sample.baseCandidates, defaultBranch: sample.defaultBranch,
        planner: sample.planner, gitHub: sample.gitHub))
  }

  private var hasCreateRow: (WorktreePaletteModel) -> Bool {
    { p in p.items.contains { if case .create = $0.kind { true } else { false } } }
  }

  /// 打って、その名前への git の答えを返す（provider の配線と同じ順）。
  func type(_ name: String, into p: WorktreePaletteModel, valid: Bool? = true) {
    var asked: [String] = []
    p.onCheckBranchName = { asked.append($0) }
    p.query = name
    p.onQueryChanged()
    XCTAssertEqual(asked, name.isEmpty ? [] : [name], "打った名前を git に問う")
    if let valid { p.applyBranchNameCheck(name, isValid: valid) }
  }

  // MARK: - 作成行

  /// 有効で、どれともぶつからない名前は先頭に作成行が出て、一致する既存の行が無ければ選ばれる。
  func testValidNewNameShowsTheCreateRowFirstAndSelectsIt() {
    let p = makeCreatableModel()
    type("feat/base-picker", into: p)
    XCTAssertEqual(p.visibleSections.map(\.title), [.newBranch], "既存の行は無い")
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "feat/base-picker"))
    XCTAssertEqual(p.selectedItem?.action, .createBranch(name: "feat/base-picker"))
  }

  /// 一致する既存の行があれば、作成行は出ても既存の行の先頭が選ばれる。
  func testExistingMatchIsSelectedOverTheCreateRow() {
    let p = makeCreatableModel()
    type("caret", into: p)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "caret"))
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret")
  }

  /// 既存のブランチ名と完全に一致する名前を打つと、先に並ぶ一部一致の行ではなく、その名前の行が選ばれる。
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

  /// ローカルブランチ（checkout 中を含む）・リモートの行が作るローカル名・リモートブランチの完全な名前と同じ
  /// 名前は作成行を出さない。
  func testTakenNamesHaveNoCreateRow() {
    let p = makeCreatableModel()
    for name in [
      "fix/ime-caret", "feat/issue-212", "feat/session-restore", "origin/feat/session-restore",
    ] {
      type(name, into: p)
      XCTAssertFalse(hasCreateRow(p), "\(name) は作れない")
    }
  }

  /// ローカルブランチと親子になる名前（`fix/ime-caret` があるときの `fix`・`fix/ime-caret/sub`）は、git の
  /// ref が親子の名前を同時に持てず作成が必ず失敗するので、作成行を出さない。兄弟の名前には出る。
  func testNamesNestingWithALocalBranchHaveNoCreateRow() {
    let p = makeCreatableModel()
    for name in ["fix", "fix/ime-caret/sub"] {
      type(name, into: p)
      XCTAssertFalse(hasCreateRow(p), "\(name) は fix/ime-caret と親子")
    }
    type("fix/ime", into: p)
    XCTAssertEqual(p.items.first?.action, .createBranch(name: "fix/ime"))
  }

  /// 作成先が既存の worktree と同じ場所になる名前（`issue-212` の作成先 `~/wt/issue-212`）は作成行を出さない。
  func testNameWhoseDestinationIsAnExistingWorktreeHasNoCreateRow() {
    let p = makeCreatableModel()
    type("issue-212", into: p)
    XCTAssertFalse(hasCreateRow(p))
    type("pr/214", into: p)
    XCTAssertFalse(hasCreateRow(p), "pr/214 の作成先は既存の ~/wt/pr-214")
  }

  /// 答えがまだ無い間は直前の答えで出すかを決め、名前は今の入力にする（打鍵のたびに消えて出直さない）。
  /// 古い名前への答えは捨てる。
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

  /// 選択を動かした後は、答えの到着で選択を動かさない。
  func testAnswerDoesNotMoveASelectionTheUserMoved() {
    let p = makeCreatableModel()
    type("caret", into: p, valid: nil)
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret")
    p.applyBranchNameCheck("caret", isValid: true)
    XCTAssertEqual(p.selectedItem?.label, "fix/ime-caret", "既存の一致の先頭のまま")

    p.move(-1)
    XCTAssertEqual(
      p.selectedItem?.action, .createBranch(name: "caret"), "前提: ユーザーが作成行へ動かした")
    p.rebuild(creatableSource())
    XCTAssertEqual(
      p.selectedItem?.action, .createBranch(name: "caret"), "データの到着でも同じ行のまま")
  }

  // MARK: - 決定

  /// 作成行の ↵ は、下部プレビューで選んでいるベースから作る。初期は前回。
  func testEnterOnTheCreateRowCreatesFromTheSelectedBase() {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/base-picker", into: p)
    p.activate()
    XCTAssertEqual(
      executed, [.newBranch(name: "feat/base-picker", base: .ref("origin/release/0.8"))])
  }

  /// 前回が無ければ既定（意図のまま渡し、名前の解決は作成の直前）。
  func testInitialBaseIsTheDefaultWithoutAPrevious() {
    let p = makeCreatableModel(previous: nil)
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/x", into: p)
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
    p.activate()
    XCTAssertEqual(executed, [.newBranch(name: "feat/x", base: .defaultBranch)])
  }

  /// 名前を打ってすぐの ↵（答えより前）は預かり、有効と分かったら作成する。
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
  }

  /// 預かった ↵ は、名前が無効と分かって選べる行が無ければ何もしない（ロックも解ける）。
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

  /// 答えを待っている間（直前の答えで出ている作成行）は、作成行をクリックしてもその場では作らず預かり、
  /// 有効と答えが届いたら作る。
  func testTapOnTheCreateRowBeforeTheAnswerIsHeldUntilTheAnswer() throws {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/a", into: p)
    type("feat/ab", into: p, valid: nil)
    let row = try XCTUnwrap(p.items.firstIndex { $0.action == .createBranch(name: "feat/ab") })

    p.activate(at: row)
    XCTAssertTrue(executed.isEmpty, "まだ git が有効と答えていない名前では作らない")

    p.applyBranchNameCheck("feat/ab", isValid: true)
    XCTAssertEqual(executed, [.newBranch(name: "feat/ab", base: .ref("origin/release/0.8"))])
  }

  /// `-` で始まる名前（`-D` など）は git に問わずに無効とし、作成行を出さない。直前の名前が有効でも、
  /// ↵ でもクリックでも作成に進まない——作成で `git worktree add -b` のオプションとして渡り、ベースの
  /// ブランチを消しうるため。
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

  /// 答えを待っていても、一致する既存の行を選んでいれば ↵ はすぐ効く。
  func testEnterOnAnExistingMatchDoesNotWaitForTheAnswer() {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("fix", into: p, valid: nil)
    p.activate()
    XCTAssertEqual(executed, [.localBranch(name: "fix/ime-caret")])
  }

  // MARK: - クイック作成

  /// 検索欄が空の間だけ、本体の次にクイック作成の行が出る。↵ は開いた時刻から作った仮の名前を、選んでいる
  /// ベースから作る。仮の名前は組み直しでは変わらない（下部プレビューに出した名前で作る）。
  func testQuickCreateRowCreatesTheProvisionalNameFromTheSelectedBase() throws {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    let name = try XCTUnwrap(p.provisionalName)
    XCTAssertEqual(p.items[1].kind, .quickCreate(name: name))
    p.move(1)
    p.cycleBase()
    p.rebuild(creatableSource())
    XCTAssertEqual(p.provisionalName, name)
    p.activate()
    XCTAssertEqual(executed, [.newBranch(name: name, base: .defaultBranch)])

    type("x", into: p)
    XCTAssertFalse(
      p.items.contains { if case .quickCreate = $0.kind { true } else { false } },
      "打つと消える")
  }

  // MARK: - ベースの選択肢

  /// 選択肢は 前回 / 既定 / 現在 / ほか…。⇧⇥ で巡回し、末尾から先頭へ回る。作成・クイック作成の行以外では動かない。
  func testCycleBaseOnlyOnTheCreateRow() {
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

  /// 「ほか…」に止まった ↵ と、行の「<ベース> から」のクリックはベースを選ぶ画面を開く（作らない）。
  func testEnterOnOtherAndTheRowBaseButtonOpenTheBasePicker() {
    let p = makeCreatableModel()
    var executed = 0
    p.onExecute = { _, _ in executed += 1 }
    type("feat/x", into: p)
    p.pickBase(forRowAt: 0)
    XCTAssertEqual(p.mode, .basePicker, "クリックで開く")
    p.exitBasePicker()
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "esc で戻るとベースは変わらない")
    for _ in 0..<3 { p.cycleBase() }
    XCTAssertEqual(p.selectedBaseChoice?.role, .other)
    p.activate()
    XCTAssertEqual(p.mode, .basePicker)
    XCTAssertEqual(executed, 0)
  }

  /// 選んだ名前は「ほか…」の直前に出て選ばれ、その名前から作る。
  func testPickedBaseAppearsBeforeOtherAndIsUsed() throws {
    let p = makeCreatableModel()
    var executed: [WorktreeDestination] = []
    p.onExecute = { destination, _ in executed.append(destination) }
    type("feat/x", into: p)
    p.pickBase(forRowAt: 0)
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

  /// 既にある選択肢と同じ名前を選んだら、その選択肢にまとまって選ばれる。
  func testPickingAnExistingChoiceSelectsThatChoice() {
    let p = makeCreatableModel()
    type("feat/x", into: p)
    p.pickBase(forRowAt: 0)
    p.basePicker?.query = "origin/main"
    p.submit()
    XCTAssertEqual(p.baseChoices.map(\.role), [.previous, .defaultBranch, .current, .other])
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
  }

  /// 選んだ役割が組み直しで消えたら未選択に戻り、初期規則（前回、無ければ既定）が当たる。前回が
  /// 着地で現れたら、未選択の間は前回が選ばれる。
  func testBaseSelectionSurvivesRebuildsByRole() {
    let p = makeCreatableModel(previous: nil)
    type("feat/x", into: p)
    XCTAssertEqual(p.selectedBaseChoice?.role, .defaultBranch)
    p.rebuild(creatableSource())
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "未選択なら現れた前回を選ぶ")

    p.cycleBase()
    p.cycleBase()
    XCTAssertEqual(p.selectedBaseChoice?.role, .current)
    p.rebuild(creatableSource(current: nil))
    XCTAssertEqual(p.selectedBaseChoice?.role, .previous, "現在が消えたら初期規則へ")
  }

  // MARK: - ベースを選ぶ画面

  /// 候補はローカルの後にリモート。絞り込みでカーソルが先頭へ戻り、↑↓ は端で回る。
  func testBasePickerFiltersAndMoves() throws {
    let p = makeCreatableModel()
    type("feat/x", into: p)
    p.pickBase(forRowAt: 0)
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

  /// 行タップはその候補で決まる。
  func testBasePickerTapConfirms() {
    let p = makeCreatableModel()
    type("feat/x", into: p)
    p.pickBase(forRowAt: 0)
    p.confirmBasePick(at: 1)
    XCTAssertEqual(p.mode, .list)
    XCTAssertEqual(p.selectedBaseChoice?.name, "fix/tab-plus")
  }
}
