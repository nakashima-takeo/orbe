import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブの動詞の、正しい params の一式と、その宛先。
extension ControlWireTests {
  /// 登録する動詞には、呼ぶたびに新しい ID を渡す。ほかの動詞の宛先は、`registerJobTargets` が登録する。
  var jobRequests: [(method: String, params: [String: Any])] {
    let ws = Self.workspace
    let target = Self.jobTarget
    return [
      ("job_guide", [:]),
      ("calendar_list", ["calendarId": target]),
      ("calendar_set", ["definition": ["id": UUID().uuidString]]),
      ("calendar_delete", ["calendarId": target]),
      ("job_resource_list", [:]),
      ("job_resource_set", ["name": UUID().uuidString, "capacity": 2]),
      ("job_resource_delete", ["name": target]),
      ("job_list", ["workspaceId": ws]),
      ("job_get", ["workspaceId": ws, "jobId": target]),
      ("job_set", ["workspaceId": ws, "definition": Self.job(UUID().uuidString)]),
      ("job_dry_run", ["workspaceId": ws, "definition": Self.job(target), "days": 7]),
      ("job_operate", ["workspaceId": ws, "jobId": target, "action": "enable"]),
      ("job_export", ["workspaceId": ws]),
      ("job_import", ["workspaceId": ws, "bundle": ["jobs": []]]),
    ]
  }

  private static let jobTarget = "target"

  private static func job(_ id: String) -> [String: Any] {
    ["id": id, "steps": [["id": "a", "kind": "command", "shell": "true"]]]
  }

  /// `validRequests` のジョブの動詞の宛先を登録する。
  func registerJobTargets(on wire: ControlWire) {
    let target = Self.jobTarget
    for (method, params) in [
      ("calendar_set", ["definition": ["id": target]]),
      ("job_resource_set", ["name": target, "capacity": 1]),
      ("job_set", ["workspaceId": Self.workspace, "definition": Self.job(target)]),
    ] as [(String, [String: Any])] {
      XCTAssertNil(wire.request(id: 0, method: method, params: params)?["error"], method)
    }
  }

  /// ステップ `a` が失敗して終わった実行。
  private static let failedRun = "0B4C5E9A-3F0E-4C1D-9B52-6E1F6D1C0A01"
  /// ステップ `a` を保留して止まっている実行。
  private static let heldRun = "0B4C5E9A-3F0E-4C1D-9B52-6E1F6D1C0A02"
  /// `heldRun` の終わりを待っている実行。
  private static let queuedRun = "0B4C5E9A-3F0E-4C1D-9B52-6E1F6D1C0A03"

  var jobRunRequests: [(method: String, params: [String: Any])] {
    let job: [String: Any] = ["workspaceId": Self.workspace, "jobId": "job"]
    func with(_ more: [String: Any]) -> [String: Any] { job.merging(more) { $1 } }
    return [
      ("job_plan_list", job),
      (
        "job_plan_operate",
        with(["triggerId": "hourly", "scheduledAt": "2126-01-01T00:00:00Z", "action": "hold"])
      ),
      (
        "job_plan_reschedule",
        with([
          "triggerId": "hourly", "scheduledAt": "2126-01-01T01:00:00Z",
          "startsAt": "2126-01-01T01:30:00Z",
        ])
      ),
      ("job_start", with(["params": ["name": "x"]])),
      ("job_emit", ["workspaceId": Self.workspace, "event": "pushed", "payload": ["n": 1]]),
      ("job_run_list", job),
      ("job_run_get", ["runId": Self.heldRun, "full": true]),
      ("job_run_wait", ["runId": Self.failedRun, "timeoutMs": 10]),
      ("job_run_log", ["runId": Self.failedRun, "stepId": "a"]),
      ("job_open_conversation", ["runId": Self.failedRun, "stepId": "a"]),
      ("job_step_operate", ["runId": Self.heldRun, "stepId": "b", "action": "hold"]),
      ("job_rerun", ["runId": Self.failedRun, "stepIds": ["a"]]),
      ("job_cancel", ["runId": Self.queuedRun]),
    ]
  }

  var requiredJobRunParams: [RequiredParam] {
    [
      ("job_plan_operate", ["workspaceId", "jobId", "triggerId", "scheduledAt", "action"]),
      ("job_plan_reschedule", ["workspaceId", "jobId", "triggerId", "scheduledAt", "startsAt"]),
      ("job_start", ["workspaceId", "jobId"]),
      ("job_emit", ["workspaceId", "event"]),
      ("job_run_get", ["runId"]),
      ("job_run_wait", ["runId"]),
      ("job_run_log", ["runId"]),
      ("job_open_conversation", ["runId"]),
      ("job_step_operate", ["runId", "stepId", "action"]),
      ("job_rerun", ["runId"]),
      ("job_cancel", ["runId"]),
    ].flatMap { method, keys in
      keys.map { RequiredParam(method: method, key: $0, code: -32602) }
    }
  }

  /// `jobRunRequests` の宛先を、ジョブ DB に書く。`startWire` より先に呼ぶ。保留した実行が順番を塞ぐので、コマンドは 1 つも動かない。
  func storeJobs() throws {
    try MainActor.assumeIsolated {
      let store = JobStore.open(now: Date())
      defer { store.close() }
      pumpMain(until: { store.isAvailable }, "ジョブ DB が開かない")
      let rule: JobFields = ["kind": "interval", "minutes": 60, "from": "2026-01-01T00:00:00Z"]
      let definition = try JobStoreTests.define(
        "job",
        [
          "params": ["name": ["default": ""]], "concurrency": ["kind": "queue"],
          "triggers": [["id": "hourly", "kind": "schedule", "rule": rule]],
        ],
        steps: [JobStoreTests.command("a"), JobStoreTests.command("b", ["dependsOn": ["a"]])])
      _ = try store.setJob(
        definition, in: FakeControlTarget.workspaceId, basedOn: nil, now: Date())
      func run(_ id: String, _ stage: JobRun.Stage, _ steps: [String: StepRun]) throws -> JobRun {
        JobRun(
          id: try XCTUnwrap(UUID(uuidString: id)), workspace: FakeControlTarget.workspaceId,
          definition: definition,
          inputs: JobValues(params: ["name": .string("x")], triggerKind: .manual), stage: stage,
          steps: steps)
      }
      let failed = [
        "a": StepRun(state: .ended(.init(status: .failed))),
        "b": StepRun(state: .ended(.init(status: .skipped))),
      ]
      let runs = [
        try run(Self.failedRun, .begun, failed),
        try run(Self.heldRun, .begun, ["a": StepRun(mark: .hold)]),
        try run(Self.queuedRun, .waiting(since: Date()), [:]),
      ]
      try store.save(JobStateChanges(runs: runs), now: Date())
    }
  }
}
