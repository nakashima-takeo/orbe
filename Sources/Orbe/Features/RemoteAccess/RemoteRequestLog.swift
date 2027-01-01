import Foundation
import os

struct RemoteRequestKey: Hashable, Codable {
  let deviceKey: Data
  let requestId: UUID
}

@MainActor
final class RemoteRequestLog {
  struct Started<Reply: Codable & Sendable> {
    let ifInterrupted: Reply
    let finish: @MainActor (_ save: @escaping @MainActor (Reply) -> Void) async -> Reply
  }

  private struct Entry: Codable {
    let key: RemoteRequestKey
    let verb: String
    var reply: Data
  }

  static let fileName = "remote-requests.json"
  private static let limit = 200

  private let url: URL
  private var entries: [Entry]
  private var running: [RemoteRequestKey: Task<Data?, Never>] = [:]

  init(directory: URL) {
    url = directory.appendingPathComponent(Self.fileName)
    entries =
      (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))) ?? []
  }

  func run<Reply: Codable & Sendable>(
    _ key: RemoteRequestKey, verb: String, ifInterrupted: Reply,
    start: @MainActor () throws(ControlError) -> Started<Reply>
  ) async -> Result<Reply, ControlError> {
    do throws(ControlError) {
      let entry: Entry
      if let known = entries.first(where: { $0.key == key }) {
        entry = known
      } else {
        entry = try begin(key, verb: verb, ifInterrupted: ifInterrupted, start: start)
      }
      guard entry.verb == verb else {
        throw ControlError(
          code: -32602, message: "invalid requestId: already used by \(entry.verb)")
      }
      let reply = await running[key]?.value ?? entry.reply
      return .success(try Self.decode(reply))
    } catch {
      return .failure(error)
    }
  }

  func forget(_ deviceKey: Data) {
    entries.removeAll { $0.key.deviceKey == deviceKey }
    saveOrLog()
  }

  private func begin<Reply: Codable & Sendable>(
    _ key: RemoteRequestKey, verb: String, ifInterrupted: Reply,
    start: @MainActor () throws(ControlError) -> Started<Reply>
  ) throws(ControlError) -> Entry {
    let entry = try add(key, verb: verb, reply: ifInterrupted)
    let started: Started<Reply>
    do throws(ControlError) {
      started = try start()
    } catch {
      entries.removeAll { $0.key == key }
      saveOrLog()
      throw error
    }
    running[key] = Task {
      let reply = await started.finish { self.record($0, for: key) }
      running[key] = nil
      return record(reply, for: key)
    }
    record(started.ifInterrupted, for: key)
    return entry
  }

  private func add(
    _ key: RemoteRequestKey, verb: String, reply: some Encodable
  ) throws(ControlError) -> Entry {
    do {
      let entry = Entry(key: key, verb: verb, reply: try JSONEncoder().encode(reply))
      entries.append(entry)
      try save()
      return entry
    } catch {
      entries.removeAll { $0.key == key }
      throw ControlError(code: -32000, message: "cannot save: \(error.localizedDescription)")
    }
  }

  @discardableResult
  private func record(_ reply: some Encodable, for key: RemoteRequestKey) -> Data? {
    guard let data = try? JSONEncoder().encode(reply) else { return nil }
    if let index = entries.firstIndex(where: { $0.key == key }) {
      var entry = entries.remove(at: index)
      entry.reply = data
      entries.append(entry)
      removeOldest()
      saveOrLog()
    }
    return data
  }

  private func removeOldest() {
    let finished = entries.map(\.key).filter { running[$0] == nil }
    let oldest = Set(finished.dropLast(Self.limit))
    entries.removeAll { oldest.contains($0.key) }
  }

  private func save() throws {
    try JSONEncoder().encode(entries).write(to: url, options: .atomic)
  }

  private func saveOrLog() {
    do { try save() } catch {
      Log.remote.error(
        """
        cannot save the requests: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
  }

  private static func decode<Reply: Decodable>(_ data: Data) throws(ControlError) -> Reply {
    do { return try JSONDecoder().decode(Reply.self, from: data) } catch {
      throw ControlError(code: -32000, message: "cannot read the saved reply")
    }
  }
}
