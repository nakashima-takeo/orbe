import Darwin
import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 製品の `JobRunner` を、テストごとの空のジョブ DB と、本物のコマンドで動かす足場。
extension JobRunnerTests {
  /// 開いて、操作できるようになるまで待つ。`isTimed` なら、ステップの時間と停止の猶予は、`clock` を進めたときにだけ経つ。
  func openRunner(isTimed: Bool = false, now: @escaping () -> Date = { Date() }) {
    launchRunner(clock: isTimed ? timers.clock : .uptime, now: now)
    awaitReady()
  }

  func awaitReady() {
    var isReady = false
    runner.whenReady { isReady = true }
    pumpMain(until: { isReady }, "ジョブを操作できるようにならない")
    XCTAssertEqual(runner.phase, .ready)
  }

  /// 操作できるようになるのを待たずに返る。
  func launchRunner(clock: TimerClock = .uptime, now: @escaping () -> Date = { Date() }) {
    runners.append(
      JobRunner(
        now: now, clock: clock,
        localTimeZone: { [unowned self] in localTimeZone }, extensionCatalog: { _ in nil },
        workspaceFolder: { [unowned self] in folders[$0] },
        windowUsage: { [unowned self] in windowUsage }, harness: JobConversations(harness),
        beginActivity: { [unowned self] in
          let begun = NSObject()
          activity = begun
          return begun
        }))
  }

  static func fakeHarness() -> HarnessRuntime {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    useFakeCLIs(in: runtime)
    return runtime
  }

  /// どの CLI も、偽の CLI にする。受け取った環境変数を `agent-env.json` に残す。
  static func useFakeCLIs(in runtime: HarnessRuntime) {
    let settings = fakeHarnessSettings()
    runtime.effectiveSettingsForWorkspace = { _ in settings }
  }

  static func useFakeCLIs(in window: WindowController) {
    let settings = fakeHarnessSettings()
    for key in HarnessAgentKind.allCases.map(SettingKeys.harnessAdapterCommand) {
      window.settingsStore.applyGlobal(SettingChange(key, settings[key]))
    }
  }

  /// `kinds` だけを、偽の CLI にした設定。
  static func fakeHarnessSettings(
    _ kinds: [HarnessAgentKind] = HarnessAgentKind.allCases, options: String = ""
  ) -> EffectiveSettings {
    var layer = SettingsLayer()
    for kind in kinds {
      layer[SettingKeys.harnessAdapterCommand(for: kind)] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(kind.rawValue)"
        + " --dump-env '\(TestScratch.caseDir.appendingPathComponent("agent-env.json").path)'"
        + options
    }
    return EffectiveSettings(layer)
  }

  /// 動いているコマンドを残して、Orbe が強制終了したことにする。閉じた `runner` は、このプロセスの中で、残ったグループの記録を更新し続ける。
  /// 次に開く側へは、この時点の保存データのコピーを渡す。
  func crash() throws {
    runner.close()
    let copy = TestScratch.caseDir.appendingPathComponent("jobs-\(runners.count)")
    try FileManager.default.copyItem(at: jobsFolder(), to: copy)
    JobStore.folderOverride = copy
  }

  /// 登録する。登録済みなら、書き換える。
  func register(
    _ id: String, _ fields: JobFields = [:], steps: [JobFields], in workspace: UUID = workspace
  ) throws {
    let definition = try JobStoreTests.define(id, fields, steps: steps)
    let current = try runner.store.job(JobKey(workspace: workspace, id: id))?.version
    _ = try runner.setJob(definition, in: workspace, basedOn: current)
  }

  /// 検査を通さずに登録する。登録した後に指していたものが無くなった定義の代わりにする。
  func registerUnchecked(_ id: String, _ fields: JobFields = [:], steps: [JobFields]) throws {
    _ = try runner.store.setJob(
      JobStoreTests.define(id, fields, steps: steps), in: Self.workspace, basedOn: nil,
      now: runner.currentTime())
  }

  nonisolated static func shell(
    _ id: String, _ script: String, _ fields: JobFields = [:]
  ) -> JobFields {
    JobStoreTests.command(id, fields.merging(["shell": script]) { $1 })
  }

  nonisolated static func subjob(
    _ id: String, _ job: String, _ fields: JobFields = [:]
  ) -> JobFields {
    ["id": id, "kind": "subjob", "job": job].merging(fields) { $1 }
  }

  /// すべてのジョブの、今から `period` の間の予定。
  func listed(within period: TimeInterval = 7 * 24 * 3600) throws -> [ListedPlannedRun] {
    try runner.plannedRuns(in: .all, within: period, limit: 1000).runs
  }

  func start(_ job: String, _ params: [String: JSONValue] = [:]) throws -> UUID {
    try runner.start(JobKey(workspace: Self.workspace, id: job), params: params)
  }

  /// 保存されている実行。
  func stored(
    _ run: UUID, file: StaticString = #filePath, line: UInt = #line
  ) throws -> JobRun {
    try XCTUnwrap(runner.store.run(run), "実行が無い", file: file, line: line).run.get()
  }

  /// 終わって保存されるまで待って返す。
  func ended(
    _ run: UUID, file: StaticString = #filePath, line: UInt = #line
  ) throws -> JobRun {
    pumpMain(
      until: { (try? runner.store.run(run))?.endedAt != nil }, timeout: 20, "実行が終わらない",
      file: file, line: line)
    return try stored(run, file: file, line: line)
  }

