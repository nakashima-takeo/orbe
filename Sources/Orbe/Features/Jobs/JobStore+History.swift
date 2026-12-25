import Foundation
import OrbeJobCore

struct RunSummary: Equatable {
  let id: UUID
  let job: JobKey
  let status: JobRunStatus
  let reason: String?
  let triggerID: String
  let triggerKind: String
  let acceptedAt: Date
  let startedAt: Date?
  let endedAt: Date?
  let isCarriedOver: Bool
}

struct RunPage: Equatable {
  let runs: [RunSummary]
  let next: Int?
}

struct RunDetail: Equatable {
  let summary: RunSummary
  let caller: StepAddress?
  let directory: String?
  let worktree: JobWorktree?
  let cancelRequested: Bool
  let artifacts: String
  let params: [String: JSONValue]
  let payload: JSONValue?
  let content: Result<JobRun, UnreadableContent>
  let openConversations: [String: UUID]
}

struct RunLogRange: Equatable {
  let step: String?
  let attempt: Int?
  let tailBytes: Int
}

struct RunLog: Equatable {
  var attempts: [LoggedAttempt]
  let isTruncated: Bool
}

struct LoggedAttempt: Equatable {
  let step: String
  let number: Int
  let startedAt: Date
  let endedAt: Date?
  let succeeded: Bool?
  let reason: String?
  let exitCode: Int?
  let conversation: UUID?
  var output: OutputTail?
  var errorOutput: OutputTail?
  let json: JSONValue?
  let jsonBytes: Int?
}

struct StepConversation: Equatable {
  let step: StepAddress
  let id: UUID
  let workspace: UUID
  let hasFailed: Bool
}

struct OutputTail: Equatable {
  let text: String
  let savedBytes: Int
  let isTruncated: Bool

  init(_ tail: Data, savedBytes: Int, isTruncated: Bool) {
    let bytes = tail.count < savedBytes ? tail.drop { $0 & 0xC0 == 0x80 } : tail[...]
    // swiftlint:disable:next optional_data_string_conversion
    text = String(decoding: bytes, as: UTF8.self)
    self.savedBytes = savedBytes
    self.isTruncated = isTruncated || tail.count < savedBytes
  }

  init(_ output: StepOutput, bytes: Int) {
    let saved = Data(output.text.utf8)
    self.init(saved.suffix(bytes), savedBytes: saved.count, isTruncated: output.isTruncated)
  }
}

extension JobStore {
  func history(in scope: JobScope, before: Int?, limit: Int) throws -> RunPage {
    try perform { try $0.history(in: scope, before: before, limit: limit) }
  }

  func detail(of run: UUID) throws -> RunDetail {
    try perform { database in
      guard let detail = try database.detail(of: run) else { throw JobStoreError.notFound }
      return detail
    }
  }

  func log(of run: UUID, _ range: RunLogRange) throws -> RunLog {
    try perform { database in
      try database.requireStep(range.step, of: run)
      if let step = range.step, let attempt = range.attempt {
        let kept = try database.attemptNumbers(of: StepAddress(run: run, step: step))
        try Self.require(attempt, of: step, in: kept)
      }
      return try database.log(of: run, range)
    }
  }

  func conversations(of run: UUID, step: String?) throws -> [StepConversation] {
    try perform { database in
      try database.requireStep(step, of: run)
      return try database.conversations(of: run, step: step)
    }
  }

  private static func require(
    _ attempt: Int, of step: String, in kept: ClosedRange<Int>?
  ) throws {
    if let kept, kept.contains(attempt) { return }
    if let kept, (1..<kept.lowerBound).contains(attempt) {
      throw JobStoreError.failed("attempt \(attempt) of step \"\(step)\" is no longer kept")
    }
    throw JobStoreError.failed("unknown attempt \(attempt) of step \"\(step)\"")
  }
}
