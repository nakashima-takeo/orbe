import AppKit
import XCTest

@testable import Orbe

@MainActor
final class CompletionControllerTests: OrbeTestCase {
  private func controller() -> CompletionController {
    CompletionController(translucency: ChromeTranslucency())
  }

  private func choice(_ value: String, type: String?) -> CompletionChoice {
    CompletionChoice(value: value, description: "", insertValue: nil, type: type)
  }

  func testNarrowingCompletionsAfterJumpingToTheEndShowsTheNewSelection() throws {
    enableSwiftUIAccessibility()
    let controller = controller()
    func update(_ values: [String]) {
      let result = CompletionResult(
        choices: values.map { choice($0, type: "file") },
        replaceLength: 0, query: "", commandPath: ["cat"])
      controller.update(buffer: "cat ", result: result, replaceStart: 4, replaceEnd: 4)
    }

    let files = (0..<80).map { "file-\($0)" }
    update(files)
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(origin: Self.offscreenOrigin, size: controller.preferredSize),
        styleMask: [.borderless], backing: .buffered, defer: false))
    window.contentView = controller
    let fullHeight = controller.preferredSize.height
    XCTAssertEqual(try accessibilityStaticTexts(in: window).first, files.first)

    for matches in [["alpha", "beta"], []] {
      update(files)
      controller.jumpSelection(1)
      let tail = try accessibilityStaticTexts(in: window)
      XCTAssertEqual(tail.last, files.last)
      XCTAssertLessThan(tail.count, files.count)
      XCTAssertEqual(controller.current?.value, files.last)

      update(matches)
      XCTAssertEqual(try accessibilityStaticTexts(in: window), matches)
      XCTAssertEqual(controller.current?.value, matches.first)
      XCTAssertLessThan(controller.preferredSize.height, fullHeight)
    }
  }

  func testUpdateRanksWithEngineMatchingToken() {
    let controller = controller()
    let result = CompletionResult(
      choices: [choice("main.swift.orig", type: "file"), choice("main.swift", type: "file")],
      replaceLength: 14, query: "main.swift", commandPath: ["cat"])

    controller.update(
      buffer: "cat sub/main.swift", result: result, replaceStart: 4, replaceEnd: 18)

    XCTAssertEqual(controller.current?.value, "main.swift", "engine の照合トークンで完全一致が先頭に来る")
  }

  func testUpdateDerivesLearningScopesFromEngineCommandPath() {
    let controller = controller()
    XCTAssertEqual(
      controller.scopes, CompletionLearning.LearningScopes(staticScope: "", dynamicScope: ""),
      "update 前は何も分かっていない（前提）")

    controller.update(
      buffer: "npm i --sa",
      result: CompletionResult(
        choices: [choice("--save", type: "option")], replaceLength: 4, query: "--sa",
        commandPath: ["npm", "install"]),
      replaceStart: 6, replaceEnd: 10)

    XCTAssertEqual(
      controller.scopes,
      CompletionLearning.LearningScopes(staticScope: "npm install", dynamicScope: "npm"))
  }
}
