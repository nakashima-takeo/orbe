import SwiftUI
import XCTest

@testable import Orbe

/// ジョブの会話のタブ。前のステップが動いている間、次のステップを待つ間、実行が終わった後。
extension DesignFlowSnapshotTests {
  func testHarnessJobStepsFlow() throws {
    let id = UUID()
    let stamp = DesignSceneFixtures.designOpenedAt
    let saved = HarnessSavedConversation(
      id: id.uuidString, cwd: "/Users/demo/github/orbe", workspaceId: UUID(),
      workspaceRootPath: "/Users/demo/github/orbe", title: "nightly-review", createdAt: stamp,
      updatedAt: stamp, closure: nil, approvalPolicy: .auto, origin: .job,
      sessions: [
        HarnessSavedSession(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "claude-opus-4-6", agentSessionId: "a1",
          entries: DesignSceneFixtures.harnessLiveCompletedEntries())
      ])
    let body = HarnessTabBody(
      conversationId: id, cwd: saved.cwd, hostView: HarnessTabHostView(), binding: .dormant)
    defer { body.detachForClose() }
    let localization = LocalizationStore(language: .ja)
    let tab = HarnessStreamModel(body: body, localization: localization)
    body.onChange = { [weak tab] change in
      MainActor.assumeIsolated { tab?.handleBodyChange(change) }
    }
    var shown = DesignSceneFixtures.harnessLiveRunningModel()
    func inEnglish() { localization.language = .en }
    func inJapanese() { localization.language = .ja }
    try flow(
      "harness_job_steps_flow", size: NSSize(width: 920, height: 680),
      render: { harnessFlowStage(shown, localization) }, appearances: [true, false],
      steps: [
        ("step_running", {}),
        (
          "between_steps_ja",
          {
            body.awaitJob(saved)
            shown = tab
          }
        ),
        ("between_steps_en", inEnglish),
        (
          "run_ended_ja",
          {
            inJapanese()
            body.beginConnectTask(initialBinding: .saved(saved)) { _ in Task {} }
          }
        ),
        ("run_ended_en", inEnglish),
      ])
  }
}
