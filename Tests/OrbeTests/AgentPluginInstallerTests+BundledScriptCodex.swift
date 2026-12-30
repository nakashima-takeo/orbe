import XCTest

extension AgentPluginInstallerTests {
  private var codexListCalls: [String] {
    ["plugin marketplace add \(pkg.path)", "plugin list --json --marketplace orbe-agent"]
  }

  private var codexInstallCalls: [String] {
    codexListCalls + ["plugin add orbe-agent@orbe-agent"]
  }

  private static let codexInstallTiming = """
    完了直後の呼び出し列に plugin add が反映されない場合、次のテストも同じ時点では不実行を判定できません。
    testDisabledCodexPluginIsUnchanged
    testInvalidCodexListJSONPreventsInstallation
    testMissingCodexInstalledArrayPreventsInstallation
    testCodexInstalledObjectInsteadOfArrayPreventsInstallation
    testFailedCodexListPreventsInstallationEvenWithValidJSON
    testFailedCodexListIsAnErrorEvenWhenItShowsTheDisabledPlugin
    testCodexListTimeoutPreventsInstallationEvenWithValidJSON
    """

  private static let disabledCodexList = """
    {"installed":[{"pluginId":"orbe-agent@orbe-agent","enabled":false}]}
    """

  func testCodexNotDisabledIsReinstalled() throws {
    let run = try runWithPluginList(
      "codex", list: #"{"installed":[{"pluginId":"orbe-agent@orbe-agent","enabled":true}]}"#)
    XCTAssertEqual(run.log, ["start codex", "ok codex", "complete"])
    XCTAssertEqual(run.calls, codexInstallCalls, Self.codexInstallTiming)
  }

  func testDisabledCodexPluginIsUnchanged() throws {
    let run = try runWithPluginList("codex", list: Self.disabledCodexList)
    XCTAssertEqual(run.log, ["start codex", "ok codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testCodexReinstallsWhenOnlyOtherPluginIDsAreDisabled() throws {
    let run = try runWithPluginList(
      "codex",
      list: """
        {"installed":[
          {"pluginId":"orbe-agent-dev@orbe-agent-dev","enabled":false},
          {"pluginId":"orbe-agent@orbe-agent-dev","enabled":false}
        ]}
        """)
    XCTAssertEqual(run.log, ["start codex", "ok codex", "complete"])
    XCTAssertEqual(run.calls, codexInstallCalls, Self.codexInstallTiming)
  }

  func testInvalidCodexListJSONPreventsInstallation() throws {
    let run = try runWithPluginList("codex", list: #"{"installed":["#)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testMissingCodexInstalledArrayPreventsInstallation() throws {
    let run = try runWithPluginList("codex", list: "{}")
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testCodexInstalledObjectInsteadOfArrayPreventsInstallation() throws {
    let run = try runWithPluginList("codex", list: #"{"installed":{}}"#)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testFailedCodexListPreventsInstallationEvenWithValidJSON() throws {
    let run = try runWithPluginList("codex", list: #"{"installed":[]}"#, listStatus: 1)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testFailedCodexListIsAnErrorEvenWhenItShowsTheDisabledPlugin() throws {
    let run = try runWithPluginList("codex", list: Self.disabledCodexList, listStatus: 1)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testCodexRegistrationTimeoutAllowsInstallation() throws {
    let run = try runWithUnresponsiveCLI("codex", at: .register)
    XCTAssertEqual(run.log, ["start codex", "ok codex", "complete"])
    XCTAssertEqual(run.calls, codexInstallCalls, Self.codexInstallTiming)
  }

  func testCodexListTimeoutPreventsInstallationEvenWithValidJSON() throws {
    let run = try runWithUnresponsiveCLI("codex", at: .list)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexListCalls)
  }

  func testCodexInstallTimeoutIsAnError() throws {
    let run = try runWithUnresponsiveCLI("codex", at: .install)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexInstallCalls, Self.codexInstallTiming)
  }

  func testCodexInstallFailureIsAnError() throws {
    let run = try runWithPluginList("codex", list: #"{"installed":[]}"#, installStatus: 1)
    XCTAssertEqual(run.log, ["start codex", "ng codex", "complete"])
    XCTAssertEqual(run.calls, codexInstallCalls, Self.codexInstallTiming)
  }
}