  /// 履歴ごと消えるまで待つ。
  func assertRemoved(_ run: UUID, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(
      until: { (try? runner.store.unfinishedRuns().readable.contains { $0.id == run }) == false },
      "実行が終わらない", file: file, line: line)
    XCTAssertNil(try runner.store.run(run), "履歴が残っている", file: file, line: line)
  }

  func attempts(_ run: UUID, _ step: String = "a") throws -> [StepAttempt] {
    try runner.store.attempts(of: StepAddress(run: run, step: step))
  }

  func path(_ name: String) -> String { TestScratch.caseDir.appendingPathComponent(name).path }

  func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: path(name)) }

  func awaitFile(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(until: { exists(name) }, timeout: 20, "\(name) が現れない", file: file, line: line)
  }

  /// `expression` の値を `name` に書く、シェルの文。書き終えてから名前を付けるので、現れた時点で中身を読める。
  func record(_ expression: String, in name: String) -> String {
    "echo \(expression) > '\(path(name)).tmp'; mv '\(path(name)).tmp' '\(path(name))'"
  }

  func pid(in name: String) throws -> pid_t {
    let text = try String(contentsOfFile: path(name), encoding: .utf8)
    return try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
  }

  /// 終わって、回収されるまで待つ。
  func assertGone(_ pid: pid_t, file: StaticString = #filePath, line: UInt = #line) {
    pumpMain(
      until: { kill(pid, 0) == -1 && errno == ESRCH }, "プロセスが残っている", file: file, line: line)
  }

  /// 運転中の DB を直に書き換える。
  func execute(_ sql: String) throws { try runner.store.perform { try $0.db.exec(sql) } }

  /// 実行のフォルダも、監視コマンドの確認のフォルダも、作れないようにする。
  func blockRunFolders() throws {
    let folder = try jobsFolder().appendingPathComponent("runs")
    try? FileManager.default.removeItem(at: folder)
    try "".write(to: folder, atomically: true, encoding: .utf8)
  }

  /// 実行の保存が失敗し続けるようにする。
  func blockSaving() throws {
    for (event, table) in Self.savingEvents {
      try execute(
        "CREATE TRIGGER \(event)_\(table) BEFORE \(event) ON \(table)"
          + " BEGIN SELECT RAISE(ABORT, 'full'); END")
    }
  }

  func unblockSaving() throws {
    for (event, table) in Self.savingEvents { try execute("DROP TRIGGER \(event)_\(table)") }
  }

  private static var savingEvents: [(String, String)] {
    ["INSERT", "UPDATE"].flatMap { event in ["runs", "step_attempts"].map { (event, $0) } }
  }
}

/// 予定のきっかけと、予定で起動した実行。時刻は 2027-01-15（金）の UTC で書く。
extension JobRunnerTests {
  /// "HH:mm"。
  static func at(_ time: String) -> Date {
    let parts = time.split(separator: ":").compactMap { Double($0) }
    return JobStoreTests.hours(parts[0] - 8 + parts[1] / 60)
  }

  /// `from`（"HH:mm"）から 1 時間おきに起動するきっかけ。
  static func hourly(
    _ id: String = "hourly", from: String = "00:00", misfire: String = "coalesceLatest",
    calendar: String? = nil
  ) -> JobFields {
    let trigger: JobFields = [
      "id": id, "kind": "schedule", "misfire": ["kind": misfire],
      "rule": ["kind": "interval", "minutes": 60, "from": "2027-01-15T\(from):00Z"],
    ]
    return trigger.merging(calendar.map { ["calendar": $0] } ?? [:]) { $1 }
  }

  func planned(
    _ job: String, _ time: String, trigger: String = "hourly"
  ) -> PlannedRunKey {
    PlannedRunKey(
      trigger: TriggerAddress(job: JobStoreTests.key(job), trigger: trigger),
      scheduledAt: Self.at(time))
  }

  /// 予定で起動した実行の、きっかけの ID・元の予定日時の時刻・状態。受け付けた順に並ぶ。
  func history(_ job: String) throws -> [String] {
    let runs = try runner.store.perform {
      try $0.db.select(
        "SELECT id FROM runs WHERE job_id = ?1 AND trigger_kind = 'schedule' ORDER BY position",
        [.text(job)]
      ) { try $0.requiredUUID(at: 0) }
    }
    return try runs.map {
      let run = try stored($0)
      guard case .object(let payload) = run.inputs.payload,
        case .string(let date) = payload["scheduledAt"]
      else { return "予定日時が無い" }
      let time = date.dropFirst("2027-01-15T".count)
      return "\(run.inputs.triggerID) \(time.prefix(5))\(time.dropFirst(8)) \(run.status)"
    }
  }

  /// 起動した実行がすべて終わるまで待って返す。
  func settledHistory(_ job: String) throws -> [String] {
    pumpMain(until: { (try? runner.store.unfinishedRuns().readable.isEmpty) == true }, "実行が終わらない")
    return try history(job)
  }
}

extension JobRun {
  /// 終わったステップの結果。
  func result(_ step: String) -> JobValues.StepResult? {
    if case .ended(let result) = steps[step]?.state { result } else { nil }
  }

  var statuses: [String: JobRunStatus] { steps.mapValues(\.status) }
}

extension JobRunner {
  /// 閉じてから、動いているコマンドと会話と監視コマンドと、作業場の作成を止める。`close()` は、止めずに次の起動へ残す。
  func closeAndStop() {
    close()
    for step in [StepAddress](commands.keys) + conversations.map(\.address) { stop(step) }
    for check in checks.values { stop(check) }
    for run in creations.keys { stopCreatingWorktree(of: run) }
  }
}
