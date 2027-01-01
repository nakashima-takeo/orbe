import Foundation
import OrbeRemoteWire
import os

struct RemoteRequestKey: Hashable, Codable {
  let deviceKey: Data
  let requestId: UUID
}

@MainActor
final class RemoteRequestLog {
  struct Started<Reply: Codable & Sendable> {
    let ifInterrupted: Reply
    let finish: @MainActor (_ progress: Progress<Reply>) async -> Reply
  }

  struct Progress<Reply> {
    let save: @MainActor (Reply) -> Void
    let setTitle: @MainActor (String) -> Void
    let confirmStart: @MainActor () -> Void
  }

  struct Entry: Codable {
    let key: RemoteRequestKey
    let verb: String
    var reply: Data
    var start: Start?
  }

  static let fileName = "remote-requests.json"
  private static let replyLimit = 200
  private static let endedStartLimit = 20

  var onChange: () -> Void = {}
  let prompts: RemoteStartPrompts
  private let url: URL
  private let date: () -> Date
  private(set) var entries: [Entry] { didSet { onChange() } }
  private var running: [RemoteRequestKey: Task<Data?, Never>] = [:]

  init(directory: URL, date: @escaping () -> Date = Date.init) {
    url = directory.appendingPathComponent(Self.fileName)
    prompts = RemoteStartPrompts(directory: directory)
    self.date = date
    entries =
      (try? JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))) ?? []
    prompts.removeAll(except: startIds)
  }

  func run<Reply: Codable & Sendable>(
    _ key: RemoteRequestKey, verb: String, ifInterrupted: Reply,
    conversation: StartConversationRequest? = nil,
    start: @MainActor () throws(ControlError) -> Started<Reply>
  ) async -> Result<Reply, ControlError> {
    do throws(ControlError) {
      let entry: Entry
      if let known = entries.first(where: { $0.key == key }) {
        entry = known
      } else {
        entry = try add(key, verb: verb, reply: ifInterrupted, conversation: conversation)
        try begin(key, start: start)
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

  func isRunning(_ key: RemoteRequestKey) -> Bool { running[key] != nil }

  func change(_ key: RemoteRequestKey, _ change: (inout Entry) -> Void) {
    guard let index = entries.firstIndex(where: { $0.key == key }) else { return }
    change(&entries[index])
    saveOrLog()
  }

  func forget(_ deviceKey: Data) {
    entries.removeAll { $0.key.deviceKey == deviceKey && $0.start == nil }
    saveOrLog()
  }

  func forgetAll() {
    guard !entries.isEmpty else { return }
    entries = []
    saveOrLog()
  }

  private func begin<Reply: Codable & Sendable>(
    _ key: RemoteRequestKey, start: @MainActor () throws(ControlError) -> Started<Reply>
  ) throws(ControlError) {
    let started: Started<Reply>
    do throws(ControlError) {
      started = try start()
    } catch {
      entries.removeAll { $0.key == key }
      saveOrLog()
      throw error
    }
    let progress = Progress<Reply>(
      save: { self.record($0, for: key) },
      setTitle: { title in self.change(key) { $0.start?.title = title } },
      confirmStart: { self.change(key) { $0.start = nil } })
    running[key] = Task {
      let reply = await started.finish(progress)
      running[key] = nil
      return record(reply, for: key)
    }
    record(started.ifInterrupted, for: key)
  }

  private func add(
    _ key: RemoteRequestKey, verb: String, reply: some Encodable,
    conversation: StartConversationRequest?
  ) throws(ControlError) -> Entry {
    guard conversation == nil || !startIds.contains(key.requestId) else {
      throw ControlError(
        code: -32602, message: "invalid requestId: already used by another device")
    }
    do {
      if let conversation { try prompts.save(conversation.prompt, of: key.requestId) }
      let entry = Entry(
        key: key, verb: verb, reply: try JSONEncoder().encode(reply),
        start: conversation.map { Start($0, at: date()) })
      entries.append(entry)
      try save()
      return entry
    } catch {
      entries.removeAll { $0.key == key }
      prompts.removeAll(except: startIds)
      throw ControlError(code: -32000, message: "cannot save: \(error.localizedDescription)")
    }
  }

  @discardableResult
  private func record(_ reply: some Encodable, for key: RemoteRequestKey) -> Data? {
    guard let data = try? JSONEncoder().encode(reply) else { return nil }
    if let index = entries.firstIndex(where: { $0.key == key }) {
      var entry = entries.remove(at: index)
      entry.reply = data
      if entry.startReply?.outcome == .started { entry.start = nil }
      entries.append(entry)
      removeOldest()
      saveOrLog()
    }
    return data
  }

  private func removeOldest() {
    let endedStarts = entries.indices.filter {
      entries[$0].start != nil && !isRunning(entries[$0].key)
    }
    for index in endedStarts.dropLast(Self.endedStartLimit) { entries[index].start = nil }
    let replies = entries.filter { $0.start == nil && !isRunning($0.key) }.map(\.key)
    let oldest = Set(replies.dropLast(Self.replyLimit))
    entries.removeAll { oldest.contains($0.key) }
  }

  private func save() throws {
    try PrivateFile.write(JSONEncoder().encode(entries), to: url)
    prompts.removeAll(except: startIds)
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
