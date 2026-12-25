import Foundation
import OrbeEditorCore

struct PrChangedFiles {
  struct Order {
    let files: [GitHubPullRequestContent.File]
    let index: [String: Int]

    init(_ files: [GitHubPullRequestContent.File]) {
      self.files = files
      index = Dictionary(
        files.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
    }
  }

  static let empty = PrChangedFiles([])

  let list: Order
  let tree: Order

  init(_ files: [GitHubPullRequestContent.File]) {
    list = Order(
      files.map { (FileNameOrder.PathKey($0.path), $0) }
        .sorted { FileNameOrder.comparePaths($0.0, $1.0) == .orderedAscending }
        .map(\.1))
    tree = Order(Self.treeOrder(files))
  }

  func order(asTree: Bool) -> Order { asTree ? tree : list }

  func contains(_ path: String) -> Bool { list.index[path] != nil }

  func change(of path: String) -> GitHubPullRequestContent.Change? {
    list.index[path].map { list.files[$0].change }
  }

  func lineCounts(of path: String) -> GitLineCounts? {
    list.index[path].map {
      GitLineCounts(added: list.files[$0].additions, deleted: list.files[$0].deletions)
    }
  }

  private final class Folder {
    var folders: [String: Folder] = [:]
    var files: [GitHubPullRequestContent.File] = []
  }

  private static func treeOrder(_ files: [GitHubPullRequestContent.File])
    -> [GitHubPullRequestContent.File]
  {
    let root = Folder()
    for file in files {
      var folder = root
      for name in file.path.split(separator: "/").dropLast().map(String.init) {
        let next = folder.folders[name] ?? Folder()
        folder.folders[name] = next
        folder = next
      }
      folder.files.append(file)
    }
    var ordered: [GitHubPullRequestContent.File] = []
    ordered.reserveCapacity(files.count)
    append(root, into: &ordered)
    return ordered
  }

  private static func append(_ folder: Folder, into ordered: inout [GitHubPullRequestContent.File])
  {
    for name in folder.folders.keys.sorted(by: FileNameOrder.precedes) {
      append(folder.folders[name]!, into: &ordered)
    }
    ordered += folder.files.sorted {
      FileNameOrder.precedes(
        ($0.path as NSString).lastPathComponent, ($1.path as NSString).lastPathComponent)
    }
  }
}
