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
    ghDir = dir.appendingPathComponent("gh")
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
      if [ "$1" = "pr" ] || [ "$1" = "-R" ]; then
        head=""; repo=""
        while [ $# -gt 0 ]; do
          [ "$1" = "--head" ] && head="$2"
          [ "$1" = "-R" ] && repo="${2#github.com/}"
          shift
        done
        echo "H $head" >> "$D/calls.log"
        [ -n "$repo" ] && echo "P $repo $head" >> "$D/calls.log"
        wait_gate branch
        f="$D/branch/$(echo "$head" | tr / _)"
        r="$D/branch/$(echo "$repo" | sed 's|/|__|')__$(echo "$head" | tr / _)"
        [ -n "$repo" ] && [ -e "$r" ] && f="$r"
        if [ -e "$f" ]; then cat "$f"; else printf '[]'; fi
        [ -e "$f.stderr" ] && cat "$f.stderr" >&2
        [ -e "$f.exit" ] && exit "$(cat "$f.exit")"
        exit 0
      fi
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
    _ number: Int, head: String, state: String, from repository: String, createdAt: String? = nil
  ) -> String {
    let parts = repository.split(separator: "/").map(String.init)
    return #"{"number":\#(number),"headRefName":"\#(head)","state":"\#(state)","#
      + #""baseRefName":"main","headRepositoryOwner":{"login":"\#(parts[0])"},"#
      + #""headRepository":{"name":"\#(parts[1])"}"#
      + (createdAt.map { #","createdAt":"\#($0)""# } ?? "") + "}"
  }

  func serveBranchPullRequests(_ head: String, in repository: String, _ json: String) throws {
    try write(
      json,
      to: ghDir.appendingPathComponent(
        "branch/\(repository.replacingOccurrences(of: "/", with: "__"))__"
          + head.replacingOccurrences(of: "/", with: "_")
      ).path)
  }

  func serveBranchPullRequests(_ head: String, _ json: String) throws {
    try write(
      json,
      to: ghDir.appendingPathComponent("branch/\(head.replacingOccurrences(of: "/", with: "_"))")
        .path)
  }

  func gate(_ kind: String) throws {
    try write("", to: ghDir.appendingPathComponent("\(kind).gate").path)
  }

  func ungate(_ kind: String) throws {
    try FileManager.default.removeItem(at: ghDir.appendingPathComponent("\(kind).gate"))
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
