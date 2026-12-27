import Foundation

enum GitWorktreeQueue {
  struct Lease {
    let repository: String

    fileprivate init(repository: String) {
      self.repository = repository
    }
  }

  private enum Mode {
    case read
    case write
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

  private static var queues: [String: Queue] = [:]

  static func enter(
    _ commonDir: String, handle: GitRunner.Handle,
    body: @escaping (_ lease: Lease?, _ leave: @escaping () -> Void) -> Void
  ) {
    enqueue(commonDir, mode: .write, handle: handle, body: body)
  }

  static func read(
    _ commonDir: String, handle: GitRunner.Handle = .init(),
    body: @escaping (_ lease: Lease?, _ leave: @escaping () -> Void) -> Void
  ) {
    enqueue(commonDir, mode: .read, handle: handle, body: body)
  }

  private static func enqueue(
    _ commonDir: String, mode: Mode, handle: GitRunner.Handle,
    body: @escaping (_ lease: Lease?, _ leave: @escaping () -> Void) -> Void
  ) {
    let repository = GitWorktreeRoot.normalizedPath(commonDir)
    let turn = Turn(repository: repository, mode: mode, handle: handle, body: body)
    guard handle.attach(turn) else { return body(nil) {} }
    var queue = queues[repository] ?? Queue()
    queue.pending.append(turn)
    queues[repository] = queue
    drain(repository)
  }

  private static func drain(_ repository: String) {
    guard var queue = queues[repository] else { return }
    var toStart: [Turn] = []
    switch queue.active {
    case .writing:
      return
    case .idle:
      guard let first = queue.pending.first else {
        queues[repository] = nil
        return
      }
      switch first.mode {
      case .write:
        queue.pending.removeFirst()
        queue.active = .writing(first)
        toStart = [first]
      case .read:
        while let next = queue.pending.first, next.mode == .read {
          queue.pending.removeFirst()
          toStart.append(next)
        }
        queue.active = .reading(toStart)
      }
    case .reading(var readers):
      while let next = queue.pending.first, next.mode == .read {
        queue.pending.removeFirst()
        readers.append(next)
        toStart.append(next)
      }
      guard !toStart.isEmpty else { return }
      queue.active = .reading(readers)
    }
    queues[repository] = queue
    for turn in toStart { begin(turn) }
  }

  private static func begin(_ turn: Turn) {
    turn.handle.detach(turn)
    let lease = Lease(repository: turn.repository)
    turn.body(lease) { leave(turn) }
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
    queues[turn.repository] = queue
    turn.handle.detach(turn)
    turn.body(nil) {}
    drain(turn.repository)
  }

  private final class Turn: GitCancellable {
    let repository: String
    let mode: Mode
    let handle: GitRunner.Handle
    let body: (Lease?, @escaping () -> Void) -> Void
    var left = false

    init(
      repository: String, mode: Mode, handle: GitRunner.Handle,
      body: @escaping (Lease?, @escaping () -> Void) -> Void
    ) {
      self.repository = repository
      self.mode = mode
      self.handle = handle
      self.body = body
    }

    func cancel() { DispatchQueue.main.async { GitWorktreeQueue.withdraw(self) } }
  }
}
