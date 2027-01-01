import Darwin
import Foundation

struct GitWorktreeStatusCounts: Equatable {
  let modified: Int
  let untracked: Int

  var isClean: Bool { modified == 0 && untracked == 0 }
}

enum GitWorktreeOperation: Equatable {
  case rebase, merge, cherryPick, bisect

  var name: String {
    switch self {
    case .rebase: return "rebase"
    case .merge: return "merge"
    case .cherryPick: return "cherry-pick"
    case .bisect: return "bisect"
    }
  }
}

enum GitWorktreeOperationState: Equatable {
  case none
  case inProgress(GitWorktreeOperation)
  case unknown
}

enum GitWorktreeInProgressBranch: Equatable {
  case rebase(String)
  case bisectCandidate(String)
}

enum GitWorktreeOperationProbe {
  private static let markers: [(entry: String, operation: GitWorktreeOperation)] = [
    ("rebase-merge", .rebase), ("rebase-apply", .rebase), ("MERGE_HEAD", .merge),
    ("CHERRY_PICK_HEAD", .cherryPick), ("BISECT_LOG", .bisect), ("BISECT_START", .bisect),
  ]

  static func detect(worktreeAt path: String) -> GitWorktreeOperationState {
    guard let gitDir = gitDir(worktreeAt: path) else { return .unknown }
    return detect(gitDir: gitDir)
  }

  static func detect(gitDir: String) -> GitWorktreeOperationState {
    guard !gitDir.isEmpty, !gitDir.utf8.contains(0) else { return .unknown }
    let fd = open(gitDir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return .unknown }
    defer { close(fd) }
    var info = stat()
    for marker in markers {
      if fstatat(fd, marker.entry, &info, AT_SYMLINK_NOFOLLOW) == 0 {
        return .inProgress(marker.operation)
      }
      guard errno == ENOENT else { return .unknown }
    }
    return .none
  }

  static let maxPointerFileBytes = 8_192

  static func inProgressBranch(gitDir: String) -> GitWorktreeInProgressBranch? {
    guard !gitDir.isEmpty, !gitDir.utf8.contains(0) else { return nil }
    let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
    let fd = open(gitDir, flags)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    for backend in ["rebase-merge", "rebase-apply"] {
      let sub = openat(fd, backend, flags)
      guard sub >= 0 else { continue }
      defer { close(sub) }
      if backend == "rebase-apply", readSmallRegularFile(dirFd: sub, name: "rebasing") == nil {
        continue
      }
      if let line = firstLine(dirFd: sub, name: "head-name"),
        let name = GitRemoteBranchRef.droppingPrefix("refs/heads/", from: line), !name.isEmpty
      {
        return .rebase(name)
      }
    }
    return firstLine(dirFd: fd, name: "BISECT_START").map(
      GitWorktreeInProgressBranch.bisectCandidate)
  }

  private static func firstLine(dirFd: Int32, name: String) -> String? {
    guard let text = readSmallRegularFile(dirFd: dirFd, name: name),
      let line = extractFirstLine(text), !line.isEmpty
    else { return nil }
    return String(validating: line, as: UTF8.self)
  }

