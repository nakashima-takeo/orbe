import Foundation

enum HarnessPluginRequestMode: Sendable {
  case attended
  case detached
  case automatic
}

struct HarnessPluginGit: Sendable {
  private static let restrictions = [
    "core.symlinks=false", "core.hooksPath=/dev/null", "protocol.allow=never",
    "protocol.https.allow=always", "protocol.ssh.allow=always", "protocol.file.allow=never",
    "protocol.ext.allow=never", "submodule.recurse=false", "fetch.writeCommitGraph=false",
  ].flatMap { ["-c", $0] }
  private static let partialFetch = [
    "fetch", "--progress", "--filter=blob:none", "--no-tags", "--no-write-fetch-head",
    "--no-auto-maintenance", "--recurse-submodules=no",
  ]
  private static let repositoryFolder = "repo"
  private static let outsideRepositories = URL(fileURLWithPath: "/", isDirectory: true)

  let remote: HarnessPluginRemote
  let mode: HarnessPluginRequestMode
  let runner: GitRunner
  let onProgress: @MainActor @Sendable (Int) -> Void

  func commit(of ref: HarnessPluginRef?) async throws -> String {
    switch ref {
    case .commit(let commit): return commit
    case .name(let name):
      let refs = try await refs([name, Self.peeled(name)])
      guard let commit = Self.commit(name, in: refs) else {
        throw HarnessPluginError.refNotFound(name)
      }
      return commit
    case nil:
      guard let commit = try await refs(["HEAD"])["HEAD"] else {
        throw HarnessPluginError.noPlugin
      }
      return commit
    }
  }

  func locate(_ path: [String]) async throws -> HarnessPluginRemoteLocation {
    let location = { (ref: HarnessPluginRef?, depth: Int, commit: String) in
      HarnessPluginRemoteLocation(
        remote: remote, ref: ref,
        subpath: path.count > depth ? path[depth...].joined(separator: "/") : nil, commit: commit)
    }
    guard let first = path.first else {
      return location(nil, 0, try await commit(of: nil))
    }
    if HarnessPluginRef.isCommit(first) { return location(.commit(first), 1, first) }
    let notFound = HarnessPluginError.refNotFound(path.joined(separator: "/"))
    let candidates = ["", "refs/heads/", "refs/tags/"].flatMap { prefix in
      path.indices.compactMap { index in
        HarnessPluginRef(prefix + path[...index].joined(separator: "/")).map {
          (ref: $0, depth: index + 1)
        }
      }
    }
    guard !candidates.isEmpty else { throw notFound }
    let refs = try await refs(candidates.flatMap { [$0.ref.text, Self.peeled($0.ref.text)] })
    for candidate in candidates {
      if let commit = Self.commit(candidate.ref.text, in: refs) {
        return location(candidate.ref, candidate.depth, commit)
      }
    }
    throw notFound
  }

  func fetch(_ commit: String, into staging: URL) async throws -> HarnessPluginRepository {
    let objectFormat = commit.utf8.count == 64 ? "sha256" : "sha1"
    try await run(
      [
        "init", "--quiet", "--template=", "--object-format=\(objectFormat)", Self.repositoryFolder,
      ], in: staging)
    let folder = staging.appendingPathComponent(Self.repositoryFolder, isDirectory: true)
    try await run(["remote", "add", "origin", remote.url], in: folder)
    try await run(
      Self.partialFetch + ["--depth=1", "--end-of-options", "origin", commit], in: folder,
      usesNetwork: true)
    let listing = try await run(["ls-tree", "-r", "-z", commit], in: folder)
    return HarnessPluginRepository(
      git: self, staging: staging, folder: folder, commit: commit,
      tree: HarnessPluginTree(listing: listing))
  }

  func fetchObjects(_ objects: Set<String>, in repository: URL) async throws {
    guard !objects.isEmpty else { return }
    try await run(
      ["-c", "fetch.negotiationAlgorithm=noop"] + Self.partialFetch + ["--stdin", "origin"],
      in: repository, stdin: Data(objects.sorted().joined(separator: "\n").utf8),
      usesNetwork: true)
  }

  @discardableResult
  func run(
    _ arguments: [String], in folder: URL, stdin: Data? = nil, usesNetwork: Bool = false
  ) async throws -> Data {
    try Task.checkCancellation()
    let handle = GitRunner.Handle(attended: mode == .attended)
    let onProgress = onProgress
    let output = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        runner.run(
          Self.restrictions + arguments, cwd: folder.path, stdin: stdin,
          environment: environment(usesNetwork: usesNetwork),
          onProgress: { line in
            guard let percent = Self.receivedPercent(line) else { return }
            MainActor.assumeIsolated { onProgress(percent) }
          }, handle: handle, completion: { continuation.resume(returning: $0) })
      }
    } onCancel: {
      handle.cancel()
    }
    try Task.checkCancellation()
    if let failure = Self.failure(of: output) { throw failure }
    return output.stdout
  }

  private func environment(usesNetwork: Bool) -> [String: String] {
    var environment = mode == .automatic ? GitRunner.unattendedEnvironment : [:]
    environment["GIT_LFS_SKIP_SMUDGE"] = "1"
    guard !usesNetwork else { return environment }
    environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
    environment["GIT_CONFIG_NOSYSTEM"] = "1"
    return environment
  }

  private func refs(_ names: [String]) async throws -> [String: String] {
    let listing = try await run(
      ["ls-remote", "--end-of-options", remote.url] + names, in: Self.outsideRepositories,
      usesNetwork: true)
    let requested = Set(names)
    var refs: [String: String] = [:]
    for line in GitRunner.lossyUTF8(listing).split(separator: "\n") {
      let fields = line.split(separator: "\t").map(String.init)
      guard fields.count == 2, requested.contains(fields[1]), HarnessPluginRef.isCommit(fields[0])
      else { continue }
      refs[fields[1]] = fields[0]
    }
    return refs
  }

  private static func commit(_ name: String, in refs: [String: String]) -> String? {
    refs[peeled(name)] ?? refs[name]
  }

  private static func peeled(_ name: String) -> String { "\(name)^{}" }

  private static func receivedPercent(_ line: String) -> Int? {
    let label = "Receiving objects:"
    guard line.hasPrefix(label) else { return nil }
    return Int(line.dropFirst(label.count).prefix { $0 != "%" }.drop { $0 == " " })
  }

  private static func failure(of output: GitRunner.Output) -> HarnessPluginError? {
    if output.timedOut { return .noResponse }
    switch GitWriteFailure.ofRemote(output) {
    case nil: return nil
    case .cancelled: return .cancelled
    case .authentication: return .repositoryNotAccessible
    case .unknownHostKey: return .unknownHostKey
    default:
      let detail = output.stderrText.lowercased()
      let isMissing =
        detail.contains("repository not found")
        || (detail.contains("fatal: repository '") && detail.contains("' not found"))
      return isMissing ? .repositoryNotAccessible : .git(GitRepo.failureReason(of: output))
    }
  }
}
