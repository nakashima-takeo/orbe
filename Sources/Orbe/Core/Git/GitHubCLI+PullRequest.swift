import Foundation

extension GitHubCLI {
  func branchExists(
    _ ref: GitHubBranchRef, completion: @escaping (Result<Bool, GitHubFailure>) -> Void
  ) {
    queue.async {
      let result: Result<Bool, GitHubFailure> =
        self.resolveGh().map { gh in
          let response: Result<BranchRefResponse, GitHubFailure> = self.decodeSync(
            gh, Self.branchExistsArguments(ref), cwd: NSHomeDirectory())
          return response.flatMap { response in
            guard let repository = response.data?.repository else { return .failure(.reason("")) }
            return .success(repository.ref != nil)
          }
        } ?? .failure(.reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }

  static func branchExistsArguments(_ ref: GitHubBranchRef) -> [String] {
    [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=query($o:String!,$n:String!,$q:String!){repository(owner:$o,name:$n){ref(qualifiedName:$q){name}}}",
      "-f", "o=\(ref.repo.owner)", "-f", "n=\(ref.repo.name)", "-f", "q=refs/heads/\(ref.branch)",
    ]
  }

  func pullRequestContent(
    _ id: GitHubItemID,
    completion: @escaping (Result<GitHubPullRequestContent, GitHubFailure>) -> Void
  ) {
    queue.async {
      let result: Result<GitHubPullRequestContent, GitHubFailure> =
        self.resolveGh().map { gh in
          for _ in 0..<2 {
            switch PullRequestContentRead(cli: self, gh: gh, id: id).read() {
            case .read(let content): return .success(content)
            case .failed(let failure): return .failure(failure)
            case .moved: continue
            }
          }
          return .failure(.reason(""))
        } ?? .failure(.reason(""))
      DispatchQueue.main.async { completion(result) }
    }
  }

  static let itemsPerQuery = 50

  func setViewed(
    _ viewed: Bool, paths: Set<String>, pullRequest nodeID: String,
    completion: @escaping (GitHubViewedWrite) -> Void
  ) {
    let ordered = paths.sorted()
    let chunks = stride(from: 0, to: ordered.count, by: Self.itemsPerQuery).map {
      Array(ordered[$0..<min($0 + Self.itemsPerQuery, ordered.count)])
    }
    queue.async {
      var written: Set<String> = []
      var failure: GitHubFailure?
      if let gh = self.resolveGh() {
        for chunk in chunks {
          let out = self.runSync(
            gh, GitHubViewedMutation.arguments(viewed, paths: chunk, pullRequest: nodeID),
            cwd: NSHomeDirectory(), call: .write)
          let passed = GitHubViewedMutation.written(from: out.stdout, paths: chunk)
          written.formUnion(passed)
          guard passed.count == chunk.count else {
            failure = out.failure ?? .reason("")
            break
          }
        }
      } else if !chunks.isEmpty {
        failure = .reason("")
      }
      let result = GitHubViewedWrite(written: written, failure: failure)
      DispatchQueue.main.async { completion(result) }
    }
  }
}

struct GitHubViewedWrite: Equatable {
  let written: Set<String>
  let failure: GitHubFailure?
}

enum GitHubViewedMutation {
  static func arguments(_ viewed: Bool, paths: [String], pullRequest nodeID: String) -> [String] {
    let field = viewed ? "markFileAsViewed" : "unmarkFileAsViewed"
    let declarations = ["$pr:ID!"] + paths.indices.map { "$p\($0):String!" }
    let fields = paths.indices.map {
      "f\($0):\(field)(input:{pullRequestId:$pr,path:$p\($0)}){clientMutationId}"
    }
    var args = [
      "api", "graphql", "--hostname", "github.com", "-f",
      "query=mutation(\(declarations.joined(separator: ","))){\(fields.joined(separator: " "))}",
      "-f", "pr=\(nodeID)",
    ]
    for (index, path) in paths.enumerated() { args += ["-f", "p\(index)=\(path)"] }
    return args
  }

  static func written(from stdout: Data, paths: [String]) -> Set<String> {
    guard let data = (try? JSONDecoder().decode(Response.self, from: stdout))?.data else {
      return []
    }
    return Set(
      paths.enumerated().compactMap { index, path in
        data["f\(index)"].flatMap { $0 } == nil ? nil : path
      })
  }

  private struct Response: Decodable {
    let data: [String: MutationPayload?]?
  }
}

private struct MutationPayload: Decodable {}

private struct BranchRefResponse: Decodable {
  struct Payload: Decodable { let repository: Repository? }
  struct Repository: Decodable { let ref: Ref? }
  struct Ref: Decodable { let name: String }
  let data: Payload?
}

private enum ContentReading {
  case read(GitHubPullRequestContent)
  case failed(GitHubFailure)
  case moved
}

private struct PullRequestContentRead {
  let cli: GitHubCLI
  let gh: String
  let id: GitHubItemID

  private enum Rest<Node> {
    case nodes([Node])
    case stopped(ContentReading)
  }

  func read() -> ContentReading {
    let first: Result<GitHubPullRequestQuery.FirstPage, GitHubFailure> = cli.decodeSync(
      gh, GitHubPullRequestQuery.firstPageArguments(id), cwd: NSHomeDirectory())
    let page: GitHubPullRequestQuery.FirstPage
    switch first {
    case .failure(let failure): return .failed(failure)
    case .success(let read): page = read
    }
    var content = page.content
    switch rest(.commits, after: page.commits, of: content, \.commits) {
    case .stopped(let reading): return reading
    case .nodes(let commits): content.commits += commits
    }
    switch rest(.files, after: page.files, of: content, \.files) {
    case .stopped(let reading): return reading
    case .nodes(let files): content.files += files
    }
    return .read(content)
  }

  private func rest<Node>(
    _ connection: GitHubPullRequestQuery.Connection, after start: GitHubPage<Node>.PageInfo,
    of content: GitHubPullRequestContent,
    _ nodes: KeyPath<GitHubPullRequestQuery.NextPage, GitHubPage<Node>?>
  ) -> Rest<Node> {
    var read: [Node] = []
    var pageInfo = start
    while pageInfo.hasNextPage, let cursor = pageInfo.endCursor {
      let page: Result<GitHubPullRequestQuery.NextPage, GitHubFailure> = cli.decodeSync(
        gh, GitHubPullRequestQuery.nextPageArguments(id, connection: connection, after: cursor),
        cwd: NSHomeDirectory())
      let next: GitHubPullRequestQuery.NextPage
      switch page {
      case .failure(let failure): return .stopped(.failed(failure))
      case .success(let decoded): next = decoded
      }
      guard next.baseCommit == content.baseCommit, next.headCommit == content.headCommit else {
        return .stopped(.moved)
      }
      guard let more = next[keyPath: nodes] else { return .stopped(.failed(.reason(""))) }
      read += more.nodes
      pageInfo = more.pageInfo
    }
    return .nodes(read)
  }
}
