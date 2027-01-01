import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  func testRelativeAgyJobUsesModelsFromItsOwnWorkingDirectory() throws {
    try checkConversationModels(first: "./bin/agy acp", second: "./bin/agy acp")
  }

  func testAgyJobUsesTheModelsOfItsDataDirectory() throws {
    let command =
      #"\#(ShellWord.quoted(TestScratch.caseDir.path))/bin/agy acp --gemini-dir "$PWD/.gemini""#
    try checkConversationModels(first: command, second: command)
  }

  func testAgyJobRetainsUnprobeableModelsAfterAnotherAdapterReportsModels() throws {
    let second = ShellWord.quoted(TestScratch.caseDir.path) + "/other/bin/agy acp"
    try checkConversationModels(first: "./bin/agy acp", second: second)
  }

  private func checkConversationModels(first: String, second: String) throws {
    try Support.stageBundledOrbeMcp()
    let root = TestScratch.caseDir
    let other = root.appendingPathComponent("other")
    let runtime = harness
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = id == Self.workspace ? first : second
      return EffectiveSettings(layer)
    }
    defer { Support.shutdownAll(runtime.hubRegistry) }
    for dir in [root, other] {
      try HarnessAdapterTestSupport.makeExecutable(
        in: dir.appendingPathComponent("bin"), name: "agy",
        body: """
          #!/bin/sh
          case "$PWD" in */other) model=gemini-x ;; *) model=gemini-y ;; esac
          exec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model "$model"
          """)
    }
    func open(_ dir: URL, _ workspace: UUID) throws {
      _ = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            cwd: dir.path, workspaceId: workspace, kind: .agy, model: "fake-small",
            launcher: runtime.makeAdapterLauncher {
              runtime.effectiveSettingsForWorkspace(workspace)
            }))
      }
    }
    openRunner()
    try register("named", steps: [Self.agent("a", "!say y", ["cli": "agy", "model": "gemini-y"])])
    for closed in [true, false] {
      try open(root, Self.workspace)
      try open(other, UUID())
      if closed { Support.shutdownAll(runtime.hubRegistry) }
      let run = try ended(start("named"))
      XCTAssertEqual(run.status, .succeeded, run.steps["a"]?.reason ?? "")
      XCTAssertEqual(run.result("a")?.output, "y")
    }
  }
}
