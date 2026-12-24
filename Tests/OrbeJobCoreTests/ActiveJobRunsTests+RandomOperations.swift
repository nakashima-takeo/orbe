import Foundation
import OrbeJobCore
import XCTest

/// 起動・終わり・運用操作を無作為な順に重ねても、実行が互いを待って止まらず、上限を超えない。
extension ActiveJobRunsTests {
  func testRunsNeitherBlockEachOtherNorExceedLimitsWhateverHappens() throws {
    for seed in 0..<10 {
      var jobs = RandomJobs(seed: UInt64(seed))
      for step in 0..<300 {
        try jobs.act()
        if let problem = jobs.problem { return XCTFail("シード \(seed) の \(step) 手目: \(problem)") }
      }
      XCTAssertTrue(try jobs.finishAll(), "シード \(seed): 終わらない実行がある")
    }
  }
}

private struct RandomJobs {
  /// 同じリソースを、ジョブとステップの両方で、違う組み合わせで使い、`subjob` で 2 段まで呼ぶ。
  private static let jobs: [String: Fields] = [
    "leaf": Fixture.job(
      ["id": "leaf", "concurrency": ["kind": "queue"], "waitTimeoutSeconds": 60],
      steps: [
        Fixture.command("a", ["resources": ["sim"]]),
        Fixture.command("b", ["dependsOn": ["a"], "resources": ["port"]]),
      ]),
    "middle": Fixture.job(
      ["id": "middle", "concurrency": ["kind": "parallel", "limit": 2]],
      steps: [
        Fixture.subjob("call", "leaf", ["resources": ["port", "sim"]]),
        Fixture.command("a", ["dependsOn": ["call"], "on": "failed", "resources": ["sim"]]),
      ]),
    "outer": Fixture.job(
      [
        "id": "outer", "concurrency": ["kind": "cancelPrevious"], "resources": ["sim", "port"],
      ],
      steps: [
        Fixture.command("a"), Fixture.subjob("call", "middle", ["dependsOn": ["a"]]),
        Fixture.command("b", ["dependsOn": ["a"], "resources": ["port"]]),
        Fixture.command("c", ["dependsOn": ["call", "b"], "join": "allSettled"]),
      ]),
    "solo": Fixture.job(
      ["id": "solo", "resources": ["port"]],
      steps: [Fixture.command("a"), Fixture.command("b", ["dependsOn": ["a"], "on": "any"])]),
  ]
  private static let limits = ["leaf": 1, "middle": 2, "outer": 1, "solo": 1]
  private static let capacities = ["sim": 2, "port": 1]

  private var random: SeededRandom
  private var runner = FakeJobRunner(capacities: capacities)
  private var known: [UUID] = []

  init(seed: UInt64) { random = SeededRandom(state: seed) }

  // MARK: できごと

  mutating func act() throws {
    switch Int.random(in: 0..<10, using: &random) {
    case 0, 1:
      let id = Self.limits.keys.sorted().randomElement(using: &random)!
      let run = try Fixture.run(Self.jobs[id]!)
      if Bool.random(using: &random) {
        runner.submitAutomatically(run, waitsForPreviousRun: true)
        known.append(run.id)
      } else if runner.submit(run) {
        known.append(run.id)
      }
    case 2...5: finishOne()
    case 6: runner.wait(Double.random(in: 0...30, using: &random))
    case 7:
      guard let step = working.randomElement(using: &random) else { return }
      let isWaiting = Bool.random(using: &random)
      try runner.operate(step.run) { $0.setWaitingInput(isWaiting, step.step) }
    default: operate()
    }
    try callJobs()
  }

  /// 保留をすべて外し、動いているものを終わらせていく。すべての実行が終われば true。
  mutating func finishAll() throws -> Bool {
    for _ in 0..<1000 where !runner.active.runs.isEmpty {
      while let step = held.first {
        try runner.operate(step.run) { try $0.release(step.step) }
        try callJobs()
      }
      finishOne()
      try callJobs()
    }
    return runner.active.runs.isEmpty
  }

  private mutating func finishOne() {
    guard let step = working.randomElement(using: &random) else { return }
    runner.finish(step.run, step.step, Bool.random(using: &random) ? .succeeded : .failed)
  }

