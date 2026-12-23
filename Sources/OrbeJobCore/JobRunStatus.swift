import Foundation

/// 実行とステップの状態。
public enum JobRunStatus: String, Sendable {
  /// 先行ステップの終わりを待っている。ステップだけが取る。
  case planned
  case held
  /// 前の実行の終わりか、リソースの空きを待っている。
  case queued
  case running, waitingInput
  case succeeded, failed, skipped, cancelled
}

/// 今の状態ではできない操作。
public struct JobOperationError: Error, Equatable, Sendable {
  public let reason: String

  public init(reason: String) { self.reason = reason }
}

/// ある実行の、1 つのステップ。
public struct StepAddress: Hashable, Sendable {
  public let run: UUID
  public let step: String

  public init(run: UUID, step: String) {
    self.run = run
    self.step = step
  }
}
