import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgyWorktreeTrustTests: OrbeTestCase {
  private var repo: TempGitRepo!
  private var repository = ""
  private var worktree = ""
  private var settings: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    repository = try realPath(repo.root)
    worktree = repo.addWorktree("feature", branch: "feature")
    settings = try XCTUnwrap(AgentRecordRoots.override).agySettingsURL
  }

  private func write(_ text: String) throws {
    try FileManager.default.createDirectory(
      at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: settings)
  }

  private func trust(_ folders: String...) throws {
    let data = try JSONEncoder().encode(["trustedWorkspaces": folders])
    try write(try XCTUnwrap(String(bytes: data, encoding: .utf8)))
  }

  private func folderToTrust(_ folder: String) -> String? {
    AgyWorktreeTrust.folderToTrust(startingIn: folder, settings: settings)
  }

  func testTheTopOfAWorktreeInheritsTheTrustOfItsRepository() throws {
    let real = try realPath(worktree)
    try trust("/elsewhere", repository)
    XCTAssertEqual(folderToTrust(worktree), real)
    XCTAssertEqual(folderToTrust(real), real)

    let managed = TestScratch.caseDir.appendingPathComponent("managed-settings.json")
    try FileManager.default.moveItem(at: settings, to: managed)
    try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: managed)
    XCTAssertEqual(folderToTrust(worktree), real, "別の場所で管理している設定へのリンク")

    let nested = worktree + "/nested"
    try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)
    XCTAssertNil(folderToTrust(nested), "agy は、信頼済みのフォルダの下の階層でも確認を出す")
  }

  func testAWorktreeIsTheSameFolderHoweverItsNameIsComposed() throws {
    let guide = repo.addWorktree("ガイド", branch: "guide")
    let real = try realPath(guide)
    try trust(repository)
    for spelling in [
      guide.precomposedStringWithCanonicalMapping, guide.decomposedStringWithCanonicalMapping,
    ] {
      let trusted = try XCTUnwrap(folderToTrust(spelling), "\(spelling.utf8.count) バイトの表記")
      XCTAssertEqual(Array(trusted.utf8), Array(real.utf8), "agy が比べる、ディスク上の表記で渡す")
    }
  }

  func testATrustedPathStandsOnlyForTheFolderItSpells() throws {
    try trust(repository)
    XCTAssertNotNil(folderToTrust(worktree), "前提: 本体の実際のパス")

    let linked = try realPath(TestScratch.caseDir.path) + "/linked"
    try FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: repository)
    for (spelling, path) in [
      ("信頼済みのパスが、信頼していないリポジトリへのリンクに置き換わった", linked),
      (".. を含む", repository + "/../" + repo.dir.lastPathComponent),
      ("末尾に / が付く", repository + "/"),
    ] {
      try trust(path)
      XCTAssertNil(folderToTrust(worktree), spelling)
    }
  }

  func testNothingIsTrustedUnlessTheRepositoryItselfIs() throws {
    XCTAssertNil(folderToTrust(worktree), "設定ファイルが無い")

    let bare = TestScratch.caseDir.appendingPathComponent("bare").path
    let worktreeOfBare = TestScratch.caseDir.appendingPathComponent("worktree-of-bare").path
    XCTAssertTrue(repo.git(["clone", "-q", "--bare", repo.root, bare]).isSuccess)
    XCTAssertTrue(
      repo.git(["worktree", "add", "-q", "-b", "side", worktreeOfBare], in: bare).isSuccess)
    try trust("/elsewhere", try realPath(TestScratch.caseDir.path))
    XCTAssertNil(folderToTrust(worktree), "信頼済みなのは、本体のリポジトリの親フォルダ")
    XCTAssertNil(folderToTrust(worktreeOfBare), "本体の作業フォルダが無い bare リポジトリ")

    for broken in [
      "", "{", #"{"theme":"dark"}"#, #"{"trustedWorkspaces":"\#(repository)"}"#,
      #"{"trustedWorkspaces":["\#(repository)",1]}"#,
    ] {
      try write(broken)
      XCTAssertNil(folderToTrust(worktree), broken)
    }
  }

  func testAFolderThatOnlyPointsAtATrustedRepositoryIsNotTrusted() throws {
    try trust(repository)
    XCTAssertNotNil(folderToTrust(worktree), "前提: 本物の worktree")
    let files = FileManager.default
    let repositoryGit = repo.root + "/.git"
    for (pointer, place) in [
      ("worktree の .git のコピー", { try files.copyItem(atPath: self.worktree + "/.git", toPath: $0) }),
      (
        "本体の git ディレクトリを指す .git",
        { try Data("gitdir: \(repositoryGit)\n".utf8).write(to: URL(fileURLWithPath: $0)) }
      ),
      (
        "本体の git ディレクトリへのリンク",
        { try files.createSymbolicLink(atPath: $0, withDestinationPath: repositoryGit) }
      ),
    ] as [(String, (String) throws -> Void)] {
      let impostor = TestScratch.caseDir.appendingPathComponent(UUID().uuidString).path
      try files.createDirectory(atPath: impostor, withIntermediateDirectories: true)
      try place(impostor + "/.git")
      XCTAssertNil(folderToTrust(impostor), pointer)
    }
  }

  func testOnlyAPlainVersionFrom1_5_32IsSupported() {
    for (output, expected) in [
      ("1.5.32\n", true), ("1.10.0\n", true), ("2.0.0\n", true),
      ("1.5.31\n", false), ("1.5.9\n", false),
      ("", nil), ("1.6\n", nil), ("agy 1.6.7\n", nil), ("1.6.7-beta\n", nil),
    ] as [(String, Bool?)] {
      XCTAssertEqual(
        AgyWorktreeTrust.isSupported(versionOutput: Data(output.utf8)), expected, output)
    }
  }
}

func realPath(_ path: String) throws -> String {
  let resolved = try XCTUnwrap(realpath(path, nil))
  defer { free(resolved) }
  return String(cString: resolved)
}
