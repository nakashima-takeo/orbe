import AppKit
import OrbePaths
import OrbeTestSupport
import XCTest
import os

@testable import Orbe

class OrbeTestCase: XCTestCase {
  override static func setUp() {
    TestIsolation.installOnce()
    super.setUp()
  }

  class var presentsOnScreen: Bool { false }

  private var heldWindows: [NSWindow] = []

  @discardableResult
  func holdUntilTestEnds<Window: NSWindow>(_ window: Window) -> Window {
    heldWindows.append(window)
    return window
  }

  final override func invokeTest() {
    defer { heldWindows.removeAll() }
    guard !Self.presentsOnScreen else { return super.invokeTest() }
    let screen = MainActor.assumeIsolated { () -> ScreenIsolation in ScreenIsolation() }
    super.invokeTest()
    MainActor.assumeIsolated {
      screen.finish { breach in
        self.record(XCTIssue(type: .assertionFailure, compactDescription: breach))
      }
    }
  }
}

extension OrbeTestCase {
  func workspacesFile() throws -> URL { try XCTUnwrap(WorkspacePersistence.fileURL) }
  func settingsFile() throws -> URL { try XCTUnwrap(SettingsPersistence.fileURL) }
  func appStateFile() throws -> URL { try XCTUnwrap(AppStatePersistence.fileURL) }
  func guiConfFile() throws -> URL { try XCTUnwrap(GuiConfig.fileURL) }
  func harnessConversationsFolder() throws -> URL {
    try XCTUnwrap(HarnessConversationPersistence.folder)
  }
  func harnessConfigFolder() throws -> URL {
    try XCTUnwrap(HarnessConfigPersistence.folder)
  }
  func harnessAdaptersFolder() throws -> URL {
    try XCTUnwrap(HarnessAdapterPersistence.folder)
  }
  func jobsFolder() throws -> URL { try XCTUnwrap(JobStore.folder) }
}

enum TestTabIds {
  private static let idsPerCase = 10_000
  private nonisolated(unsafe) static var lastStandalone = 1_000_000
  private nonisolated(unsafe) static var lastReserved = 1_000_000_000

  static func next() -> Int {
    lastStandalone += 1
    return lastStandalone
  }

  static func reserveCase(in dir: URL) {
    do {
      try Data(#"{"last":\#(lastReserved)}"#.utf8)
        .write(to: dir.appendingPathComponent("tab-ids.json"))
    } catch {
      fatalError("タブ番号の開始値を書けない: \(error)")
    }
    lastReserved += idsPerCase
  }
}

enum TestIsolation {
  struct OpenedInEditor: Equatable {
    let path: String
    let editor: String
  }

  private struct SystemRequests {
    var beepCount = 0
    var openedExternally: [ExternalOpener.Target] = []
    var openedInEditor: [OpenedInEditor] = []
  }

  private static let requests = OSAllocatedUnfairLock(initialState: SystemRequests())

  static var beepCount: Int { requests.withLock { $0.beepCount } }
  static var openedExternally: [ExternalOpener.Target] { requests.withLock { $0.openedExternally } }
  static var openedInEditor: [OpenedInEditor] { requests.withLock { $0.openedInEditor } }

  private(set) nonisolated(unsafe) static var stateDir: URL!

  static let maxRootPathBytes = 90

  private(set) nonisolated(unsafe) static var revealedInFinder: [URL] = []

  static var xdgConfigHome: URL {
    stateDir.appendingPathComponent("xdg-config", isDirectory: true)
  }

  private static var ghConfigDir: URL {
    stateDir.appendingPathComponent("gh-config", isDirectory: true)
  }

  private(set) nonisolated(unsafe) static var openedInBrowser: [URL] = []

  private nonisolated(unsafe) static var installed = false

