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

    XCTAssertEqual(commands(.claude, names).map(\.name), ["status", "schedule"])
    XCTAssertEqual(commands(.codex, names).map(\.name), ["schedule", "loop"])
    XCTAssertEqual(commands(.agy, names).map(\.name), ["status", "loop"])
  }

  func testCodexSkillsAreInvokedByMentionAndBuiltinsWinSameName() {
    let commands = commands(
      .codex, ["review", "$review", "$deploy", "$plugin:skill-1", "$home", "$日本語", "$a.b", "$"])

    XCTAssertEqual(commands.map(\.name), ["review", "deploy", "plugin:skill-1"])
    XCTAssertEqual(commands.map(\.invocation), ["/review", "$deploy", "$plugin:skill-1"])
    XCTAssertEqual(commands.first?.description, "説明 review")
    XCTAssertEqual(
      self.commands(.claude, ["$deploy"]).map(\.invocation), ["/$deploy"],
      "codex 以外の CLI では `$` を読み替えない")
  }

  func testPromptRewritesOnlyHumanInputThatStartsWithListedSkill() {
    let commands = commands(.codex, ["$deploy", "compact"])
    func prompt(_ delivery: HarnessDelivery) -> String { delivery.promptText(using: commands) }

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
