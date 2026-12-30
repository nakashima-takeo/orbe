import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessMCPToolRegistryTests: OrbeTestCase {
  private final class Recorder: @unchecked Sendable {
    var agentInputs: [HarnessAgentInput] = []
  }

  private func makeRegistry(recorder: Recorder) -> HarnessMCPToolRegistry {
    let agent: HarnessToolExposure.AgentHandler = { input in
      recorder.agentInputs.append(input)
      return "ok"
    }
    let listModels: HarnessToolExposure.ListModelsHandler = { _ in "{}" }
    let skill: HarnessToolExposure.SkillHandler = { _ in "ok" }
    let askParent: HarnessToolExposure.AskParentHandler = { _ in "ok" }
    let askUser: HarnessToolExposure.AskUserHandler = { _ in "ok" }
    return HarnessMCPToolRegistry(
      exposure: .root(
        skill: skill, agent: agent, listModels: listModels, askParent: askParent,
        askUser: askUser))
  }

  private func call(_ arguments: [String: HarnessJSONValue]) -> HarnessJSONValue {
    .object(["name": .string("Agent"), "arguments": .object(arguments)])
  }

  func testAgentAcceptsPromptOnlyAndPassesTheSpecifiedTarget() async throws {
    let recorder = Recorder()
    let registry = makeRegistry(recorder: recorder)
    let specified: [String: HarnessJSONValue] = [
      "prompt": .string("実装して"), "agent": .string("implementer"), "cli": .string("codex"),
      "model": .string("gpt-5.4"), "effort": .string("high"), "skill": .string("ship"),
      "group": .string("g1"),
    ]
    for arguments in [["prompt": .string("調査して")], specified] {
      guard case .invoke(let invocation) = registry.prepareCall(params: call(arguments)) else {
        return XCTFail("受け付ける: \(arguments)")
      }
      _ = try await invocation()
    }
    XCTAssertEqual(
      recorder.agentInputs,
      [
        HarnessAgentInput(
          prompt: "調査して", agent: nil, cli: nil, model: nil, effort: nil, skill: nil, group: nil,
          resume: nil),
        HarnessAgentInput(
          prompt: "実装して", agent: "implementer", cli: .codex, model: "gpt-5.4", effort: "high",
          skill: "ship", group: "g1", resume: nil),
      ])
    let definition = try XCTUnwrap(
      registry.toolDefinitions.first { $0["name"] == .string("Agent") })
    let offered = try XCTUnwrap(definition["inputSchema"]?["properties"]?.objectValue)
    XCTAssertEqual(
      Set(offered.keys), Set(specified.keys).union(["resume"]), "受け付ける引数だけをすべて示す")
  }

  func testAgentRejectsInvalidCLIAndEmptyStrings() {
    let recorder = Recorder()
    let registry = makeRegistry(recorder: recorder)
    let invalid: [[String: HarnessJSONValue]] = [
      ["prompt": .string("x"), "cli": .string("gemini")],
      ["prompt": .string("x"), "cli": .int(1)],
      ["prompt": .string("x"), "model": .string("")],
      ["prompt": .string("x"), "model": .string("gpt-5.4"), "effort": .string("")],
      ["prompt": .string("x"), "group": .string("")],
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
}