  static func installOnce() {
    guard !installed else { return }
    installed = true

    let dir = TestScratch.root
    precondition(
      dir.path.utf8.count <= maxRootPathBytes,
      "隔離根が長すぎる（\(dir.path.utf8.count) > \(maxRootPathBytes)）: \(dir.path)")
    stateDir = dir

    TestEnvironment.setBaseline(
      Dictionary(uniqueKeysWithValues: OrbeRuntimeEnv.namesRemovedAtLaunch.map { ($0, nil) }))
    TestEnvironment.setBaseline([OrbePaths.stateDirEnvVar: dir.path])
    TestEnvironment.setBaseline([
      "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null",
    ])
    TestEnvironment.setBaseline(["SSH_ASKPASS": nil])
    TestEnvironment.setBaseline(["GIT_EDITOR": nil, "VISUAL": nil, "EDITOR": nil])
    TestEnvironment.setBaseline([
      "GH_TOKEN": nil, "GITHUB_TOKEN": nil, "GH_ENTERPRISE_TOKEN": nil,
      "GITHUB_ENTERPRISE_TOKEN": nil, "GH_HOST": nil,
    ])
    TestEnvironment.setBaseline(["GH_CONFIG_DIR": ghConfigDir.path])
    let appResources = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("app", isDirectory: true)
    TestEnvironment.setBaseline(["GHOSTTY_RESOURCES_DIR": appResources.path])
    TestEnvironment.setBaseline(["XDG_CONFIG_HOME": xdgConfigHome.path])
    plantGhosttyTrap(in: xdgConfigHome.appendingPathComponent("ghostty", isDirectory: true))
    installShell(in: dir)

    CompletionLearning.fileURLOverride = dir.appendingPathComponent("completion-learning.json")
    _ = CompletionLearning.shared

    guard let expected = OrbePaths.listeningSocket(in: dir)?.path else {
      fatalError("隔離先のソケットパスが上限を超えています")
    }
    let actual = ControlServer.shared.configuredSocketPath
    guard actual == expected else {
      fatalError(
        "ControlServer が隔離前に構築された（socketPath=\(actual) 期待=\(expected)）。"
          + "テスト本体より前に ORBE_STATE_DIR を張れていない")
    }

    CursorVisibility.pinShown()

    TestScratch.addCaseHooks(begin: beginCase, end: endCase)
  }

  private static func installShell(in dir: URL) {
    let script = dir.appendingPathComponent("shell")
    let zdotdir = dir.appendingPathComponent("zdotdir", isDirectory: true)
    do {
      try "#!/bin/sh\n. /etc/profile\nexec /bin/dash\n"
        .write(to: script, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
      try FileManager.default.createDirectory(at: zdotdir, withIntermediateDirectories: true)
    } catch {
      fatalError("端末のシェルを用意できない: \(error)")
    }
    TestEnvironment.setBaseline([
      "SHELL": script.path, "ZDOTDIR": zdotdir.path, "BASH_ENV": nil, "ENV": nil,
      "TERM_PROGRAM": "ghostty", "GHOSTTY_MAC_LAUNCH_SOURCE": nil,
    ])
  }

  static let ghosttyTrapKey = "orbe-test-discovery-trap"

  static func plantGhosttyTrap(in dir: URL) {
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      for name in ["config.ghostty", "config"] {
        try "\(ghosttyTrapKey) = 1\n"
          .write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
      }
    } catch {
      fatalError("ghostty の設定の罠を置けない: \(error)")
    }
  }

  static func beginCase() {
    let dir = TestScratch.caseDir

    WorkspacePersistence.fileURLOverride = dir.appendingPathComponent("workspaces.json")
    TestTabIds.reserveCase(in: dir)
    SettingsPersistence.fileURLOverride = dir.appendingPathComponent("settings.json")
    AppStatePersistence.fileURLOverride = dir.appendingPathComponent("app-state.json")
    GuiConfig.fileURLOverride = dir.appendingPathComponent("gui.conf")
    AgentSessionLog.fileURLOverride = dir.appendingPathComponent("agent-sessions.jsonl")

    let resources = dir.appendingPathComponent("resources", isDirectory: true)
    try? FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    BundledResources.root = resources

    AgentPluginInstaller.stablePluginDirOverride =
      dir.appendingPathComponent("agent-plugin", isDirectory: true)
    let sessionTitles = dir.appendingPathComponent("agent-session-titles", isDirectory: true)
    AgentSessionTitleReader.rootsOverride = AgentSessionTitleReader.Roots(
      claudeProjectsDir: sessionTitles.appendingPathComponent("claude-projects", isDirectory: true),
      codexSessionIndexURL: sessionTitles.appendingPathComponent("codex-session-index.jsonl"),
      agyAnnotationsDir: sessionTitles.appendingPathComponent("agy-annotations", isDirectory: true))

    Config.userFileURLOverride = dir.appendingPathComponent("ghostty-user.conf")

    AgentSoundOutput.makeOverride = { SoundPlayerFake() }

    AppPreferences.current = InMemoryPreferences()
    UpdateBackendFactory.makeOverride = { _, _ in FakeUpdateBackend() }

    CustomSoundStore.directoryURLOverride = dir.appendingPathComponent("sounds", isDirectory: true)

    Trash.directoryOverride = dir.appendingPathComponent("trash", isDirectory: true)

    HomeFolder.urlOverride = dir.appendingPathComponent(
      "home", isDirectory: true)

    ShellPATH.shared = FixedShellPATH("/usr/bin:/bin")
    ShellPATH.knownPathsOverride = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    try? FileManager.default.removeItem(at: ghConfigDir)
    try? FileManager.default.createDirectory(at: ghConfigDir, withIntermediateDirectories: true)

    HarnessSocketDirectory.baseOverride = TestScratch.root
    HarnessConversationPersistence.folderOverride =
      dir
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("conversations", isDirectory: true)
    HarnessConfigPersistence.folderOverride =
      dir
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("config", isDirectory: true)
    JobStore.folderOverride = dir.appendingPathComponent("jobs", isDirectory: true)
    LastExchangeStore.folderOverride =
      dir.appendingPathComponent("last-exchanges", isDirectory: true)
    HarnessAdapterPersistence.folderOverride =
      dir
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("adapters", isDirectory: true)
    HarnessPluginPackage.rootOverride =
      dir
      .appendingPathComponent("harness", isDirectory: true)
      .appendingPathComponent("plugins", isDirectory: true)
    HarnessAdapterHTTPTransportFactory.makeOverride = { BlockedHarnessAdapterHTTPTransport() }
    HarnessAdapterNPXRunnerFactory.makeOverride = { BlockedHarnessAdapterNPXRunner() }
    HarnessUsageProviderFactory.makeOverride = { BlockedHarnessUsageProvider() }
    HarnessModelProbeProviderFactory.makeOverride = { BlockedHarnessModelProbeProvider() }

    let pasteboard = NSPasteboard(
      name: NSPasteboard.Name(
        "dev.orbe.tests.\(stateDir.lastPathComponent).\(dir.lastPathComponent)"))
    Ghostty.pasteboard = pasteboard
    AppPasteboard.current = pasteboard

    TabTerminalsFactory.makeOverride = { SharedTerminalHost.makeTerminals() }

    isolateSystemRequests()
  }

