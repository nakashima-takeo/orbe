import Foundation

enum GitHubAvailability: Equatable {
  case ready
  case ghMissing
  case ghUnauthed
  case notGitHub
}

final class GitHubCLI {
  static let shared = GitHubCLI()

  let queue = DispatchQueue(
    label: "dev.orbe.gh", qos: .userInitiated, attributes: .concurrent)
  private let branchQueue = DispatchQueue(
    label: "dev.orbe.gh.branch", qos: .userInitiated, attributes: .concurrent)
  private static let branchFetchConcurrency = 4
  private let lock = DispatchQueue(label: "dev.orbe.gh.state")
  private var cachedGh: String?

  enum Call {
    case read
    case write
  }

  private static let readTimeout: TimeInterval = 15
  private static let writeTimeout: TimeInterval = 60

  private let clock: WaitClock

  init(clock: WaitClock = .wall) {
    self.clock = clock
  }

  private static let terminationGrace: TimeInterval = 2

  static let authProbeArguments = ["auth", "token", "--hostname", "github.com"]

  func probe(cwd: String, isGitHub: Bool, completion: @escaping (GitHubAvailability) -> Void) {
    guard isGitHub else {
      completion(.notGitHub)
      return
    }
    queue.async {
      guard let gh = self.resolveGh() else {
        DispatchQueue.main.async { completion(.ghMissing) }
        return
      }
      let out = self.runSync(gh, Self.authProbeArguments, cwd: cwd)
      let state: GitHubAvailability = out.status == 0 ? .ready : .ghUnauthed
      DispatchQueue.main.async { completion(state) }
    }
  }

  static func branchPRArguments(head: String, repository: GitHubRepoName? = nil) -> [String] {
    (repository.map { ["-R", "github.com/\($0.value)"] } ?? [])
      + [
        "pr", "list", "--state", "all", "--head", head, "--limit", "100", "--json",
        "number,headRefName,state,baseRefName,headRepository,headRepositoryOwner,url,createdAt",
      ]
  }

  func branchPullRequests(
    cwd: String, heads: [String],
    each: @escaping (String, Result<[GitHubBranchPR], GitHubFailure>) -> Void
  ) {
    branchPullRequests(
      cwd: cwd, queries: heads.map { GitHubBranchPRQuery(head: $0, repository: nil) }
    ) { query, fetched in each(query.head, fetched) }
  }

  func branchPullRequests(
    cwd: String, queries: [GitHubBranchPRQuery],
    each: @escaping (GitHubBranchPRQuery, Result<[GitHubBranchPR], GitHubFailure>) -> Void
  ) {
    let lanes = min(Self.branchFetchConcurrency, queries.count)
    guard lanes > 0 else { return }
    for lane in 0..<lanes {
      let mine = queries.enumerated().filter { $0.offset % lanes == lane }.map(\.element)
      branchQueue.async {
        guard let gh = self.resolveGh() else {
          DispatchQueue.main.async { for query in mine { each(query, .failure(.reason(""))) } }
          return
        }
        for query in mine {
          let decoded: Result<[GitHubBranchPR], GitHubFailure> = self.decodeSync(
            gh, Self.branchPRArguments(head: query.head, repository: query.repository), cwd: cwd)
          DispatchQueue.main.async { each(query, decoded) }
        }
      }
    }
  }

  func resolveRepository(
    cwd: String, name: GitHubRepoName,
    completion: @escaping (GitHubRepositoryResolution) -> Void
  ) {
    queue.async {
      let resolution =
        self.resolveGh().map { gh in
          Self.repositoryResolution(
            from: self.runSync(gh, Self.resolveRepositoryArguments(name), cwd: cwd).stdout)
        } ?? .unverified
      DispatchQueue.main.async { completion(resolution) }
    }
  }

  static func resolveRepositoryArguments(_ name: GitHubRepoName) -> [String] {
    [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query($o:String!,$n:String!){repository(owner:$o,name:$n){nameWithOwner parent{nameWithOwner}}}",
      "-f", "o=\(name.owner)", "-f", "n=\(name.name)",
    ]
  }

