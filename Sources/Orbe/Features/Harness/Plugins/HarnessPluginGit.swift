import Foundation

enum HarnessPluginRequestOrigin: Sendable {
  case palette
  case controlAPI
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

  let origin: HarnessPluginRequestOrigin
  let onProgress: @MainActor @Sendable (Int) -> Void

  func commit(of remote: HarnessPluginRemote, ref: HarnessPluginRef?) async throws -> String {
    switch ref {
    case .commit(let commit): return commit
    case .name(let name):
      let refs = try await refs([name, Self.peeled(name)], of: remote)
      guard let commit = Self.commit(name, in: refs) else {
        throw HarnessPluginError.refNotFound(name)
      }
      return commit
    case nil:
      guard let commit = try await refs(["HEAD"], of: remote)["HEAD"] else {
        throw HarnessPluginError.noPlugin
      }
      return commit
    }
  }

  func locate(_ input: HarnessPluginRemoteInput) async throws -> HarnessPluginRemoteLocation {
    let path = input.treePath
    let location = { (ref: HarnessPluginRef?, depth: Int, commit: String) in
      HarnessPluginRemoteLocation(
        remote: input.remote, ref: ref,
        subpath: path.count > depth ? path[depth...].joined(separator: "/") : nil, commit: commit)
    }
    guard let first = path.first else {
      return location(nil, 0, try await commit(of: input.remote, ref: nil))
    }
    if HarnessPluginRef.isCommit(first) { return location(.commit(first), 1, first) }
    let candidates = ["refs/heads/", "refs/tags/"].flatMap { prefix in
      path.indices.map { (name: prefix + path[...$0].joined(separator: "/"), depth: $0 + 1) }
    }
    let refs = try await refs(
      candidates.flatMap { [$0.name, Self.peeled($0.name)] }, of: input.remote)
    for candidate in candidates {
      if let commit = Self.commit(candidate.name, in: refs) {
        return location(.name(candidate.name), candidate.depth, commit)
      }
    }
    throw HarnessPluginError.refNotFound(path.joined(separator: "/"))
  }

  func fetch(
    _ commit: String, of remote: HarnessPluginRemote, into staging: URL
  ) async throws -> HarnessPluginRepository {
    try await run(["init", "--quiet", "--template=", Self.repositoryFolder], in: staging)
    let folder = staging.appendingPathComponent(Self.repositoryFolder, isDirectory: true)
    try await run(["remote", "add", "origin", remote.url], in: folder)
    try await run(
      Self.partialFetch + ["--depth=1", "--end-of-options", "origin", commit], in: folder)
    let listing = try await run(["ls-tree", "-r", "-z", commit], in: folder)
    return HarnessPluginRepository(
      git: self, staging: staging, folder: folder, commit: commit,
      tree: HarnessPluginTree(listing: listing))
  }

  func fetchObjects(_ objects: Set<String>, in repository: URL) async throws {
    guard !objects.isEmpty else { return }
    try await run(
      ["-c", "fetch.negotiationAlgorithm=noop"] + Self.partialFetch + ["--stdin", "origin"],
      in: repository, stdin: Data(objects.sorted().joined(separator: "\n").utf8))
  }

  @discardableResult
  func run(_ arguments: [String], in folder: URL, stdin: Data? = nil) async throws -> Data {
    try Task.checkCancellation()
    let handle = GitRunner.Handle(attended: origin == .palette)
    let onProgress = onProgress
    let output = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        GitRunner.shared.run(
          Self.restrictions + arguments, cwd: folder.path, stdin: stdin, environment: environment,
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

  private var environment: [String: String] {
    let base = origin == .automatic ? GitRunner.unattendedEnvironment : [:]
    return base.merging(["GIT_LFS_SKIP_SMUDGE": "1"]) { _, added in added }
  }

  private func refs(
    _ names: [String], of remote: HarnessPluginRemote
  ) async throws -> [String: String] {
    let listing = try await run(
      ["ls-remote", "--end-of-options", remote.url] + names, in: Self.outsideRepositories)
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
