import Foundation
import OrbeSessionLog
import os

struct QueuedInstruction: Codable, Equatable, Identifiable {
  let id: UUID
  let text: String
}

enum QueuedConversation: Hashable {
  case terminal(SessionEvent.Agent)
  case harness(UUID)
}

final class QueuedInstructionStore {
  struct Unwritable: Error {}

  var onChange: () -> Void = {}

  private typealias Queues = [QueuedConversation: [QueuedInstruction]]

  private let url = WorkspacePersistence.fileURL?.deletingLastPathComponent()
    .appendingPathComponent("queued-instructions.json")
  private var quarantine = StateFileQuarantine()
  private var queues: Queues = [:] {
    didSet { if queues != oldValue { onChange() } }
  }

  init() {
    guard let url, FileManager.default.fileExists(atPath: url.path) else { return }
    do {
      let file = try JSONDecoder().decode(SavedQueues.self, from: Data(contentsOf: url))
      for queue in file.queues { queue.conversation.map { queues[$0] = queue.instructions } }
    } catch {
      quarantine.quarantine(url)
    }
  }

  func instructions(of conversation: QueuedConversation) -> [QueuedInstruction] {
    queues[conversation] ?? []
  }

  func append(_ instruction: QueuedInstruction, to conversation: QueuedConversation) throws {
    guard let url = writableURL else { throw Unwritable() }
    var next = queues
    next[conversation, default: []].append(instruction)
    try write(next, to: url)
    queues = next
  }

  @discardableResult
  func remove(_ id: UUID, from conversation: QueuedConversation) throws -> Bool {
    guard let index = queues[conversation]?.firstIndex(where: { $0.id == id }) else { return false }
    var next = queues
    next[conversation]?.remove(at: index)
    try writeRemoval(next)
    queues = next
    return true
  }

  func replace(_ conversation: QueuedConversation, with instructions: [QueuedInstruction]) {
    let isRemoval = !self.instructions(of: conversation).allSatisfy(instructions.contains)
    var next = queues
    next[conversation] = instructions
    keep(next, isRemoval: isRemoval)
  }

  func removeAll(of conversation: QueuedConversation) {
    guard !instructions(of: conversation).isEmpty else { return }
    keep(queues.filter { $0.key != conversation }, isRemoval: true)
  }

  func removeAll(except conversations: Set<QueuedConversation>) {
    let next = queues.filter { conversations.contains($0.key) }
    if next.count != queues.count { keep(next, isRemoval: true) }
  }

  private func keep(_ next: Queues, isRemoval: Bool) {
    queues = next
    if isRemoval {
      try? writeRemoval(next)
    } else if let url = writableURL {
      try? write(next, to: url)
    }
  }

  // 保存に失敗したときだけ、送った指示と取り消した指示がもう一度送られないよう、ファイルごと消す。
  private func writeRemoval(_ next: Queues) throws {
    guard let url = writableURL else { return }
    do { try write(next, to: url) } catch {
      do {
        try FileManager.default.removeItem(at: url)
      } catch CocoaError.fileNoSuchFile {
      } catch {
        log(error)
        throw error
      }
    }
  }

  private func write(_ queues: Queues, to url: URL) throws {
    let saved = SavedQueues(
      queues: queues.filter { !$0.value.isEmpty }.map(SavedQueues.Queue.init))
    do { try PrivateFile.write(JSONEncoder().encode(saved), to: url) } catch {
      log(error)
      throw error
    }
  }

  private var writableURL: URL? {
    url.flatMap { quarantine.permitsWrite(to: $0) ? $0 : nil }
  }

  private func log(_ error: any Error) {
    Log.agent.error(
      """
      failed to save queued instructions: \(Log.errorSummary(error), privacy: .public) \
      (\(String(describing: error), privacy: .private))
      """)
  }
}

private struct SavedQueues: Codable {
  struct Queue: Codable {
    var agent: SessionEvent.Agent?
    var harness: UUID?
    let instructions: [QueuedInstruction]

    init(_ conversation: QueuedConversation, _ instructions: [QueuedInstruction]) {
      switch conversation {
      case .terminal(let agent): self.agent = agent
      case .harness(let id): harness = id
      }
      self.instructions = instructions
    }

    var conversation: QueuedConversation? {
      agent.map(QueuedConversation.terminal) ?? harness.map(QueuedConversation.harness)
    }
  }

  let queues: [Queue]
}