  static func repositoryResolution(from stdout: Data) -> GitHubRepositoryResolution {
    guard let response = try? JSONDecoder().decode(RepositoryResponse.self, from: stdout),
      let name = response.data?.repository?.nameWithOwner
    else { return .unverified }
    return .found(
      GitHubRepoName(nameWithOwner: name),
      parent: response.data?.repository?.parent.map {
        GitHubRepoName(nameWithOwner: $0.nameWithOwner)
      })
  }

  func fetchSync<T: Decodable>(_ gh: String, _ args: [String], cwd: String) -> T? {
    try? decodeSync(gh, args, cwd: cwd).get()
  }

  func decodeSync<T: Decodable>(
    _ gh: String, _ args: [String], cwd: String
  ) -> Result<T, GitHubFailure> {
    let out = runSync(gh, args, cwd: cwd)
    if let failure = out.failure { return .failure(failure) }
    guard let value = try? JSONDecoder().decode(T.self, from: out.stdout) else {
      return .failure(.reason(""))
    }
    return .success(value)
  }

  struct Output {
    let status: Int32
    let stdout: Data
    let failure: GitHubFailure?
    let provesUnapplied: Bool
  }

  func runSync(
    _ executable: String, _ args: [String], cwd: String, call: Call = .read, stdin: Data? = nil
  ) -> Output {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
    process.environment = environment()

    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    let input: Pipe? = stdin != nil ? Pipe() : nil
    if let input { process.standardInput = input }
    do {
      try process.run()
    } catch {
      return Output(
        status: -1, stdout: Data(), failure: .reason(error.localizedDescription),
        provesUnapplied: true)
    }
    if let input, let stdin {
      DispatchQueue.global(qos: .userInitiated).async {
        try? input.fileHandleForWriting.write(contentsOf: stdin)
        try? input.fileHandleForWriting.close()
      }
    }
    var outData = Data()
    var errData = Data()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      outData = (try? out.fileHandleForReading.readToEnd()) ?? Data()
      group.leave()
    }
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      errData = (try? err.fileHandleForReading.readToEnd()) ?? Data()
      group.leave()
    }
    let drained = DispatchSemaphore(value: 0)
    group.notify(queue: .global(qos: .userInitiated)) { drained.signal() }
    let timeout =
      switch call {
      case .read: Self.readTimeout
      case .write: Self.writeTimeout
      }
    guard clock.sleep(on: drained, until: clock.now() + timeout) else {
      process.terminate()
      clock.sleep(on: drained, until: clock.now() + Self.terminationGrace)
      return Output(status: -1, stdout: Data(), failure: .timedOut, provesUnapplied: false)
    }
    process.waitUntilExit()
    let status = process.terminationStatus
    guard status != 0 else {
      return Output(status: status, stdout: outData, failure: nil, provesUnapplied: false)
    }
    let stderr = String(bytes: errData, encoding: .utf8) ?? ""
    return Output(
      status: status, stdout: outData,
      failure: GitHubFailure.of(status: status, stderr: stderr, stdout: outData),
      provesUnapplied: GitHubFailure.provesUnapplied(
        status: status, stderr: stderr, stdout: outData))
  }

  private func environment() -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = ShellPATH.shared.value()
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["NO_COLOR"] = "1"
    env["GH_DEBUG"] = nil
    env["DEBUG"] = nil
    return env
  }

  func resolveGh() -> String? {
    lock.sync {
      if let cached = cachedGh { return cached }
      let found = ShellPATH.shared.value().split(separator: ":").map(String.init)
        .map { ($0 as NSString).appendingPathComponent("gh") }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
      cachedGh = found
      return found
    }
  }
}

private struct RepositoryResponse: Decodable {
  struct Payload: Decodable { let repository: Repository? }
  struct Repository: Decodable {
    let nameWithOwner: String
    let parent: Parent?
  }
  struct Parent: Decodable { let nameWithOwner: String }
  let data: Payload?
}
