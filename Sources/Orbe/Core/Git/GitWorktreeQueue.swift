import Foundation

enum GitWorktreeQueue {
  struct Key: Hashable {
    let rawValue: String

    init(commonDir: String) {
      rawValue = GitWorktreeRoot.normalizedPath(commonDir)
    }
  }

  struct Lease {
    fileprivate let repository: Key

    fileprivate init(repository: Key) {
      self.repository = repository
    }
  }

  private enum TurnBody {
    case write(at: String?, (Lease?, @escaping () -> Void) -> Void)
    case read((Bool, @escaping () -> Void) -> Void)

    var isRead: Bool {
      if case .read = self { return true }
      return false
    }

    func writes(at path: String) -> Bool {
      guard case .write(let destination?, _) = self else { return false }
      return GitWorktreeRoot.sameWorktreePath(destination, path)
    }

    func start(repository: Key, leave: @escaping () -> Void) {
      switch self {
      case .write(_, let body): body(Lease(repository: repository), leave)
      case .read(let body): body(true, leave)
      }
    }

    func cancel() {
      switch self {
      case .write(_, let body): body(nil) {}
      case .read(let body): body(false) {}
      }
    }
  }

  private enum Active {
    case idle
    case reading([Turn])
    case writing(Turn)
  }

  private struct Queue {
    var active: Active = .idle
    var pending: [Turn] = []
  }

  private static var queues: [Key: Queue] = [:]

  static func isBusy(_ key: Key, at path: String) -> Bool {
    guard let queue = queues[key] else { return false }
    if case .writing(let turn) = queue.active, turn.body.writes(at: path) { return true }
    return queue.pending.contains { $0.body.writes(at: path) }
  }

  static func enter(
    _ key: Key, at path: String? = nil, handle: GitRunner.Handle = .init(),
    holding lease: Lease? = nil,
    body: @escaping (_ lease: Lease?, _ leave: @escaping () -> Void) -> Void
  ) {
    if let lease {
      precondition(lease.repository == key)
      return body(handle.isCancelled ? nil : lease) {}
    }
    enqueue(key, handle: handle, body: .write(at: path, body))
  }

  static func read(
    _ key: Key, handle: GitRunner.Handle = .init(),
    holding lease: Lease? = nil,
    body: @escaping (_ acquired: Bool, _ leave: @escaping () -> Void) -> Void
  ) {
    if let lease {
      precondition(lease.repository == key)
      return body(!handle.isCancelled) {}
    }
    enqueue(key, handle: handle, body: .read(body))
  }

  private static func enqueue(_ repository: Key, handle: GitRunner.Handle, body: TurnBody) {
    let turn = Turn(repository: repository, handle: handle, body: body)
    guard handle.attach(turn) else { return body.cancel() }
    var queue = queues[repository] ?? Queue()
    queue.pending.append(turn)
    queues[repository] = queue
    drain(repository)
  }

  private static func drain(_ repository: Key) {
    guard var queue = queues[repository] else { return }
    if case .writing = queue.active { return }
    var cancelled: [Turn] = []
    var toStart: [Turn] = []

    while let first = queue.pending.first {
      if first.handle.isCancelled {
        queue.pending.removeFirst()
        cancelled.append(first)
        continue
      }
      switch queue.active {
      case .writing:
        break
      case .idle:
        queue.pending.removeFirst()
        toStart.append(first)
        queue.active = first.body.isRead ? .reading([first]) : .writing(first)
        continue
      case .reading(var readers) where first.body.isRead:
        queue.pending.removeFirst()
        readers.append(first)
        toStart.append(first)
        queue.active = .reading(readers)
        continue
      case .reading:
        break
      }
      break
    }

    if case .idle = queue.active, queue.pending.isEmpty {
      queues[repository] = nil
    } else {
      queues[repository] = queue
    }
    for turn in cancelled {
      turn.handle.detach(turn)
      turn.body.cancel()
    }
    for turn in toStart { begin(turn) }
  }

  private static func begin(_ turn: Turn) {
    turn.handle.detach(turn)
    turn.body.start(repository: turn.repository) { leave(turn) }
  }

  private static func leave(_ turn: Turn) {
    guard !turn.left else { return }
    turn.left = true
    guard var queue = queues[turn.repository] else { return }
    switch queue.active {
    case .writing(let current) where current === turn:
      queue.active = .idle
    case .reading(var readers):
      guard let index = readers.firstIndex(where: { $0 === turn }) else { return }
      readers.remove(at: index)
      queue.active = readers.isEmpty ? .idle : .reading(readers)
    default:
      return
    }
    queues[turn.repository] = queue
    drain(turn.repository)
  }

  private static func withdraw(_ turn: Turn) {
    guard var queue = queues[turn.repository],
      let index = queue.pending.firstIndex(where: { $0 === turn })
    else { return }
    queue.pending.remove(at: index)
    if case .idle = queue.active, queue.pending.isEmpty {
      queues[turn.repository] = nil
    } else {
      queues[turn.repository] = queue
    }
    turn.handle.detach(turn)
    turn.body.cancel()
    drain(turn.repository)
  }

  private final class Turn: GitCancellable {
    let repository: Key
    let handle: GitRunner.Handle
    let body: TurnBody
    var left = false

    init(repository: Key, handle: GitRunner.Handle, body: TurnBody) {
      self.repository = repository
      self.handle = handle
      self.body = body
    }

    func cancel() { DispatchQueue.main.async { GitWorktreeQueue.withdraw(self) } }
  }
}
