import Foundation

@MainActor
final class TrackingRefs {
  typealias Names = (@escaping ((repo: GitRepo, refs: [String])?) -> Void) -> Void

  private struct Read: Equatable {
    let refs: [String]
    let values: [String: String]
  }

  private let names: Names
  private var recorded: Read?

  init(names: @escaping Names) {
    self.names = names
  }

  func record(_ completion: @escaping (_ moved: Bool) -> Void = { _ in }) {
    let previous = recorded
    read { [weak self] read in
      self?.recorded = read
      completion(
        previous.flatMap { previous in read.map { Self.moved(from: previous, to: $0) } } ?? false)
    }
  }

  func lacks(_ ref: String) -> Bool {
    recorded.map { !$0.refs.contains(ref) } ?? false
  }

  func check(_ moved: @escaping () -> Void) {
    guard let previous = recorded else { return }
    read { [weak self] read in
      guard let self, let read else { return }
      recorded = read
      if Self.moved(from: previous, to: read) { moved() }
    }
  }

  private static func moved(from previous: Read, to read: Read) -> Bool {
    previous.refs.filter(read.refs.contains).contains { previous.values[$0] != read.values[$0] }
  }

  private func read(_ completion: @escaping (Read?) -> Void) {
    names { found in
      guard let found else { return completion(nil) }
      found.repo.refValues(found.refs) { values in
        completion(values.map { Read(refs: found.refs, values: $0) })
      }
    }
  }
}
