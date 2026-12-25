import Foundation
import OrbeJobCore

extension ControlServer {
  func withJobs(
    id: Any?, conn: Connection, missing: String,
    _ body: @escaping @MainActor (JobRunner) throws -> [String: Any]?
  ) {
    let respond = { (result: Result<Any, ControlError>) in
      self.queue.async { conn.respond(id: id, result: result) }
    }
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        guard let jobs = self.jobs else {
          return respond(
            .failure(ControlError(code: -32000, message: "jobs are unavailable")))
        }
        jobs.whenReady {
          MainActor.assumeIsolated {
            do {
              if let result = try body(jobs) { respond(.success(result)) }
            } catch { respond(.failure(Self.jobError(error, missing: missing))) }
          }
        }
      }
    }
  }

  static func jobError(_ error: Error, missing: String) -> ControlError {
    switch error {
    case let error as ControlError: error
    case let error as JobDefinitionError: ControlError(code: -32602, message: error.message)
    case JobStoreError.notFound: ControlError(code: -32004, message: "\(missing) not found")
    case is JobWorkspaceMissing: ControlError(code: -32004, message: "workspace not found")
    case JobStoreError.versionMismatch:
      ControlError(code: -32009, message: "version mismatch: \(error)")
    case let error as JobBundleConflict:
      ControlError(
        code: -32009,
        message: (["registered with different content"] + error.items).joined(separator: "\n"))
    case let error as JobOperationError: ControlError(code: -32000, message: error.reason)
    case let error as UnreadableContent: ControlError(code: -32000, message: error.reason)
    default: ControlError(code: -32000, message: "\(error)")
    }
  }
}

extension JSONValue {
  var controlValue: Any {
    switch self {
    case .null: NSNull()
    case .bool(let value): value
    case .number(let value): NSDecimalNumber(decimal: value)
    case .string(let value): value
    case .array(let items): items.map(\.controlValue)
    case .object(let fields): fields.mapValues(\.controlValue)
    }
  }
}