  static func gitDir(worktreeAt path: String) -> String? {
    guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
    let dotGit = (path as NSString).appendingPathComponent(".git")
    let fd = open(dotGit, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0 else { return nil }
    switch st.st_mode & S_IFMT {
    case S_IFDIR:
      return dotGit
    case S_IFREG:
      guard let text = readSmallRegularFile(fd: fd) else { return nil }
      return parseGitDirPointer(from: text, worktreeAt: path)
    default:
      return nil
    }
  }

  static func readSmallRegularFile(
    atPath path: String, maxBytes: Int = maxPointerFileBytes
  ) -> String? {
    guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    return readSmallRegularFile(fd: fd, maxBytes: maxBytes)
  }

  static func readSmallRegularFile(
    dirFd: Int32, name: String, maxBytes: Int = maxPointerFileBytes
  ) -> String? {
    guard !name.isEmpty, !name.utf8.contains(0) else { return nil }
    let fd = openat(dirFd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    return readSmallRegularFile(fd: fd, maxBytes: maxBytes)
  }

  static func readSmallRegularFile(fd: Int32, maxBytes: Int = maxPointerFileBytes) -> String? {
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    guard st.st_size >= 0, st.st_size <= Int64(maxBytes) else { return nil }
    var data = Data()
    data.reserveCapacity(min(Int(st.st_size), maxBytes))
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while true {
      let count = buffer.withUnsafeMutableBytes { raw in
        read(fd, raw.baseAddress, raw.count)
      }
      if count > 0 {
        guard data.count + count <= maxBytes else { return nil }
        data.append(buffer, count: count)
      } else if count == 0 {
        break
      } else if errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    guard !data.contains(0) else { return nil }
    return String(validating: data, as: UTF8.self)
  }

  static func trimmedFirstLine(of text: String) -> String? {
    guard let line = extractFirstLine(text),
      let decoded = String(validating: line, as: UTF8.self)
    else { return nil }
    let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  static func parseGitDirPointer(from text: String, worktreeAt path: String) -> String? {
    let prefix = "gitdir:".utf8
    guard let line = extractFirstLine(text),
      line.starts(with: prefix),
      let rawTarget = String(validating: line.dropFirst(prefix.count), as: UTF8.self)
    else { return nil }
    let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !target.isEmpty else { return nil }
    guard target.utf8.first != 0x2F else { return (target as NSString).standardizingPath }
    return ((path as NSString).appendingPathComponent(target) as NSString).standardizingPath
  }

  private static func extractFirstLine(_ text: String) -> Substring.UTF8View? {
    let utf8 = text[...].utf8
    let line: Substring.UTF8View
    if let lf = utf8.firstIndex(of: 0x0A) {
      let raw = utf8[..<lf]
      line = raw.last == 0x0D ? raw.dropLast() : raw
    } else {
      line = utf8
    }
    guard !line.contains(0x0D), !line.contains(0x00) else { return nil }
    return line
  }
}

struct GitWorktreeCleanFailure: Equatable {
  let log: String
  let timedOut: Bool
}

enum GitWorktreeRemoval<Refusal> {
  case removed
  case refused(Refusal)
  case failed(GitWorktreeCleanFailure)
  case cancelled
}

extension GitRepo {
  func worktreeIsClean(at path: String, completion: @escaping (Bool) -> Void) {
    worktreeStatusCounts(at: path) { completion($0?.isClean ?? false) }
  }

  func worktreeStatusCounts(
    at path: String, completion: @escaping (GitWorktreeStatusCounts?) -> Void
  ) {
    runner.run(
      [
        "--no-optional-locks", "-c", "status.showUntrackedFiles=normal",
        "-c", "diff.ignoreSubmodules=none", "-C", path, "status", "--porcelain",
        "--untracked-files=normal", "--ignore-submodules=none",
      ], cwd: root
    ) { output in
      guard output.isSuccess else {
        completion(nil)
        return
      }
      let lines = output.stdoutText.split(separator: "\n").filter {
        !$0.trimmingCharacters(in: .whitespaces).isEmpty
      }
      let untracked = lines.filter { $0.hasPrefix("??") }.count
      completion(
        GitWorktreeStatusCounts(modified: lines.count - untracked, untracked: untracked))
    }
  }

  func removeWorktree<Refusal>(
    path: String, waiting: GitRunner.Handle = .init(),
    unless check:
      @escaping (_ lease: GitWorktreeQueue.Lease, _ verdict: @escaping (Refusal?) -> Void)
      -> Void,
    completion: @escaping (GitWorktreeRemoval<Refusal>) -> Void
  ) {
    GitWorktreeQueue.enter(worktreeQueueKey, at: path, handle: waiting) { lease, leave in
      guard let lease, !waiting.isCancelled else {
        leave()
        return completion(.cancelled)
      }
      check(lease) { refusal in
        if let refusal {
          leave()
          return completion(.refused(refusal))
        }
        self.runner.run(
          ["worktree", "remove", "--force", path], cwd: self.root, stopsWhenSilent: false
        ) { output in
          leave()
          completion(GitRepo.cleanFailure(output).map { .failed($0) } ?? .removed)
        }
      }
    }
  }

  func deleteBranch(
    name: String, expectedOid: String, completion: @escaping (GitWorktreeCleanFailure?) -> Void
  ) {
    guard !expectedOid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      DispatchQueue.main.async {
        completion(GitWorktreeCleanFailure(log: "missing expected branch tip", timedOut: false))
      }
      return
    }
    runner.run(
      ["update-ref", "-d", "refs/heads/\(name)", expectedOid], cwd: root
    ) { output in
      completion(GitRepo.cleanFailure(output))
    }
  }

  private static func cleanFailure(_ output: GitRunner.Output) -> GitWorktreeCleanFailure? {
    guard !output.isSuccess else { return nil }
    let log =
      output.stderrText
      .split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r" })
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    return GitWorktreeCleanFailure(log: log, timedOut: output.timedOut)
  }
}