  /// 終わった実行も含めた、どれかの実行への操作。できない操作もある。
  private mutating func operate() {
    guard let id = known.randomElement(using: &random) else { return }
    let step = runner[id].definition.steps.randomElement(using: &random)!.id
    let operations: [(inout JobRun) throws -> Void] = [
      { try $0.hold(step) }, { try $0.release(step) }, { try $0.skip(step) },
      { try $0.forceSucceed(step) }, { try $0.rerun() }, { try $0.rerun(from: [step]) },
      { try $0.cancel() },
    ]
    let change = operations.randomElement(using: &random)!
    var run = runner[id]
    guard (try? change(&run)) != nil else { return }
    if runner.active[id] != nil {
      try? runner.operate(id, change)
    } else if !run.isEnded {
      _ = runner.submit(run)
    }
  }

  /// 始まった `subjob` のステップから、ジョブを呼ぶ。
  private mutating func callJobs() throws {
    var calls = runner.started
    while let step = calls.popLast() {
      guard let run = runner.active[step.run], let calling = run.steps[step.step],
        case .subjob(let job, _)? = run.definition.steps.first(where: { $0.id == step.step })?
          .action
      else { continue }
      if let called = calling.calledRun {
        try runner.call(runner[called])
      } else {
        known.append(try runner.call(Self.jobs[job]!, from: step))
      }
      calls += runner.started
    }
  }

  // MARK: 満たすべきこと

  var problem: String? {
    let runs = runner.active.runs
    var begun: [String: Int] = [:]
    var used: [String: Int] = [:]
    for run in runs where run.stage == .begun {
      if run.caller == nil { begun[run.definition.id, default: 0] += 1 }
      for name in takenFromAll(by: run) { used[name, default: 0] += 1 }
    }
    if begun.contains(where: { $1 > Self.limits[$0]! }) { return "多重起動の上限を超えた \(begun)" }
    if used.contains(where: { $1 > Self.capacities[$0]! }) { return "容量を超えた \(used)" }
    if working.isEmpty, !runs.isEmpty, held.isEmpty { return "互いを待って止まった" }
    if ActiveJobRuns(runs.map(Self.rebuilt)) != runner.active { return "保存する値から復元できない" }
    return nil
  }

  /// 全体の容量から確保しているリソース。外側の実行が確保していれば、その分から使うので数えない。
  private func takenFromAll(by run: JobRun) -> [String] {
    var caller = run.caller
    while let step = caller {
      let outside = runner[step.run]
      let calling = outside.definition.steps.first { $0.id == step.step }!
      guard outside.definition.resources.isEmpty, calling.resources.isEmpty else { return [] }
      caller = outside.caller
    }
    guard run.definition.resources.isEmpty else { return Array(run.definition.resources) }
    return run.definition.steps.filter { isWorking(run, $0) }.flatMap(\.resources)
  }

  private func isWorking(_ run: JobRun, _ step: JobStep) -> Bool {
    [.running, .waitingInput].contains(run.steps[step.id]?.status)
  }

  /// 動いているステップ。呼ばれた実行の終わりを待つだけのステップは含まない。
  private var working: [StepAddress] {
    steps { run, step in
      if case .subjob = step.action { return false }
      return isWorking(run, step)
    }
  }

  private var held: [StepAddress] { steps { $0.steps[$1.id]?.status == .held } }

  private func steps(where matches: (JobRun, JobStep) -> Bool) -> [StepAddress] {
    runner.active.runs.flatMap { run in
      run.definition.steps.filter { matches(run, $0) }
        .map { StepAddress(run: run.id, step: $0.id) }
    }
  }

  /// 保存する値から作り直した実行。
  private static func rebuilt(_ run: JobRun) -> JobRun {
    JobRun(
      id: run.id, workspace: run.workspace, definition: run.definition, caller: run.caller,
      inputs: run.inputs, stage: run.stage,
      steps: run.steps.mapValues {
        StepRun(
          state: $0.state, mark: $0.mark, reason: $0.reason, isForced: $0.isForced,
          calledRun: $0.calledRun)
      }, cancelRequested: run.cancelRequested, reason: run.reason)
  }
}

/// シードから決まる乱数（SplitMix64）。失敗を再現できる。
private struct SeededRandom: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var bits = state
    bits = (bits ^ (bits >> 30)) &* 0xBF58_476D_1CE4_E5B9
    bits = (bits ^ (bits >> 27)) &* 0x94D0_49BB_1331_11EB
    return bits ^ (bits >> 31)
  }
}
