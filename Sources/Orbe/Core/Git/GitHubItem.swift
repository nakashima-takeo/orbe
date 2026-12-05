import Foundation

/// GitHub の Issue か PR を 1 つ指す同一性。Issue と PR は 1 つのリポジトリの中で番号の空間を共有するので、
/// 同じリポジトリの同じ番号は同じ項目であり、等値はリポジトリと番号だけで決まる（種別を含めない）。
struct GitHubItemID: Hashable {
  let repo: GitHubRepoName
  let number: Int

  /// `repo` は `owner/name`（各段は英数字・`-`・`_`・`.` で空でない）、`number` は 1 以上だけを受ける。
  init?(repo: String, number: Int) {
    let parts = repo.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, number >= 1,
      parts.allSatisfy({ part in
        !part.isEmpty
          && part.unicodeScalars.allSatisfy {
            $0.isASCII
              && (CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0))
          }
      })
    else { return nil }
    self.repo = GitHubRepoName(nameWithOwner: repo)
    self.number = number
  }

  /// Issue か PR のページの URL（`https://github.com/owner/name/pull/230`・`…/issues/12`）から、種別と項目を読む。
  /// 読めなければ nil。
  static func read(url: String) -> (kind: GitHubItemKind, item: GitHubItemID)? {
    guard let components = URLComponents(string: url), components.host == "github.com" else {
      return nil
    }
    let parts = components.path.split(separator: "/")
    guard parts.count == 4, let number = Int(parts[3]),
      let item = GitHubItemID(repo: "\(parts[0])/\(parts[1])", number: number)
    else { return nil }
    switch parts[2] {
    case "pull": return (.pr, item)
    case "issues": return (.issue, item)
    default: return nil
    }
  }

  /// PR のページの URL から読む。読めなければ nil。
  init?(pullRequestURL url: String) {
    guard let read = Self.read(url: url), read.kind == .pr else { return nil }
    self = read.item
  }

  /// `owner/name#221`。
  var text: String { "\(repo.value)#\(number)" }

  /// GitHub のページ。GitHub は名前の大小文字を区別せず、issues と pull の取り違えもリダイレクトするので、
  /// 持っている種別と小文字の名前のままで開ける。
  func url(kind: GitHubItemKind) -> URL {
    URL(string: "https://github.com/\(repo.value)/\(kind == .issue ? "issues" : "pull")/\(number)")!
  }

  /// owner を除いたリポジトリの名前。
  var repoName: String { repo.name }
}

/// Issue か PR か。
enum GitHubItemKind: String, Codable, Equatable {
  case issue
  case pr
}

/// GitHub から取った 1 項目の値。
struct GitHubItemSummary: Equatable {
  enum State: String, Equatable {
    case open = "OPEN"
    case closed = "CLOSED"
    case merged = "MERGED"
  }

  /// PR のレビュー状態（GraphQL の `reviewDecision`）。
  enum ReviewDecision: String, Equatable {
    case reviewRequired = "REVIEW_REQUIRED"
    case approved = "APPROVED"
    case changesRequested = "CHANGES_REQUESTED"
  }

  /// 最後のコミットの CI の集約状態。
  enum Checks: Equatable {
    case success, failure, pending
  }

  /// PR だけが持つ値。
  struct PullRequest: Equatable {
    let isDraft: Bool
    let review: ReviewDecision?
    let checks: Checks?
    /// 作成者の login。
    let author: String?
    /// head のリポジトリとブランチ。head のリポジトリが消えていれば nil。
    var head: GitHubBranchRef?
  }

  let title: String
  let state: State
  /// PR なら値がある。nil は Issue。
  let pullRequest: PullRequest?

  /// GitHub 上の実体の種別。
  var kind: GitHubItemKind { pullRequest == nil ? .issue : .pr }
}

/// 1 項目を問い合わせた答え。
enum GitHubItemAnswer: Equatable {
  case found(GitHubItemSummary)
  /// 問い合わせたが、無かった（存在しない・見えない private を区別しない）。
  case missing
}

/// 1 回の問い合わせで届いた答え。
struct GitHubItemsBatch: Equatable {
  let viewerLogin: String?
  let answers: [GitHubItemID: GitHubItemAnswer]
}

/// 結び付いた項目を番号で直接まとめて問い合わせる GraphQL の、引数と出力の読み取り。リポジトリごとの別名
/// （`r0`）の下に項目ごとの別名（`n221`）を並べ、`issueOrPullRequest` で種別に依らず引く。
enum GitHubItemQuery {
  /// 項目 1 つの欄。`__typename` で Issue と PR の欄を分ける。
  private static let itemFields =
    "__typename ...on Issue{title state} ...on PullRequest{title state isDraft reviewDecision "
    + "author{login} headRefName headRepositoryOwner{login} headRepository{name} "
    + "commits(last:1){nodes{commit{statusCheckRollup{state}}}}}"

  /// 問い合わせの引数。owner と name は `-f`（文字列のまま）で渡す（`resolveRepositoryArguments` と同じく、
  /// 数字だけの名前を整数に変えないため）。番号は検証済みの整数なので問い合わせに直接書く。
  static func arguments(_ ids: [GitHubItemID]) -> [String] {
    var declarations: [String] = []
    var fields = ["viewer{login}"]
    var variables: [String] = []
    for (index, group) in repositories(ids).enumerated() {
      declarations.append("$o\(index):String!,$n\(index):String!")
      let items = group.ids.map {
        "n\($0.number):issueOrPullRequest(number:\($0.number)){\(itemFields)}"
      }
      fields.append(
        "r\(index):repository(owner:$o\(index),name:$n\(index)){\(items.joined(separator: " "))}")
      variables += ["-f", "o\(index)=\(group.repo.owner)", "-f", "n\(index)=\(group.repo.name)"]
    }
    let query =
      "query(\(declarations.joined(separator: ","))){\(fields.joined(separator: " "))}"
    return ["api", "graphql", "--hostname", "github.com", "-f", "query=\(query)"] + variables
  }

