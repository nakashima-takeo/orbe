import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class SurfaceTerminalTests: OrbeTestCase {
  private static let secondsBeyondLaunchFailure = 0.5

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
  }

  private func openShell() throws -> (controller: WindowController, tabId: Int) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [])])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController()
    let tabId = try wc.controlSpawn(workspaceId: nil, cwd: nil, command: nil, openedByJob: false)
      .get()
    let tab = try XCTUnwrap(wc.controlResolveTab(tabId))
    pumpMain(
      until: {
        !tab.screenText(scrollback: false)
          .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }, timeout: ControlProcess.tabSettleTimeout, "シェルがプロンプトを出す")
    return (wc, tabId)
  }

  private func run(_ command: String, inTab tabId: Int, of wc: WindowController) throws {
    let terminal = try XCTUnwrap(wc.controlResolveTab(tabId)?.terminalBody).terminal
    terminal.paste(command)
    terminal.press(try XCTUnwrap(ControlKey.parse("enter")))
  }

  func testTitleAndFolderReportedByTheShellAppearInListTabs() throws {
    let (wc, tabId) = try openShell()
    let folder = TestScratch.caseDir.path

    try run(
      #"printf '\033]2;release notes\007\033]7;file://localhost\#(folder)\007'"#,
      inTab: tabId, of: wc)

    var row: [String: Any]?
    let isListed = try waitUntil {
      row = try wc.controlListTabs(workspaceId: nil).get().first { $0["tabId"] as? Int == tabId }
      return row?["title"] as? String == "release notes" && row?["cwd"] as? String == folder
    }
    XCTAssertTrue(isListed, "\(row ?? [:])")
  }

  func testTheTabClosesWhenItsShellExits() throws {
    let (wc, tabId) = try openShell()

    try run("sleep \(Self.secondsBeyondLaunchFailure); exit", inTab: tabId, of: wc)

    pumpMain(until: { wc.controlResolveTab(tabId) == nil }, "シェルが終了したタブが閉じる")
  }

  func testATabAskedToCloseInsideASurfaceCallClosesAfterTheCallReturns() throws {
    let (wc, tabId) = try openShell()
    let surface = try XCTUnwrap(wc.controlResolveTab(tabId)?.surface?.surface)

    surface.performBinding("close_surface")

    XCTAssertNotNil(wc.controlResolveTab(tabId), "surface の処理の途中では閉じない")
    nextTurn()
    XCTAssertNil(wc.controlResolveTab(tabId), "surface の処理が終わった後に閉じる")
  }

  func testClosingTheTabEndsItsShell() throws {
    let (wc, tabId) = try openShell()
    let record = TestScratch.caseDir.appendingPathComponent("shell.pid")
    try run("echo $$ > '\(record.path)'", inTab: tabId, of: wc)
    var shell: pid_t?
    pumpMain(
      until: {
        guard let line = try? String(contentsOf: record, encoding: .utf8), line.hasSuffix("\n")
        else { return false }
        shell = pid_t(line.dropLast())
        return shell != nil
      }, "シェルのプロセス ID が書かれる")
    let pid = try XCTUnwrap(shell)
    XCTAssertEqual(kill(pid, 0), 0, "前提: シェルが動いている")

    _ = try wc.controlCloseTab(tabId: tabId).get()

    let hasEnded = waitUntil(ControlProcess.tabSettleTimeout) { kill(pid, 0) != 0 }
    XCTAssertTrue(hasEnded, "タブを閉じた後に、シェルが残っている")
    if !hasEnded { kill(pid, SIGKILL) }
  }
}
