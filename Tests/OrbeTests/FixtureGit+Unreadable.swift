import Foundation

@testable import Orbe

extension FixtureGit {
  func makeUnreadable() throws {
    try FileManager.default.moveItem(at: gitDir, to: parkedGitDir)
    try Data("x".utf8).write(to: gitDir)
  }

  func makeReadable() throws {
    try FileManager.default.removeItem(at: gitDir)
    try FileManager.default.moveItem(at: parkedGitDir, to: gitDir)
  }

  private var gitDir: URL { directory.appendingPathComponent(".git") }
  private var parkedGitDir: URL { directory.appendingPathExtension("git-parked") }
}
