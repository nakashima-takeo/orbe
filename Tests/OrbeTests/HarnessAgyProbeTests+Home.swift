import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAgyProbeTests {
  func testHomeAssignmentSelectsTheSameProfileForBothQueriesOnlyWithAbsoluteHome() throws {
    let root = TestScratch.caseDir
    let home = root.appendingPathComponent("profile")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try "personal\n".write(
      to: home.appendingPathComponent("name"), atomically: true, encoding: .utf8)
    let wrapper = try HarnessAdapterTestSupport.makeExecutable(
      in: root, name: "my-wrapper",
      body: "#!/bin/sh\nread -r PROFILE < \"$HOME/name\" || exit 1\n" + Self.script)
    let path = "\(root.path):/usr/bin"
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["HOME": root.path])
    for prefix in ["", "env "] {
      func command(_ home: String) -> String {
        "\(prefix)HOME=\(ShellWord.quoted(home)) \(ShellWord.quoted(wrapper.path)) acp"
      }
      let result = try fetch(resolver, path: path, custom: command(home.path))
      guard case .fetched(let choice, _, _) = result.models,
        case .loaded(let pools, _) = result.usage
      else { return XCTFail("\(result)") }
      XCTAssertEqual(choice.options.map(\.value), ["personal"])
      XCTAssertEqual(pools.map(\.id), ["personal"])
      let relative = command("./profile")
      XCTAssertFalse(supportsProbe(relative, path: path, resolver: resolver))
      let skipped = try fetch(resolver, path: path, custom: relative)
      XCTAssertEqual(skipped.usage, .notQueried)
    }
  }
}

extension HarnessAgyProbeTests {
  func testQuotedHomeExpansionUsesTheConversationProfileOnlyWithAnAbsoluteOriginalHome() throws {
    let root = TestScratch.caseDir
    let wrapper = try HarnessAdapterTestSupport.makeExecutable(
      in: root, name: "agy",
      body: """
        #!/bin/sh
        [ "$HOME" = \(ShellWord.quoted(root.path + "/work")) ] || exit 1
        PROFILE=work
        if [ "$1" = acp ]; then echo "$PROFILE"; exit; fi
        """ + "\n" + Self.script)
    let path = "\(root.path):/usr/bin"
    let resolver = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["HOME": root.path])
    let relative = HarnessAdapterResolver(
      adaptersFolder: { nil }, baseEnvironment: ["HOME": "./user"])
    for assignment in [#"HOME="$HOME/work""#, #"env HOME="${HOME}/work""#] {
      let custom = "\(assignment) \(ShellWord.quoted(wrapper.path)) acp"
      let launch = try resolver.resolveCommand(for: .agy, customCommand: custom, path: path)
      let run = try HarnessTestSupport.awaitResult {
        await HarnessAgyCommand.run(command: launch, timeout: 10, stoppers: .init())
      }
      guard case .finished(let output) = run else { return XCTFail(custom) }
      XCTAssertEqual(String(bytes: output.stdout.data, encoding: .utf8), "work\n")
      let result = try fetch(resolver, path: path, custom: custom)
      guard case .fetched(let models, _, _) = result.models,
        case .loaded(let pools, _) = result.usage
      else { return XCTFail(custom) }
      XCTAssertEqual(models.options.map(\.value), ["work"])
      XCTAssertEqual(pools.map(\.id), ["work"])
      XCTAssertFalse(supportsProbe(custom, path: path, resolver: relative))
      XCTAssertEqual(try fetch(relative, path: path, custom: custom).usage, .notQueried)
      XCTAssertFalse(supportsProbe("HOME=/other " + custom, path: path, resolver: resolver))
    }
  }
}