  /// 出力を読む。gh は項目の一部が見つからない（`NOT_FOUND`）だけで非 0 で終わるので、終了コードでなく
  /// JSON の `data` で見分ける。`data` が無ければその回の失敗（nil）。別名が null の項目と、リポジトリが
  /// null の項目は「無かった」。
  static func batch(from stdout: Data, ids: [GitHubItemID]) -> GitHubItemsBatch? {
    guard let response = try? JSONDecoder().decode(ItemsResponse.self, from: stdout),
      let data = response.data
    else { return nil }
    var answers: [GitHubItemID: GitHubItemAnswer] = [:]
    for (index, group) in repositories(ids).enumerated() {
      let nodes = data.repositories["r\(index)"] ?? nil
      for id in group.ids {
        let summary = (nodes?["n\(id.number)"] ?? nil)?.summary
        answers[id] = summary.map(GitHubItemAnswer.found) ?? .missing
      }
    }
    return GitHubItemsBatch(viewerLogin: data.viewer?.login, answers: answers)
  }

  private struct RepositoryGroup {
    let repo: GitHubRepoName
    var ids: [GitHubItemID]
  }

  /// リポジトリごとにまとめる（現れた順）。引数と読み取りが同じ別名を引くための、唯一の並び。
  private static func repositories(_ ids: [GitHubItemID]) -> [RepositoryGroup] {
    var groups: [RepositoryGroup] = []
    for id in ids {
      if let index = groups.firstIndex(where: { $0.repo == id.repo }) {
        if !groups[index].ids.contains(id) { groups[index].ids.append(id) }
      } else {
        groups.append(RepositoryGroup(repo: id.repo, ids: [id]))
      }
    }
    return groups
  }
}

private struct ItemsResponse: Decodable {
  let data: ItemsData?
}

/// `data`。`viewer` のほかは、リポジトリの別名 → 項目の別名 → 項目（どちらも null がありうる）。
private struct ItemsData: Decodable {
  struct Viewer: Decodable { let login: String? }

  struct Key: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }

  let viewer: Viewer?
  let repositories: [String: [String: ItemNode?]?]

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Key.self)
    viewer = try c.decodeIfPresent(Viewer.self, forKey: Key(stringValue: "viewer"))
    var repositories: [String: [String: ItemNode?]?] = [:]
    for key in c.allKeys where key.stringValue != "viewer" {
      repositories[key.stringValue] = try c.decode([String: ItemNode?]?.self, forKey: key)
    }
    self.repositories = repositories
  }
}

/// `issueOrPullRequest` の 1 項目。
private struct ItemNode: Decodable {
  struct Author: Decodable { let login: String? }
  struct Repository: Decodable { let name: String? }
  enum CodingKeys: String, CodingKey {
    case typename = "__typename"
    case title, state, isDraft, reviewDecision, author, commits, headRefName,
      headRepositoryOwner, headRepository
  }

  let typename: String
  let title: String?
  let state: String?
  let isDraft: Bool?
  let reviewDecision: String?
  let author: Author?
  let commits: GitHubLastCommit?
  let headRefName: String?
  let headRepositoryOwner: Author?
  let headRepository: Repository?

  /// 読めない種別・状態は nil（「無かった」と同じに扱う）。
  var summary: GitHubItemSummary? {
    guard let title, let state else { return nil }
    switch (typename, state) {
    case ("Issue", "OPEN"): return GitHubItemSummary(title: title, state: .open, pullRequest: nil)
    case ("Issue", "CLOSED"):
      return GitHubItemSummary(title: title, state: .closed, pullRequest: nil)
    case ("PullRequest", _):
      guard let prState = GitHubItemSummary.State(rawValue: state) else { return nil }
      return GitHubItemSummary(
        title: title, state: prState,
        pullRequest: GitHubItemSummary.PullRequest(
          isDraft: isDraft ?? false,
          review: reviewDecision.flatMap(GitHubItemSummary.ReviewDecision.init(rawValue:)),
          checks: commits?.checks, author: author?.login, head: head))
    default:
      return nil
    }
  }

  /// head のリポジトリが消えている（owner か名前が欠ける）・ブランチ名が無いなら nil。
  private var head: GitHubBranchRef? {
    guard let headRefName, !headRefName.isEmpty,
      let repo = GitHubRepoName(
        owner: headRepositoryOwner?.login ?? "", name: headRepository?.name ?? "")
    else { return nil }
    return GitHubBranchRef(repo: repo, branch: headRefName)
  }
}

/// `commits(last:1){nodes{commit{statusCheckRollup{state}}}}`。最後のコミットの CI の集約を読む（結び付いた
/// 項目の問い合わせと open 一覧が同じ規則で読む）。
struct GitHubLastCommit: Decodable {
  private let nodes: [LastCommitNode?]?

  var checks: GitHubItemSummary.Checks? {
    switch nodes?.last??.commit.statusCheckRollup?.state {
    case "SUCCESS": .success
    case "FAILURE", "ERROR": .failure
    case "PENDING", "EXPECTED": .pending
    default: nil
    }
  }
}

private struct LastCommitNode: Decodable {
  struct Commit: Decodable { let statusCheckRollup: CheckRollup? }
  let commit: Commit
}

private struct CheckRollup: Decodable {
  let state: String
}
