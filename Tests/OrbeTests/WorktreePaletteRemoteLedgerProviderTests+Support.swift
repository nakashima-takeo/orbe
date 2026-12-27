import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {

  func makeProvider() -> (WorktreePaletteModel, WorktreePaletteDataProvider) {
    let model = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: root, model: model, localization: LocalizationStore(language: .ja),
      worktreeTemplate: WorktreePathTemplate.defaultTemplate, gitHub: GitHubCLI(),
      openLists: .idle())
    return (model, provider)
  }

  func addRemote(_ name: String, _ repository: String) {
    XCTAssertTrue(git(["remote", "add", name, "https://github.com/\(repository).git"]).isSuccess)
  }

  func addWorktree(_ name: String, branch: String) throws -> String {
    let path = dir.appendingPathComponent(name).path
    XCTAssertTrue(git(["worktree", "add", "-q", "-b", branch, path]).isSuccess)
    return path
  }

  func originUnverified(_ provider: WorktreePaletteDataProvider) -> Bool {
    guard case .settled(let resolved) = provider.facts.remoteLedger else { return false }
    return resolved.repository(forPushRemote: nil) == .unverified
  }

  func stageGh() throws {
    ghDir = dir.appendingPathComponent("gh-\(UUID().uuidString)")
    for sub in ["resolve", "branch"] {
      try FileManager.default.createDirectory(
        at: ghDir.appendingPathComponent(sub), withIntermediateDirectories: true)
    }
    let d = ghDir.path
    let script = """
      #!/bin/sh
      D="\(d)"
      wait_gate() { while [ -e "$D/$1.gate" ]; do sleep 0.05; done; }
      if [ "$1" = "auth" ]; then wait_gate auth; echo token; exit 0; fi
      \(Self.branchPullRequestsScript)
      query=""; o=""; n=""
      while [ $# -gt 0 ]; do
        case "$1" in
          -f|-F)
            case "$2" in query=*) query="${2#query=}" ;; o=*) o="${2#o=}" ;; n=*) n="${2#n=}" ;; esac
            shift ;;
        esac
        shift
      done
      case "$query" in
        *'repository(owner:$o,'*)
          echo "R $o/$n" >> "$D/calls.log"
          wait_gate resolve
          f="$D/resolve/${o}__${n}"
          [ -e "$f" ] || exit 1
          cat "$f"
          [ -e "$f.exit" ] && exit "$(cat "$f.exit")"
          exit 0 ;;
      esac
      echo "U $query" >> "$D/calls.log"
      exit 1
      """
    let gh = ghDir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = ghDir.path
    ShellPATH.shared = ShellPATH(probe: { "\(path):/usr/bin:/bin" })
  }

  private static let branchPullRequestsScript = """
    if [ "$1" = "api" ] && [ "$2" != "graphql" ]; then
      [ "$2 $3 $4 $5" = "--hostname github.com -X GET" ] || exit 1
      head=""; state=""
      repo="${6#repos/}"; repo="${repo%/pulls}"
      shift 6
      while [ $# -gt 0 ]; do
        [ "$1" = "-f" ] || exit 1
        case "$2" in
          head=*:* ) head="${2#head=}" ;;
          state=*) state="${2#state=}" ;;
        esac
        shift 2
      done
      [ -n "$head" ] || exit 1
      echo "H $head" >> "$D/calls.log"
      echo "P $repo $head $state" >> "$D/calls.log"
      wait_gate branch
      branch=$(echo "${head#*:}" | tr / _)
      f="$D/branch/$(echo "$repo" | sed 's|/|__|')__$branch.$state"
      if [ -e "$f" ]; then cat "$f"; else printf '[]'; fi
      [ -e "$f.stderr" ] && cat "$f.stderr" >&2
      [ -e "$f.exit" ] && exit "$(cat "$f.exit")"
      exit 0
    fi
    """

  func answer(_ name: String, found canonical: String, parent: String? = nil) throws {
    let parentField = parent.map { #","parent":{"nameWithOwner":"\#($0)"}"# } ?? ""
    try write(
      #"{"data":{"repository":{"nameWithOwner":"\#(canonical)"\#(parentField)}}}"#,
      to: resolveFile(name))
  }

  func answerNotFound(_ name: String) throws {
    try write(
      #"{"data":{"repository":null},"errors":[{"type":"NOT_FOUND","message":"x"}]}"#,
      to: resolveFile(name))
    try write("1", to: resolveFile(name) + ".exit")
  }

  func resolveFile(_ name: String) -> String {
    ghDir.appendingPathComponent("resolve/\(name.replacingOccurrences(of: "/", with: "__"))").path
  }

  func branchPR(
    _ number: Int, head: String, state: String, from repository: String, base: String = "main",
    createdAt: String? = nil
  ) -> String {
    let repo = GitHubRepoName(nameWithOwner: repository)
    let status = state == "MERGED" ? "closed" : state.lowercased()
    let mergedAt = state == "MERGED" ? #""2026-04-01T00:00:00Z""# : "null"
    let created = createdAt.map { #","created_at":"\#($0)""# } ?? ""
    return """
      {"number":\(number),"state":"\(status)","base":{"ref":"\(base)"},
       "head":{"ref":"\(head)","repo":{"name":"\(repo.name)","owner":{"login":"\(repo.owner)"}}},
       "merged_at":\(mergedAt)\(created)}
      """
  }

  private func branchFile(
    _ head: String, in repository: String?, state: GitHubCLI.PullRequestQueryState
  ) -> String {
    let repo = (repository ?? mine.value).replacingLiteral("/", with: "__")
    let branch = head.replacingLiteral("/", with: "_")
    return ghDir.appendingPathComponent("branch/\(repo)__\(branch).\(state.rawValue)").path
  }

  func serveBranchPullRequests(
    _ head: String, in repository: String? = nil,
    state: GitHubCLI.PullRequestQueryState = .all, _ json: String
  ) throws {
    try write(json, to: branchFile(head, in: repository, state: state))
  }

  func serveUnreachablePullRequests(
    _ head: String, in repository: String? = nil, state: GitHubCLI.PullRequestQueryState = .all
  ) throws {
    let file = branchFile(head, in: repository, state: state)
    try write("", to: file)
    try write("error connecting to api.github.com\n", to: file + ".stderr")
    try write("1", to: file + ".exit")
  }

  func serveTruncatedPullRequests(_ head: String, in repository: String? = nil) throws {
    let prs = (1...100).reversed().map {
      branchPR($0, head: head, state: "OPEN", from: mine.value)
    }
    let page = "[\(prs.joined(separator: ","))]"
    try serveBranchPullRequests(head, in: repository, state: .all, page)
    try serveBranchPullRequests(head, in: repository, state: .open, page)
  }

  func gate(_ kind: String) throws {
    try write("", to: ghDir.appendingPathComponent("\(kind).gate").path)
  }

  func ungate(_ kind: String, in directory: URL? = nil) throws {
    try FileManager.default.removeItem(
      at: (directory ?? ghDir).appendingPathComponent("\(kind).gate"))
  }

  func calls(_ kind: String) -> [String] {
    let text =
      (try? String(contentsOf: ghDir.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
    return text.split(separator: "\n").filter { $0.hasPrefix("\(kind) ") }.map {
      String($0.dropFirst(kind.count + 1))
    }
  }

  func write(_ text: String, to path: String) throws {
    try text.write(toFile: path, atomically: true, encoding: .utf8)
  }

  @discardableResult
  func git(_ args: [String]) -> GitRunner.Output {
    run(args, in: root)
  }

  @discardableResult
  func run(_ args: [String], in cwd: String) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }
}
