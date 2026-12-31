import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessTrustBasisTests: OrbeTestCase {
  private var base: URL { TestScratch.caseDir }

  private func folder(_ path: String) throws -> String {
    let url = base.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
  }

  private func repository(_ path: String) throws -> String {
    let url = base.appendingPathComponent(path, isDirectory: true)
    try TempGitRepo.place(at: url)
    return url.path
  }

  private func target(_ path: String) throws -> HarnessRepositoryTarget {
    try XCTUnwrap(HarnessRepositoryTarget.resolve(path: path))
  }

  private func snapshot(
    workspaces: [String] = [], recorded: [String] = [], home: String? = nil,
    isAvailable: Bool = true
  ) throws -> HarnessConfigSnapshot {
    let records = try recorded.map { path in
      let scope = try target(path).scope
      return (scope, HarnessTrustedRepository(scope: scope, trustedAt: Date()))
    }
    return HarnessConfigSnapshot(
      isAvailable: isAvailable, unavailableReason: nil,
      extensions: HarnessExtensionConfigState(
        trustedRepositories: Dictionary(uniqueKeysWithValues: records)),
      workspaceRoots: workspaces, homeDirectory: try home ?? folder("unrelated-home"))
  }

  private enum Basis: Equatable {
    case workspace
    case recorded
    case none
  }

  private func basis(of path: String, in snapshot: HarnessConfigSnapshot) throws -> Basis {
    switch snapshot.trustBasis(of: try target(path)) {
    case .workspace: .workspace
    case .recorded: .recorded
    case nil: .none
    }
  }

  func testAWorkspaceTrustsItsWholeRepositoryButNotOtherRepositoriesInside() throws {
    let repo = try repository("app")
    let nested = try repository("app/vendor/library")
    let subfolder = try folder("app/Sources")
    let worktree = base.appendingPathComponent("worktree").path
    XCTAssertTrue(
      GitRunner.shared.runSync(["worktree", "add", "-q", worktree, "-b", "feat/x"], cwd: repo)
        .isSuccess)
    let snapshot = try snapshot(workspaces: [subfolder])

    XCTAssertEqual(try basis(of: repo, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: subfolder, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: worktree, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: nested, in: snapshot), .none)
    XCTAssertEqual(try basis(of: try folder("elsewhere"), in: snapshot), .none)
  }

  func testAPlainFolderWorkspaceTrustsOnlyItselfAndFollowsALaterGitInit() throws {
    let root = try folder("notes")
    let child = try folder("notes/2026")
    let snapshot = try snapshot(workspaces: [root])

    XCTAssertEqual(try basis(of: root, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: child, in: snapshot), .none)

    try GitFixtureTemplate.git(["init", "-q"], in: root)
    XCTAssertEqual(try basis(of: child, in: snapshot), .workspace)
  }

  func testAWorkspaceLocationThatIsNotAFolderTrustsNothingAboveIt() throws {
    let repo = try repository("app")
    let link = base.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: repo)

    for location in ["\(repo)/removed", "\(repo)/a.txt"] {
      XCTAssertEqual(try basis(of: repo, in: try snapshot(workspaces: [location])), .none, location)
    }
    XCTAssertEqual(try basis(of: repo, in: try snapshot(workspaces: [link])), .workspace)
  }

  func testAWorkspaceInAHomeDirectoryUnderGitTrustsOnlyItsOwnFolder() throws {
    let home = try repository("home")
    let orbe = try folder("home/orbe")
    let downloaded = try folder("home/Downloads/sample")
    let project = try repository("home/github/app")
    let snapshot = try snapshot(workspaces: [home, orbe], home: home)

    XCTAssertEqual(try basis(of: home, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: orbe, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: downloaded, in: snapshot), .none)
    XCTAssertEqual(try basis(of: project, in: snapshot), .none)

    let recorded = try self.snapshot(workspaces: [home], recorded: [downloaded], home: home)
    XCTAssertEqual(try basis(of: home, in: recorded), .workspace)
    XCTAssertEqual(try basis(of: orbe, in: recorded), .recorded, "記録は信頼スコープ全体に及ぶ")
  }

  func testALinkedWorktreeOfTheHomeRepositoryDoesNotTrustTheHomeDirectory() throws {
    let home = try repository("home")
    let downloaded = try folder("home/Downloads/sample")
    let worktree = base.appendingPathComponent("dotfiles-worktree").path
    XCTAssertTrue(
      GitRunner.shared.runSync(["worktree", "add", "-q", worktree, "-b", "feat/x"], cwd: home)
        .isSuccess)
    let snapshot = try snapshot(workspaces: [worktree], home: home)

    XCTAssertEqual(try basis(of: worktree, in: snapshot), .workspace)
    XCTAssertEqual(try basis(of: home, in: snapshot), .none)
    XCTAssertEqual(try basis(of: downloaded, in: snapshot), .none)
  }

  func testTheWorkspaceBasisPrecedesTheRecordAndSurvivesALostDatabase() throws {
    let workspace = try repository("app")
    let recorded = try repository("library")
    let available = try snapshot(workspaces: [workspace], recorded: [workspace, recorded])
    XCTAssertEqual(try basis(of: workspace, in: available), .workspace)
    XCTAssertEqual(try basis(of: recorded, in: available), .recorded)

    let lost = try snapshot(
      workspaces: [workspace], recorded: [recorded], isAvailable: false)
    XCTAssertEqual(try basis(of: workspace, in: lost), .workspace)
    XCTAssertEqual(try basis(of: recorded, in: lost), .none)
  }

  func testAWorkspaceUsesItsOrbeDefinitionsWithoutARecordWhileTheDatabaseIsAvailable() throws {
    let workspace = try repository("app")

    XCTAssertEqual(
      try snapshot(workspaces: [workspace]).extensionCatalogPolicy(
        target: try target(workspace), workspaceId: nil),
      .available(isRepositoryTrusted: true, registeredPlugins: [], disabledPlugins: []))
    guard
      case .unavailable = try snapshot(workspaces: [workspace], isAvailable: false)
        .extensionCatalogPolicy(target: try target(workspace), workspaceId: nil)
    else { return XCTFail("プラグインの無効化を読めないときは .orbe/ を読まない") }
  }
}
