import Foundation
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class OrbeCliWaitProcessTests: OrbeTestCase {
  private let silentTab = "999999"

  func testTimeoutExits124AndKeepsStdoutCleanUnlessJson() throws {
    let control = try startControlProcess(workspaces: ["main"])

    let json = control.orb(["wait", silentTab, "--timeout-ms", "300", "--json"])
    XCTAssertEqual(json.status, 124, "時間切れは exit 124（成功していないのに 0 を返さない）")
    let data = try XCTUnwrap(json.stdout.data(using: .utf8))
    let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(result["timedOut"] as? Bool, true, "--json は control の result をそのまま出す")

    let plain = control.orb(["wait", silentTab, "--timeout-ms", "300"])
    XCTAssertEqual(plain.status, 124, "非 --json でも時間切れは exit 124")
    XCTAssertTrue(plain.stdout.isEmpty, "時間切れで stdout を汚さない: \(plain.stdout)")
    XCTAssertTrue(plain.stderr.contains("timed out"), "理由は stderr へ: \(plain.stderr)")
  }

  private func pumpAgentState(_ control: ControlProcess, tab: WorkspaceTab) -> DispatchSourceTimer {
    let ticker = DispatchSource.makeTimerSource(queue: .main)
    ticker.schedule(deadline: .now(), repeating: .milliseconds(100))
    ticker.setEventHandler {
      control.target.deliverReport(
        tab: tab, report: AgentHookReport(agent: "codex", state: "idle"))
      control.target.deliverReport(
        tab: tab, report: AgentHookReport(agent: "codex", state: "working"))
    }
    ticker.resume()
    return ticker
  }

  func testEventWakesTheWaitAndExitsZero() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(
      control.target.current.tabs.first, "タブが無い")

    let ticker = pumpAgentState(control, tab: tab)
    defer { ticker.cancel() }

    let outcome = control.orb(
      [
        "wait", "\(tab.id)", "--kind", "agent_state", "--kind", "tab_closed",
        "--timeout-ms", "8000", "--json",
      ])
    XCTAssertEqual(outcome.status, 0, "イベントで起きたら exit 0: \(outcome.stdout)\(outcome.stderr)")
    let data = try XCTUnwrap(outcome.stdout.data(using: .utf8))
    let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let event = try XCTUnwrap(
      result["event"] as? [String: Any], "起きた側は event を返す: \(outcome.stdout)")
    XCTAssertEqual(event["kind"] as? String, "agent_state", "指定した kind のイベントで起きる")
    XCTAssertEqual(event["tabId"] as? Int, tab.id)
    XCTAssertTrue(
      ["idle", "working"].contains(event["value"] as? String ?? ""),
      "撃った状態語のどちらかを載せる: \(outcome.stdout)")
  }

  func testWaitDoesNotFallBackToOrbeTab() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(
      control.target.current.tabs.first, "タブが無い")

    let ticker = pumpAgentState(control, tab: tab)
    defer { ticker.cancel() }

    let outcome = control.orb(
      ["wait", "--kind", "agent_state", "--timeout-ms", "8000", "--json"],
      env: ControlProcess.enclosingEnv(tab: silentTab))
    XCTAssertEqual(
      outcome.status, 0,
      "<tab> 省略が ORBE_TAB に絞られている（全タブを見るのが契約）: \(outcome.stdout)\(outcome.stderr)")
    let data = try XCTUnwrap(outcome.stdout.data(using: .utf8))
    let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let event = try XCTUnwrap(result["event"] as? [String: Any], "起きた側は event を返す")
    XCTAssertEqual(event["tabId"] as? Int, tab.id, "ORBE_TAB ではなく実際に鳴ったタブを返す")
  }

  func testAfterReplaysAnEventThatHappenedBeforeTheWait() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(
      control.target.current.tabs.first, "タブが無い")
    let before = try XCTUnwrap(control.orbJSON(["tab", "list"])["seq"] as? Int, "seq の出所")

    control.target.deliverReport(
      tab: tab, report: AgentHookReport(agent: "codex", state: "idle"))
    control.target.deliverReport(
      tab: tab, report: AgentHookReport(agent: "codex", state: "working"))

    let outcome = control.orb(
      [
        "wait", "\(tab.id)", "--kind", "agent_state", "--value", "working",
        "--after", "\(before)", "--timeout-ms", "3000", "--json",
      ])
    XCTAssertEqual(outcome.status, 0, "既に起きた遷移で即返る: \(outcome.stdout)\(outcome.stderr)")
    let data = try XCTUnwrap(outcome.stdout.data(using: .utf8))
    let result = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let event = try XCTUnwrap(result["event"] as? [String: Any], "起きた側は event を返す")
    XCTAssertEqual(event["value"] as? String, "working", "--value で絞った状態語のイベント")
  }

  func testControlCharactersInATabNameAreShownAsSpaces() throws {
    let control = try startControlProcess(workspaces: ["main"])
    let tab = try XCTUnwrap(control.target.current.tabs.first, "タブが無い")
    let before = try XCTUnwrap(control.orbJSON(["tab", "list"])["seq"] as? Int, "seq の出所")

    tab.explicitTitle = "a\tb\u{1B}[31m"

    let listed = control.orb(["tab", "list"]).stdout.split(separator: "\n").map {
      $0.split(separator: "\t", omittingEmptySubsequences: false)
    }
    XCTAssertEqual(listed.map(\.count), [5])
    XCTAssertEqual(listed.first?[2], "a b [31m")
    let waited = control.orb([
      "wait", "\(tab.id)", "--kind", "title", "--after", "\(before)", "--timeout-ms", "3000",
    ])
    XCTAssertEqual(waited.stdout, "title\t\(tab.id)\ta b [31m\n")
  }

  func testAfterAcceptsZeroAndRejectsNegativeOrNonNumeric() {
    for value in ["-1", "abc"] {
      let outcome = ControlProcess.orbWithoutServer(["wait", "--after", value])
      XCTAssertEqual(outcome.status, 2, "`--after \(value)` は usage エラー: \(outcome.stderr)")
      XCTAssertTrue(
        outcome.stderr.contains("--after requires a non-negative <seq>"),
        "期待する値の形を言う: \(outcome.stderr)")
    }
    let zero = ControlProcess.orbWithoutServer(["wait", "--after", "0"])
    XCTAssertEqual(zero.status, 1, "--after 0 は usage を通り、socket 不達（exit 1）まで進む: \(zero.stderr)")
  }

  func testInvalidTimeoutIsAUsageError() {
    for args in [
      ["wait", "--timeout-ms", "0"], ["wait", "--timeout-ms", "abc"], ["wait", "--timeout-ms"],
    ] {
      let outcome = ControlProcess.orbWithoutServer(
        args, env: ControlProcess.enclosingEnv(tab: "1"))
      XCTAssertEqual(
        outcome.status, 2, "`\(args.joined(separator: " "))` は usage エラー: \(outcome.stderr)")
      XCTAssertTrue(
        outcome.stderr.contains("--timeout-ms requires a positive <milliseconds>"),
        "期待する値の形を言う: \(outcome.stderr)")
    }
  }

  func testWaitHelpListsEveryEventKind() throws {
    let outcome = ControlProcess.orbWithoutServer(["wait", "--help"])
    XCTAssertEqual(outcome.status, 0, "wait --help は socket 不達でも exit 0: \(outcome.stderr)")
    let line = try XCTUnwrap(
      outcome.stdout.split(separator: "\n").first { $0.hasPrefix("KINDS: ") },
      "wait --help に KINDS: 行が無い: \(outcome.stdout)")
    let listed = line.dropFirst("KINDS: ".count).split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespaces)
    }
    XCTAssertEqual(
      Set(listed), ControlEvent.kinds, "wait --help の KINDS が ControlEvent.kinds と食い違っている")
  }
}
