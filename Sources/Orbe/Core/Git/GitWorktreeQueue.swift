import Foundation

enum GitWorktreeQueue {
  private static var turns: [String: [Turn]] = [:]

  static func enter(
    _ commonDir: String, handle: GitRunner.Handle,
    body: @escaping (_ leave: @escaping () -> Void) -> Void
  ) {
    let turn = Turn(
      repository: GitWorktreeRoot.normalizedPath(commonDir), handle: handle, body: body)
    guard handle.attach(turn) else { return body {} }
    turns[turn.repository, default: []].append(turn)
    if turns[turn.repository]?.count == 1 { begin(turn) }
  }

  private static func begin(_ turn: Turn) {
    turn.handle.detach(turn)
    turn.body { leave(turn.repository) }
  }

  private static func leave(_ repository: String) {
    turns[repository]?.removeFirst()
    if let next = turns[repository]?.first { begin(next) } else { turns[repository] = nil }
  }

  private static func withdraw(_ turn: Turn) {
    guard let index = turns[turn.repository]?.firstIndex(where: { $0 === turn }), index > 0
    else { return }
    turns[turn.repository]?.remove(at: index)
    turn.handle.detach(turn)
    turn.body {}
  }

  private final class Turn: GitCancellable {
    let repository: String
    let handle: GitRunner.Handle
    let body: (@escaping () -> Void) -> Void

    init(
      repository: String, handle: GitRunner.Handle, body: @escaping (@escaping () -> Void) -> Void
    ) {
      self.repository = repository
      self.handle = handle
      self.body = body
    }

    func cancel() { DispatchQueue.main.async { GitWorktreeQueue.withdraw(self) } }
  }
}
