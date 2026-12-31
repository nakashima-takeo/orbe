import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionController {
  static func saveWorkspaces(
    tabs count: Int, file: StaticString = #filePath, line: UInt = #line
  ) {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: "/tmp", activeTab: 0,
              tabs: (0..<count).map { _ in .terminal(cwd: "/tmp") }),
            WorkspaceState(name: "back", rootPath: "/tmp", activeTab: 0, tabs: []),
          ])), file: file, line: line)
  }

  static func started(
    tabs count: Int, soundPlayer: SoundPlayerFake = SoundPlayerFake(), user: UserPresenceFake,
    clock: TimerClock = .uptime, file: StaticString = #filePath, line: UInt = #line
  ) -> SessionController {
    saveWorkspaces(tabs: count, file: file, line: line)
    let session = SessionController(
      terminals: TabTerminalsFake(), soundPlayer: soundPlayer, presence: user.presence,
      clock: clock)
    session.start()
    pumpMain(
      until: { session.current.tabs.allSatisfy(\.activated) }, "前提: タブが起動している",
      file: file, line: line)
    return session
  }
}
