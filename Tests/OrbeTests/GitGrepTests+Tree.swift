import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitGrepTests {
  private func grep(_ root: String, _ query: SearchQuery = SearchQuery(pattern: "needle")) throws
    -> (paths: Set<String>, output: GitRunner.Output)
  {
    let lock = NSLock()
    var parser = GitGrep.Parser()
    var paths: Set<String> = []
    var ended: GitRunner.Output?
    _ = GitRunner.shared.stream(
      GitGrep.arguments(pattern: try query.compiled().pcre), cwd: root,
      environment: GitGrep.environment,
      onOutput: { data in lock.withLock { paths.formUnion(parser.feed(data).map(\.path)) } },
      completion: { output in lock.withLock { ended = output } })
    sleepUntil(20) { lock.withLock { ended != nil } }
    return try lock.withLock { (paths, try XCTUnwrap(ended, "git grep が終わらない")) }
  }

  private func layTree(at root: String) throws -> (found: Set<String>, defaultExcluded: [String]) {
    let found: Set<String> = [
      "src/tracked.txt", "new.txt", "sub/keep.txt", "inner/in.txt", "日本/ファイル.txt", "we\nird.txt",
    ]
    let defaultExcluded = [
      "node_modules/pkg/i.js", "deep/bower_components/x.js", ".DS_Store", "q.code-search",
    ]
    for path in found.union(defaultExcluded).union(["ignored.txt", "sub/x.log", "inner/secret.txt"])
    {
      try write(root, path, "a needle here\n")
    }
    try write(root, ".gitignore", "ignored.txt\n")
    try write(root, "sub/.gitignore", "*.log\n")
    try write(root, "inner/.gitignore", "secret.txt\n")
    let binary = URL(fileURLWithPath: root).appendingPathComponent("bin.dat")
    try (Data("needle".utf8) + Data([0, 1, 2])).write(to: binary)
    XCTAssertTrue(
      GitRunner.shared.runSync(["init", "-q"], cwd: root + "/inner").isSuccess, "入れ子のリポジトリ")
    try write(root, "inner/.git/needle.txt", "needle\n")
    return (found, defaultExcluded)
  }

  private func write(_ root: String, _ path: String, _ text: String) throws {
    let url = URL(fileURLWithPath: root).appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func testAManagedRootSearchesTheWorkingTreeMinusWhatIsIgnoredOrExcluded() throws {
    let repo = try TempGitRepo()
    let tree = try layTree(at: repo.root)
    try write(repo.root, "excluded.txt", "needle\n")
    try write(repo.root, ".git/info/exclude", "excluded.txt\n")
    XCTAssertTrue(repo.git(["add", "src/tracked.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "tracked"]).isSuccess)

    let result = try grep(repo.root)
    XCTAssertEqual(result.paths, tree.found)
    XCTAssertEqual(result.output.status, 0)
    for path in tree.defaultExcluded { XCTAssertTrue(DefaultExcludes.contains(path), path) }
    for path in tree.found { XCTAssertFalse(DefaultExcludes.contains(path), path) }
  }

  func testAnUnmanagedRootIsSearchedTheSameWay() throws {
    let dir = TestScratch.caseDir.appendingPathComponent(
      "orbe-plain-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let root = GitWorktreeRoot.normalizedPath(dir.path)
    let tree = try layTree(at: root)

    XCTAssertEqual(try grep(root).paths, tree.found)
  }

  func testIgnoringCaseReachesBeyondAsciiWithoutALocaleInTheAppEnvironment() throws {
    let repo = try TempGitRepo()
    try write(repo.root, "de.txt", "ÄRGER\n")
    TestEnvironment.set(["LANG": nil, "LC_ALL": nil, "LC_CTYPE": nil])

    XCTAssertEqual(try grep(repo.root, SearchQuery(pattern: "ärger")).paths, ["de.txt"])
  }

  func testNoMatchIsNotAnErrorButARefusedPatternIs() throws {
    let repo = try TempGitRepo()

    let none = try grep(repo.root, SearchQuery(pattern: "absent"))
    XCTAssertEqual(none.paths, [])
    XCTAssertNil(GitGrep.failure(of: none.output))

    let refused = try grep(repo.root, SearchQuery(pattern: "(?w)one", isRegex: true))
    guard case .refused(let reason) = GitGrep.failure(of: refused.output) else {
      return XCTFail("git が断った式はエラーになる: \(refused.output)")
    }
    XCTAssertTrue(reason.hasPrefix("fatal:"), reason)
  }

  func testTheDiskMatchesWordBoundariesAndLineEndsLikeTheOpenDocuments() throws {
    let repo = try TempGitRepo()
    try write(repo.root, "crlf.txt", "x foo\r\n")
    try write(repo.root, "accent.txt", "éfoo x\n")
    try write(repo.root, "plain.txt", "foo bar\n")

    XCTAssertEqual(
      try grep(repo.root, SearchQuery(pattern: "foo", wholeWord: true)).paths,
      ["crlf.txt", "plain.txt"], "`éfoo` の中の `foo` は単語ではない")
    XCTAssertEqual(
      try grep(repo.root, SearchQuery(pattern: "foo$", isRegex: true)).paths, ["crlf.txt"],
      "CRLF の行末にも `$` が当たる")
  }
}
