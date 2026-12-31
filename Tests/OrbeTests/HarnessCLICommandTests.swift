import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class HarnessCLICommandTests: OrbeTestCase {
  private func commands(
    _ kind: HarnessAgentKind, _ names: [String]
  ) -> [HarnessCLICommand] {
    kind.cliCommands(from: names.map { .init(name: $0, description: "説明 \($0)") })
  }

  func testCommandNameHiddenForOneCLIStaysAvailableInTheOthers() {
    let names = ["status", "schedule", "loop"]
    func available(_ kind: HarnessAgentKind) -> [String] {
      commands(kind, names).filter { !$0.isHidden }.map(\.name)
    }

    XCTAssertEqual(available(.claude), ["status", "schedule"])
    XCTAssertEqual(available(.codex), ["schedule", "loop"])
    XCTAssertEqual(available(.agy), ["status", "loop"])
  }

  func testCodexSkillsAreInvokedByMentionUnlessAvailableBuiltinHasSameName() {
    let commands = commands(
      .codex,
      [
        "review", "status", "$review", "$status", "$deploy", "$plugin:skill-1", "$home", "$日本語",
        "$a.b", "$",
      ])

    XCTAssertEqual(commands.map(\.name), ["review", "status", "deploy", "plugin:skill-1"])
    XCTAssertEqual(
      commands.map(\.invocation), ["/review", "$status", "$deploy", "$plugin:skill-1"])
    XCTAssertEqual(commands.first?.description, "説明 review")
    XCTAssertEqual(
      self.commands(.claude, ["$deploy"]).map(\.invocation), ["/$deploy"],
      "codex 以外の CLI では `$` を読み替えない")
  }

  func testPromptRewritesOnlyHumanInputThatStartsWithListedSkill() {
    let commands = commands(.codex, ["$deploy", "compact"])
    func prompt(_ delivery: HarnessDelivery) -> String {
      delivery.promptText(using: commands, mcpNames: [:])
    }

    XCTAssertEqual(
      prompt(HarnessMessages.humanMessage(" \n/deploy  prod\n2 \n")), "$deploy  prod\n2")
    XCTAssertEqual(prompt(HarnessMessages.humanMessage(" /compact ")), "/compact")
    XCTAssertEqual(prompt(HarnessMessages.humanMessage("/unknown a")), "/unknown a")
    XCTAssertEqual(prompt(HarnessMessages.humanMessage(" a /deploy ")), " a /deploy ")
    XCTAssertEqual(prompt(HarnessMessages.humanMessage("/ deploy")), "/ deploy")
    XCTAssertEqual(prompt(HarnessMessages.jobPrompt("/deploy")), "/deploy")
    XCTAssertEqual(
      prompt(HarnessMessages.childResumePrompt(prompt: "/deploy")), "/deploy", "親からの依頼は対象外")
  }
}
