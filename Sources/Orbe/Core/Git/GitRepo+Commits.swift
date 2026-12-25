import Foundation

struct GitCommitCounts: Equatable {
  let ahead: Int
  let behind: Int
}

struct GitDiffHunkLines: Equatable {
  struct Hunk: Equatable {
    let old: Range<Int>
    let new: Range<Int>
  }

  var hunks: [Hunk]
}

extension GitDiffHunkLines {
  init(patch: Data) {
    self.init(hunks: [])
    for line in patch.split(separator: UInt8(ascii: "\n")) where line.starts(with: Self.header) {
      let fields = line.dropFirst(3).split(separator: UInt8(ascii: " "), maxSplits: 2)
      guard fields.count >= 2, let removed = Self.span(fields[0]), let added = Self.span(fields[1])
      else { continue }
      hunks.append(Hunk(old: Self.lines(removed), new: Self.lines(added)))
    }
  }

  private static let header = Array("@@ -".utf8)

  private static func span(_ field: Data.SubSequence) -> (start: Int, count: Int)? {
    let parts = field.dropFirst().split(
      separator: UInt8(ascii: ","), maxSplits: 1, omittingEmptySubsequences: false)
    let numbers = parts.compactMap { String(bytes: $0, encoding: .utf8).flatMap { Int($0) } }
    guard numbers.count == parts.count, let start = numbers.first else { return nil }
    return (start, numbers.count == 2 ? numbers[1] : 1)
  }

  private static func lines(_ span: (start: Int, count: Int)) -> Range<Int> {
    span.start..<(span.start + span.count)
  }
}

enum GitPushTracking: Equatable {
  case noDestination
  case ref(String)
}

enum GitMergeBase: Equatable {
  case found(String)
  case missingCommit
  case unrelated
  case shallow
  case failed
}

extension GitRepo {
  func mergeBase(_ a: String, _ b: String, completion: @escaping (GitMergeBase) -> Void) {
    runner.run(["merge-base", "--end-of-options", a, b], cwd: root) { output in
      let base = output.stdoutText.trimmingCharacters(in: .newlines)
      if output.isSuccess, !base.isEmpty { return completion(.found(base)) }
      if output.ending == .completed, output.status == 1 {
        return completion(self.isShallow ? .shallow : .unrelated)
      }
      self.runner.run(
        ["cat-file", "--batch-check"], cwd: self.root,
        stdin: Data([a, b].map { $0 + "^{commit}\n" }.joined().utf8)
      ) { checked in
        let lines = checked.stdoutText.split(separator: "\n")
        guard checked.isSuccess, lines.count == 2 else { return completion(.failed) }
        completion(lines.contains { $0.hasSuffix(" missing") } ? .missingCommit : .failed)
      }
    }
  }

  var isShallow: Bool {
    let shallow = (commonDir as NSString).appendingPathComponent("shallow")
    guard let text = try? String(contentsOfFile: shallow, encoding: .utf8) else { return false }
    return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func renames(
    from base: String, to head: String, completion: @escaping ([String: String]?) -> Void
  ) {
    runner.run(
      [
        "diff-tree", "-r", "-z", "--no-ext-diff", "--no-textconv", "--no-color", "-M",
        "--diff-filter=R", "--name-status", "--end-of-options", base, head, "--",
      ], cwd: root,
      transform: { $0.isSuccess ? Self.parseRenames($0.stdout) : nil }, completion: completion)
  }

  private static func parseRenames(_ data: Data) -> [String: String]? {
    let fields = data.split(separator: 0, omittingEmptySubsequences: false).dropLast()
    guard fields.count.isMultiple(of: 3) else { return nil }
    var renames: [String: String] = [:]
    for index in stride(from: fields.startIndex, to: fields.endIndex, by: 3) {
      guard fields[index].first == UInt8(ascii: "R"),
        let original = String(bytes: fields[index + 1], encoding: .utf8),
        let renamed = String(bytes: fields[index + 2], encoding: .utf8)
      else { return nil }
      renames[renamed] = original
    }
    return renames
  }

  func hunkLines(
    from base: String, to head: String, path: String, originalPath: String?,
    completion: @escaping (GitDiffHunkLines?) -> Void
  ) {
    let paths = [originalPath, path].compactMap { $0 }
    runner.run(
      [
        "diff-tree", "-p", "-r", "-M", "-U3", "--inter-hunk-context=0", "--diff-algorithm=myers",
        "--indent-heuristic", "--no-ext-diff", "--no-textconv", "--no-color", "--text",
        "--end-of-options", base, head, "--",
      ] + Set(paths).sorted().map { ":(literal)" + $0 }, cwd: root,
      environment: GitRunner.patchEnvironment,
      transform: { $0.isSuccess ? GitDiffHunkLines(patch: $0.stdout) : nil },
      completion: completion)
  }

  func counts(
    _ revision: String, against other: String,
    completion: @escaping (GitCommitCounts?) -> Void
  ) {
    runner.run(
      ["rev-list", "--left-right", "--count", "--end-of-options", "\(revision)...\(other)", "--"],
      cwd: root
    ) { output in
      let fields = output.stdoutText.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
      guard output.isSuccess, fields.count == 2 else { return completion(nil) }
      completion(GitCommitCounts(ahead: fields[0], behind: fields[1]))
    }
  }

  func pushTracking(ofBranch name: String, completion: @escaping (GitPushTracking?) -> Void) {
    pushRemote(ofBranch: name, handle: GitRunner.Handle()) { remote in
      switch remote {
      case .failure: completion(nil)
      case .success(nil): completion(.noDestination)
      case .success(let remote?): completion(.ref("refs/remotes/\(remote)/\(name)"))
      }
    }
  }

  func refValues(_ refs: [String], completion: @escaping ([String: String]?) -> Void) {
    guard !refs.isEmpty else { return completion([:]) }
    let args = ["for-each-ref", "--format=%(refname)%00%(objectname)"] + refs
    runner.run(args, cwd: root) { output in
      guard output.isSuccess else { return completion(nil) }
      let wanted = Set(refs)
      var values: [String: String] = [:]
      for line in output.stdoutText.split(separator: "\n") {
        let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
        if fields.count == 2, wanted.contains(String(fields[0])) {
          values[String(fields[0])] = String(fields[1])
        }
      }
      completion(values)
    }
  }
}
