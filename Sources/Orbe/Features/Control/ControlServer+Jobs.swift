import Foundation
import OrbeJobCore

/// ジョブ基盤が応える動詞の、待ち合わせと、エラーと値の変換。
extension ControlServer {
  /// ジョブ基盤が使えるようになるのを待ち、main で `body` を呼んで、結果を返す。`body` が nil を返したら、応答は `body` が後で書く。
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

  /// `missing` は、宛先が無いときのメッセージの主語。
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
  /// 応答に載せる形。数は `NSDecimalNumber` にする。`Double` にすると、書き出しで小数が変わる。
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
