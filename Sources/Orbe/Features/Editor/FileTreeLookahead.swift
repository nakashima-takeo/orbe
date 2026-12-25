import Foundation

final class FileTreeLookahead: Sendable {
  typealias Result = [String: String?]

  private let root: URL
  private let queue = DispatchQueue(label: "orbe.file-tree.lookahead", qos: .userInitiated)

  init(root: String) {
    self.root = URL(fileURLWithPath: root, isDirectory: true)
  }

  func request(_ paths: Set<String>, deliver: @escaping @MainActor @Sendable (Result) -> Void) {
    guard !paths.isEmpty else { return }
    let root = self.root
    queue.async {
      var result = Result()
      var nested: [String: Bool] = [:]
      for start in paths {
        var path = start
        while result[path] == nil {
          let only =
            Self.isNested(path, root: root, known: &nested)
            ? nil : RootFiles.onlyChildDirectory(of: root.appendingPathComponent(path))
          result[path] = .some(only)
          guard let only else { break }
          path += "/" + only
        }
      }
      DispatchQueue.main.async { deliver(result) }
    }
  }

  private static func isNested(_ path: String, root: URL, known: inout [String: Bool]) -> Bool {
    if let value = known[path] { return value }
    let parent = (path as NSString).deletingLastPathComponent
    let value =
      (!parent.isEmpty && isNested(parent, root: root, known: &known))
      || FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path + "/.git")
    known[path] = value
    return value
  }
}
