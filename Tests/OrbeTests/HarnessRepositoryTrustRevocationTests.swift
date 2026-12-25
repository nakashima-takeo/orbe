import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessRepositoryTrustRevocationTests: OrbeTestCase {
  private typealias Revocation = HarnessRepositoryTrustRevocation

  private func canonical(_ url: URL) -> String {
    HarnessRepositoryScope.canonicalizeMacOSPrefix(url.resolvingSymlinksInPath().path)
  }

  private func git(_ path: String) -> HarnessRepositoryScope {
    HarnessRepositoryScope(kind: .git, path: path)!
  }

  private func directory(_ path: String) -> HarnessRepositoryScope {
    HarnessRepositoryScope(kind: .directory, path: path)!
  }

  func testRegisteredScopeWinsAndRegularFilesNeverClimbToTheParentRepository() throws {
    let parent = try TempGitRepo(name: "parent")
    let nested = parent.dir.appendingPathComponent("tools")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let parentScope = git(canonical(parent.dir) + "/.git")
    let nestedScope = directory(canonical(nested))
    let trusted: Set = [parentScope, nestedScope]

    XCTAssertEqual(
      Revocation.resolve(path: nested.path, kind: nil, trusted: trusted), .matched(nestedScope))
    XCTAssertEqual(
      Revocation.resolve(path: nested.path + "//", kind: nil, trusted: trusted),
      .matched(nestedScope), "末尾の / は除いて照合する")
    XCTAssertEqual(
      Revocation.resolve(path: parent.root + "/a.txt", kind: nil, trusted: trusted),
      .notTrusted(resolvedScope: nil), "通常ファイルは親リポジトリへ解決しない")
    XCTAssertEqual(
      Revocation.resolve(path: parent.root, kind: nil, trusted: trusted), .matched(parentScope),
      "実在ディレクトリは 3 点所有検証で git スコープへ解決する")
    XCTAssertEqual(
      Revocation.resolve(path: parent.root, kind: .directory, trusted: trusted),
      .notTrusted(resolvedScope: nil), "解決した種別が指定と違えば取り消さない")
    XCTAssertEqual(
      Revocation.resolve(path: nested.path, kind: nil, trusted: [parentScope]),
      .matched(parentScope), "未登録のサブディレクトリは worktree ルートのスコープへ解決する")
  }

  func testRemainingTrustReportsTheResolvedScopeAndItsBasis() throws {
    let repo = try TempGitRepo(name: "coexist")
    let gitScope = git(canonical(repo.dir) + "/.git")
    let directoryScope = directory(canonical(repo.dir))
    let trusted: Set = [gitScope, directoryScope]

    XCTAssertEqual(
      Revocation.resolve(path: repo.root, kind: .directory, trusted: trusted),
      .matched(directoryScope))
    func config(
      _ scopes: [HarnessRepositoryScope], workspaceRoots: [String] = []
    ) -> HarnessConfigSnapshot {
      let records = scopes.map {
        ($0, HarnessTrustedRepository(scope: $0, trustedAt: Date(timeIntervalSince1970: 0)))
      }
      return HarnessConfigSnapshot(
        isAvailable: true, unavailableReason: nil,
        extensions: HarnessExtensionConfigState(
          trustedRepositories: Dictionary(uniqueKeysWithValues: records)),
        workspaceRoots: workspaceRoots)
    }

    let recorded = Revocation.remainingTrust(forPath: repo.root, config: config([gitScope]))
    XCTAssertEqual(recorded?.scope, gitScope)
    guard case .recorded? = recorded?.basis else {
      return XCTFail("記録による信頼を期待: \(String(describing: recorded))")
    }
    XCTAssertNil(
      Revocation.remainingTrust(forPath: repo.root, config: config([directoryScope])),
      "解決スコープが信頼済みでなければ返さない")
    let workspace = Revocation.remainingTrust(
      forPath: repo.root, config: config([], workspaceRoots: [repo.root]))
    XCTAssertEqual(workspace?.scope, gitScope)
    XCTAssertEqual(workspace?.basis, .workspace)
    XCTAssertNil(
      Revocation.remainingTrust(forPath: repo.root + "/missing", config: config([gitScope])),
      "不在パスは解決しない")
  }

  func testUntrustedExistingDirectoryReportsItsResolvedScope() throws {
    let repo = try TempGitRepo(name: "untrusted")
    XCTAssertEqual(
      Revocation.resolve(path: repo.root, kind: nil, trusted: []),
      .notTrusted(resolvedScope: git(canonical(repo.dir) + "/.git")))
  }

  func testBothKindsOnTheSamePathAreAmbiguousWithoutKind() {
    let path = "/gone/both"
    let trusted: Set = [git(path), directory(path)]
    XCTAssertEqual(Revocation.resolve(path: path, kind: nil, trusted: trusted), .ambiguous)
    XCTAssertEqual(
      Revocation.resolve(path: path, kind: .directory, trusted: trusted),
      .matched(directory(path)))
  }

  func testDeletedRepositoryIsRevocableByRootWithoutClimbing() throws {
    let parent = try TempGitRepo(name: "live-parent")
    let deletedRoot = parent.root + "/deleted"
    let deletedScope = git(canonical(parent.dir) + "/deleted/.git")
    let parentScope = git(canonical(parent.dir) + "/.git")
    let trusted: Set = [deletedScope, parentScope]

    XCTAssertEqual(
      Revocation.resolve(path: deletedRoot, kind: nil, trusted: trusted), .matched(deletedScope))
    XCTAssertEqual(
      Revocation.resolve(path: deletedRoot + "/", kind: .git, trusted: trusted),
      .matched(deletedScope))
    XCTAssertEqual(
      Revocation.resolve(path: deletedRoot + "/.git", kind: nil, trusted: trusted),
      .matched(deletedScope))
    XCTAssertEqual(
      Revocation.resolve(path: deletedRoot, kind: .directory, trusted: trusted),
      .notTrusted(resolvedScope: nil))
    XCTAssertEqual(
      Revocation.resolve(path: parent.root + "/missing", kind: nil, trusted: trusted),
      .notTrusted(resolvedScope: nil), "不在パスから親リポジトリの信頼へ遡上しない")
  }
}
