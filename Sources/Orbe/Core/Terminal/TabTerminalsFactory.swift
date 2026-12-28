import Foundation
import OrbePaths

enum TabTerminalsFactory {
  nonisolated(unsafe) static var makeOverride: (() -> any TabTerminals)?

  static func make() -> any TabTerminals { makeOverride?() ?? makeHostTerminals() }

  private static func makeHostTerminals() -> HostTerminals {
    let paths = TerminalHostPaths(
      stateDirectory: OrbePaths.stateDirBase() ?? FileManager.default.temporaryDirectory)
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths, resources: BundledResources.root)
    }
    let terminals = HostTerminals(paths, link: link)
    terminals.start(stoppingRemainingHost: true)
    return terminals
  }
}
