import Foundation
import OrbeJobCore

/// 人の操作。今の状態ではできないときは、`JobOperationError` を投げる。
extension JobRunner {
  /// ジョブを起動し、実行の ID を返す。無効にしたジョブも起動できる。
  func start(_ job: JobKey, params: [String: JSONValue] = [:]) throws -> UUID {
    try prepareForOperation()
    guard let stored = try store.job(job) else { throw JobStoreError.notFound }
    let definition = try stored.definition.get()
    let id = UUID()
    let inputs = JobValues(
      params: try definition.resolveParams(params), triggerKind: .manual,
      artifacts: try store.artifacts(of: id).path)
    try submit(
      JobRun(id: id, workspace: job.workspace, definition: definition, inputs: inputs))
    return id
  }

  private func submit(_ run: JobRun) throws {
    guard workspaceFolder(run.workspace) != nil else {
      throw JobOperationError(reason: "the workspace no longer exists")
    }
    try perform { runs in
      guard runs.submit(run) else {
        throw JobOperationError(reason: "the previous run has not ended")
      }
    }
  }

  func hold(_ step: StepAddress) throws { try update(step.run) { try $0.hold(step.step) } }

  func skip(_ step: StepAddress) throws { try update(step.run) { try $0.skip(step.step) } }

  func release(_ step: StepAddress) throws { try update(step.run) { try $0.release(step.step) } }

  private func update(_ run: UUID, _ change: (inout JobRun) throws -> Void) throws {
    try prepareForOperation()
    try requireActive(run)
    try perform { try $0.update(run, change) }
  }

  private func requireActive(_ run: UUID) throws {
    guard runs[run] == nil else { return }
    guard try store.run(run) != nil else { throw JobStoreError.notFound }
    throw JobOperationError(reason: "the run has already ended")
  }

  /// 保存できなくても中断する。保存できないときに拒否すると、ディスクを埋めているジョブを止められない。
  func cancel(_ run: UUID, reason: String? = nil) throws {
    try requireReady()
    try requireActive(run)
    advance { $0.update(run) { try? $0.cancel(reason: reason) } }
  }

  /// 強制正常。戻り値は、未着手に戻したステップ。
  func forceSucceed(_ step: StepAddress) throws -> [String] {
    try resume(step.run) { try $0.forceSucceed(step.step) }
  }

  /// 途中からのやり直し。戻り値は、未着手に戻したステップ。
  func rerun(_ run: UUID, from steps: Set<String>? = nil) throws -> [String] {
    try resume(run) { try $0.rerun(from: steps) }
  }

  /// 終わった実行にもできる操作。終わっていた実行は、続きがあれば、受け付けからやり直す。
  private func resume(
    _ id: UUID, _ operation: (inout JobRun) throws -> [String]
  ) throws -> [String] {
    try prepareForOperation()
    var reset: [String] = []
    guard runs[id] == nil else {
      try perform { try $0.update(id) { reset = try operation(&$0) } }
      return reset
    }
    guard let stored = try store.run(id) else { throw JobStoreError.notFound }
    var run = try stored.run.get()
    reset = try operation(&run)
    if run.isEnded { try save(runs, ended: [run]) } else { try submit(run) }
    return reset
  }

  /// ジョブを履歴ごと消し、単独で起動した実行を中断する。ほかのジョブから呼ばれた実行は、呼んだ実行の一部なので続ける。
  func delete(_ job: JobKey) throws -> Bool {
    try requireReady()
    let isDeleted = try store.deleteJob(job, now: now())
    advance { runs in
      runs.cancel(reason: "the job was deleted") { $0.caller == nil && $0.job == job }
    }
    return isDeleted
  }
}
