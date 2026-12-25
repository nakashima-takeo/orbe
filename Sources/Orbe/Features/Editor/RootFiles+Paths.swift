import Foundation

extension RootFiles {
  enum PathList: Equatable {
    case listed([String], isTruncated: Bool)
    case failed
  }

  static let pathListLimit = 200_000

  func listFilterPaths(completion: @escaping @MainActor (PathList) -> Void) {
    let root = self.root
    let rootIsManaged = repo != nil
    let runner = self.runner
    DispatchQueue.global(qos: .userInitiated).async {
      var collector = PathCollector(root: root, runner: runner)
      let list = collector.collect(rootIsManaged: rootIsManaged)
      DispatchQueue.main.async { completion(list) }
    }
  }
}

private struct PathCollector {
  let root: String
  let runner: GitRunner

  private var paths: [String] = []
  private var pending: [String] = [""]
  private var emptyGitDirectory: GitFileList.EmptyGitDirectory?

  init(root: String, runner: GitRunner) {
    self.root = root
    self.runner = runner
  }

  mutating func collect(rootIsManaged: Bool) -> RootFiles.PathList {
    while !pending.isEmpty, paths.count < RootFiles.pathListLimit {
      let directory = pending.removeFirst()
      let managed =
        directory.isEmpty
        ? rootIsManaged
        : FileManager.default.fileExists(atPath: absolute(directory) + "/.git")
      if managed, askGit(directory) { continue }
      if managed, directory.isEmpty { return .failed }
      walk(directory)
    }
    let isTruncated = paths.count >= RootFiles.pathListLimit
    return .listed(Array(paths.prefix(RootFiles.pathListLimit)), isTruncated: isTruncated)
  }

  private func absolute(_ directory: String) -> String {
    directory.isEmpty ? root : root + "/" + directory
  }

  private func join(_ directory: String, _ path: String) -> String {
    directory.isEmpty ? path : directory + "/" + path
  }

  private mutating func add(_ path: String) {
    if !DefaultExcludes.contains(path) { paths.append(path) }
  }

  private mutating func askGit(_ directory: String) -> Bool {
    let cwd = absolute(directory)
    var options: [String] = []
    if !directory.isEmpty {
      if emptyGitDirectory == nil { emptyGitDirectory = GitFileList.EmptyGitDirectory() }
      guard let gitDir = emptyGitDirectory?.path else { return false }
      options = GitFileList.nestedOptions(gitDir: gitDir, workTree: cwd)
    }
    let listed = runner.runSync(options + GitFileList.listedArguments, cwd: cwd)
    guard listed.ending == .completed, listed.isSuccess else { return false }
    let ignored = runner.runSync(options + GitFileList.ignoredArguments, cwd: cwd)
    guard ignored.ending == .completed, ignored.isSuccess else { return false }
    let read = GitFileList.parseListed(listed.stdout)
    let present = read.skipped.filter { isFile(join(directory, $0)) }
    for path in read.files + present + GitFileList.parseIgnored(ignored.stdout) {
      add(join(directory, path))
    }
    for nested in read.nestedRoots where !DefaultExcludes.containsDirectory(join(directory, nested))
    {
      pending.append(join(directory, nested))
    }
    return true
  }

  private func isFile(_ path: String) -> Bool {
    var info = stat()
    return lstat(absolute(path), &info) == 0 && info.st_mode & S_IFMT != S_IFDIR
  }

  private mutating func walk(_ directory: String) {
    var folders = [directory]
    while let folder = folders.popLast(), paths.count < RootFiles.pathListLimit {
      RootFiles.forEachChild(of: absolute(folder)) { name, isDirectory in
        let path = join(folder, name)
        if !isDirectory {
          add(path)
        } else if DefaultExcludes.directories.contains(name) {
        } else if FileManager.default.fileExists(atPath: absolute(path) + "/.git") {
          pending.append(path)
        } else {
          folders.append(path)
        }
        return true
      }
    }
  }
}
