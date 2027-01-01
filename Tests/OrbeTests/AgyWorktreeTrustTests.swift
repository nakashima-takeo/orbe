import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgyWorktreeTrustTests: OrbeTestCase {
  private var repo: TempGitRepo!
  private var worktree = ""
  private var settings: URL!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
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
    try trust("/elsewhere", repo.root)
    XCTAssertEqual(folderToTrust(worktree), real)

    try trust(try realPath(repo.root))
    XCTAssertEqual(folderToTrust(real), real, "agy は、カレントフォルダの実際のパスで記録し、比べる")

    let nested = worktree + "/nested"
    try FileManager.default.createDirectory(atPath: nested, withIntermediateDirectories: true)
    XCTAssertNil(folderToTrust(nested), "agy は、信頼済みのフォルダの下の階層でも確認を出す")
    XCTAssertNil(folderToTrust(repo.root), "本体は、agy が自分で判断する")
  }

  func testNothingIsTrustedUnlessTheRepositoryItselfIs() throws {
    XCTAssertNil(folderToTrust(worktree), "設定ファイルが無い")

    try trust("/elsewhere", URL(fileURLWithPath: repo.root).deletingLastPathComponent().path)
    XCTAssertNil(folderToTrust(worktree), "本体のフォルダが一覧に無い")

    for broken in [
      "", "{", #"{"theme":"dark"}"#, #"{"trustedWorkspaces":"\#(repo.root)"}"#,
      #"{"trustedWorkspaces":["\#(repo.root)",1]}"#,
    ] {
      try write(broken)
      XCTAssertNil(folderToTrust(worktree), broken)
    }
  }

  func testAFolderThatOnlyPointsAtATrustedRepositoryIsNotTrusted() throws {
    try trust(repo.root)
    let impostor = TestScratch.caseDir.appendingPathComponent("impostor", isDirectory: true)
    try FileManager.default.createDirectory(at: impostor, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
      atPath: worktree + "/.git", toPath: impostor.appendingPathComponent(".git").path)

    XCTAssertNotNil(folderToTrust(worktree), "前提: 同じ .git を持つ本物の worktree")
    XCTAssertNil(folderToTrust(impostor.path))
  }

  func testTheUsersSettingsStayUntouched() throws {
    try write(#"{ "trustedWorkspaces" : ["\#(repo.root)"], "theme":"dark" }"#)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600, .modificationDate: Date(timeIntervalSince1970: 1_000)],
      ofItemAtPath: settings.path)
    let content = try Data(contentsOf: settings)

    XCTAssertNotNil(folderToTrust(worktree))

    XCTAssertEqual(try Data(contentsOf: settings), content)
    let attributes = try FileManager.default.attributesOfItem(atPath: settings.path)
    XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    XCTAssertEqual(attributes[.modificationDate] as? Date, Date(timeIntervalSince1970: 1_000))
  }

  func testOnlyAPlainVersionFrom1_5_32IsSupported() {
    for (output, expected) in [
      ("1.5.32\n", true), ("1.6.7\n", true), ("1.10.0", true), ("2.0.0", true),
      ("1.5.31\n", false), ("1.5.9", false), ("0.9.99", false),
      ("", nil), ("1.6", nil), ("1.6.7.1", nil), ("agy 1.6.7", nil), ("1.6.7-beta", nil),
      ("1.+6.7", nil),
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