  private static func isolateSystemRequests() {
    requests.withLock { $0 = SystemRequests() }
    UserPresence.makeOverride = { UserPresenceFake().presence }
    APNsTransport.makeOverride = { { _ in throw URLError(.notConnectedToInternet) } }
    SystemBeep.current = { requests.withLock { $0.beepCount += 1 } }
    ExternalOpener.current = { target in
      requests.withLock { $0.openedExternally.append(target) }
      return true
    }
    EditorLauncher.shared = EditorLauncher(
      resolve: { nil },
      open: { path, editor in
        requests.withLock { $0.openedInEditor.append(OpenedInEditor(path: path, editor: editor)) }
      })

    openedInBrowser = []
    DefaultBrowser.current = { file, _ in openedInBrowser.append(file) }

    revealedInFinder = []
    FinderReveal.current = { revealedInFinder.append($0) }
  }

  static func endCase() {
    SharedTerminalHost.closeTerminals()
    TestEnvironment.restore()
    Ghostty.pasteboard.releaseGlobally()
  }
}

enum CursorVisibility {
  private(set) nonisolated(unsafe) static var isPinned = false

  static let selector = NSSelectorFromString("_isHidden")

  static func pinShown() {
    guard let method = class_getClassMethod(NSCursor.self, selector) else { return }
    let shown: @convention(block) (AnyObject) -> Bool = { _ in false }
    method_setImplementation(method, imp_implementationWithBlock(shown))
    isPinned = true
  }
}

final class InMemoryPreferences: PreferenceStoring {
  private var bools: [String: Bool] = [:]
  private var defaultBools: [String: Bool] = [:]
  private var strings: [String: String] = [:]

  func bool(forKey key: String) -> Bool? { bools[key] ?? defaultBools[key] }

  func registerDefault(_ value: Bool, forKey key: String) { defaultBools[key] = value }

  func set(_ value: Bool, forKey key: String) { bools[key] = value }

  func string(forKey key: String) -> String? { strings[key] }

  func set(_ value: String?, forKey key: String) { strings[key] = value }
}

final class FakeUpdateBackend: UpdateBackend {
  private final class ObservationToken {}

  var automaticallyChecksForUpdates: Bool
  var automaticallyDownloadsUpdates: Bool
  var canCheckForUpdates: Bool
  var lastUpdateCheckDate: Date?
  private(set) var startCount = 0
  private(set) var checkForUpdatesCount = 0
  var startError: Error?

  init(
    automaticallyChecksForUpdates: Bool = true,
    automaticallyDownloadsUpdates: Bool = false,
    canCheckForUpdates: Bool = false,
    lastUpdateCheckDate: Date? = nil
  ) {
    self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
    self.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
    self.canCheckForUpdates = canCheckForUpdates
    self.lastUpdateCheckDate = lastUpdateCheckDate
  }

  func observeCanCheckForUpdates(_ onChange: @escaping () -> Void) -> AnyObject {
    onChange()
    return ObservationToken()
  }

  func start() throws {
    if let startError { throw startError }
    startCount += 1
  }

  func checkForUpdates() {
    checkForUpdatesCount += 1
  }
}

final class FixedShellPATH: ShellPATHProviding {
  private let loginPATH: String?

  init(_ loginPATH: String) {
    self.loginPATH = ShellPATH.sanitize(loginPATH)
  }

  func start() {}

  func value(wait: ShellPATH.Wait) -> String {
    ShellPATH.compose(login: loginPATH)
  }
}
