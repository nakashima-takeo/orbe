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
