import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `Agent` の入力スキーマ（`prompt` だけ必須、`role`・`cli`・`model`・`skill`・`group`・`resume` は任意）の検証と、
/// 子セッションのツール公開。
///
/// 壊れると何が起きるか: 不正な `cli`・空の `model` を受け付けて子の起動処理まで進む、`cli`・`model` が子の
/// 起動へ届かない、`Agent` を持たない子にも `ListModels` が見えてしまう。
final class HarnessMCPToolRegistryTests: OrbeTestCase {
  private final class Recorder: @unchecked Sendable {
    var agentInputs: [HarnessAgentInput] = []
  }

  private func makeRegistry(
    recorder: Recorder, childAgent: Bool? = nil
  ) -> HarnessMCPToolRegistry {
    let agent: HarnessToolExposure.AgentHandler = { input in
      recorder.agentInputs.append(input)
      return "ok"
    }
    let listModels: HarnessToolExposure.ListModelsHandler = { _ in "{}" }
    let skill: HarnessToolExposure.SkillHandler = { _ in "ok" }
    let askParent: HarnessToolExposure.AskParentHandler = { _ in "ok" }
    let askUser: HarnessToolExposure.AskUserHandler = { _ in "ok" }
    guard let childAgent else {
      return HarnessMCPToolRegistry(
        exposure: .root(
          skill: skill, agent: agent, listModels: listModels, askParent: askParent,
          askUser: askUser))
    }
    return HarnessMCPToolRegistry(
      exposure: .child(
        skill: skill, agent: childAgent ? (agent, listModels) : nil, askParent: askParent,
        askUser: askUser))
  }

  private func call(_ arguments: [String: HarnessJSONValue]) -> HarnessJSONValue {
    .object(["name": .string("Agent"), "arguments": .object(arguments)])
  }

  /// `prompt` だけの新規起動と、`cli`・`model` を含む全引数が子の起動処理へそのまま届く。
  func testAgentAcceptsPromptOnlyAndPassesCLIAndModel() async throws {
    let recorder = Recorder()
    let registry = makeRegistry(recorder: recorder)
    for arguments in [
      ["prompt": HarnessJSONValue.string("調査して")],
      [
        "prompt": .string("実装して"), "role": .string("implementer"), "cli": .string("codex"),
        "model": .string("gpt-5.4"), "skill": .string("ship"), "group": .string("g1"),
      ],
    ] {
      guard case .invoke(let invocation) = registry.prepareCall(params: call(arguments)) else {
        return XCTFail("受け付ける: \(arguments)")
      }
      _ = try await invocation()
    }
    XCTAssertEqual(
      recorder.agentInputs,
      [
        HarnessAgentInput(
          prompt: "調査して", role: nil, cli: nil, model: nil, skill: nil, group: nil, resume: nil),
        HarnessAgentInput(
          prompt: "実装して", role: "implementer", cli: .codex, model: "gpt-5.4", skill: "ship",
          group: "g1", resume: nil),
      ])
  }

  /// 不正な `cli`・空の `model`・未知のキー・`prompt` 欠落は子の起動処理へ届かずツールエラーになる。
  func testAgentRejectsInvalidCLIAndEmptyModel() {
    let recorder = Recorder()
    let registry = makeRegistry(recorder: recorder)
    let invalid: [[String: HarnessJSONValue]] = [
      ["prompt": .string("x"), "cli": .string("gemini")],
      ["prompt": .string("x"), "cli": .int(1)],
      ["prompt": .string("x"), "model": .string("")],
      ["prompt": .string("x"), "kind": .string("codex")],
      ["cli": .string("codex")],
    ]
    for arguments in invalid {
      guard case .toolError = registry.prepareCall(params: call(arguments)) else {
        return XCTFail("ツールエラーになる: \(arguments)")
      }
    }
    XCTAssertTrue(recorder.agentInputs.isEmpty)
  }

  /// `Agent` を持たない子（深さの上限・`allowed-roles` が空）には `Agent` も `ListModels` も公開しない。
  func testChildWithoutAgentHidesAgentAndListModels() {
    let recorder = Recorder()
    let withAgent = makeRegistry(recorder: recorder, childAgent: true)
    let withoutAgent = makeRegistry(recorder: recorder, childAgent: false)
    XCTAssertEqual(
      Set(withAgent.toolNames), ["Skill", "Agent", "ListModels", "AskParent", "AskUserQuestion"])
    XCTAssertEqual(Set(withoutAgent.toolNames), ["Skill", "AskParent", "AskUserQuestion"])
    guard case .protocolError = withoutAgent.prepareCall(params: call(["prompt": .string("x")]))
    else { return XCTFail("未公開の Agent は呼べない") }
  }
}
