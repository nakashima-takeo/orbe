import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// リポジトリ信頼の取消先の 3 段解決（登録済みスコープへの直接一致 → 実在ディレクトリの 3 点所有解決 → 不在パスの
/// 削除済みルート補完）を固定する。
///
/// 壊れると何が起きるか: `trust list` に出たパスや通常ファイル・削除済みのパスを渡したとき、親ディレクトリの `.git` へ遡上して
/// 別のリポジトリ（親）の信頼を取り消す。削除済みのリポジトリの信頼を `--kind git` の有無で取り消せたり取り消せなかったりする。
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

  /// 親の git リポジトリの中にある、信頼済みの非 git ディレクトリと通常ファイル。登録済みのパスはそれ自身に一致し、
  /// 通常ファイルは親へ遡上しない。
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

  /// 直接一致で記録を取り消したあと、実在ディレクトリで効いている別種の信頼が残っていれば、それを返す。
  func testStillTrustedScopeReportsTheResolvedScopeLeftAfterADirectMatch() throws {
    let repo = try TempGitRepo(name: "coexist")
    let gitScope = git(canonical(repo.dir) + "/.git")
    let directoryScope = directory(canonical(repo.dir))
    let trusted: Set = [gitScope, directoryScope]

    XCTAssertEqual(
      Revocation.resolve(path: repo.root, kind: .directory, trusted: trusted),
      .matched(directoryScope))
    XCTAssertEqual(
      Revocation.stillTrustedScope(
        forPath: repo.root, revoked: directoryScope, remainingTrusted: [gitScope]),
      gitScope)
    XCTAssertNil(
      Revocation.stillTrustedScope(
        forPath: repo.root, revoked: directoryScope, remainingTrusted: []),
      "解決スコープが信頼済みでなければ返さない")
    XCTAssertNil(
      Revocation.stillTrustedScope(
        forPath: repo.root, revoked: gitScope, remainingTrusted: [directoryScope]),
      "取り消したスコープ自身が解決スコープなら返さない")
    XCTAssertNil(
      Revocation.stillTrustedScope(
        forPath: repo.root + "/missing", revoked: directoryScope, remainingTrusted: [gitScope]),
      "不在パスは解決しない")
  }

  func testUntrustedExistingDirectoryReportsItsResolvedScope() throws {
    let repo = try TempGitRepo(name: "untrusted")
    XCTAssertEqual(
      Revocation.resolve(path: repo.root, kind: nil, trusted: []),
      .notTrusted(resolvedScope: git(canonical(repo.dir) + "/.git")))
  }

  /// 同じパスに git と directory の両方の記録があれば、種別の指定なしでは決めない。
  func testBothKindsOnTheSamePathAreAmbiguousWithoutKind() {
    let path = "/gone/both"
    let trusted: Set = [git(path), directory(path)]
    XCTAssertEqual(Revocation.resolve(path: path, kind: nil, trusted: trusted), .ambiguous)
    XCTAssertEqual(
      Revocation.resolve(path: path, kind: .directory, trusted: trusted),
      .matched(directory(path)))
  }

  /// 削除済みのリポジトリ（記録は `git:<root>/.git`）は、ルート・`--kind git`・`.git` のどの指定でも取り消せる。親に生きた
  /// リポジトリがあっても遡上しない。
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
