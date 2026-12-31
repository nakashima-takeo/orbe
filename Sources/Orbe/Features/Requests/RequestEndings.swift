import Foundation
import OrbeRemoteWire

enum RequestEnding: Equatable, Sendable {
  case answered
  case agentEnded
  case closed
}

struct RequestEndings {
  static let capacity = 1_000

  struct AcceptedAnswer: Equatable {
    let deviceKey: Data
    let answer: RemoteRequestAnswer
  }

  private struct Record {
    let ending: RequestEnding
    var accepted: AcceptedAnswer?
  }

  private var records: [String: Record] = [:]
  private var oldestFirst: [String] = []

  mutating func record(_ ids: [String], _ ending: RequestEnding) {
    for id in ids where records[id] == nil { insert(Record(ending: ending), for: id) }
  }

  mutating func accept(_ accepted: AcceptedAnswer) {
    insert(Record(ending: .answered, accepted: accepted), for: accepted.answer.requestId)
  }

  func isRecorded(_ id: String) -> Bool { records[id] != nil }

  func outcome(of answer: AcceptedAnswer) -> RemoteAnswerOutcome? {
    guard let record = records[answer.answer.requestId] else { return nil }
    if record.accepted == answer { return .accepted }
    return switch record.ending {
    case .answered: .alreadyAnswered
    case .agentEnded: .notDelivered(.agentEnded)
    case .closed: .notDelivered(.closed)
    }
  }

  private mutating func insert(_ record: Record, for id: String) {
    if records.updateValue(record, forKey: id) == nil { oldestFirst.append(id) }
    if oldestFirst.count > Self.capacity { records[oldestFirst.removeFirst()] = nil }
  }
}
