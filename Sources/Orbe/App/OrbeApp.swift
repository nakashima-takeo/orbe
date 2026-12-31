import AppKit
import OrbePaths
import os

public enum OrbeApp {
  @MainActor
  public static func run() {
    signal(SIGPIPE, SIG_IGN)

    for name in OrbeRuntimeEnv.namesRemovedAtLaunch { unsetenv(name) }
    setenv(OrbeRuntimeEnv.shellFeaturesName, "", 1)
    if let path = ProcessInfo.processInfo.environment["PATH"] {
      setenv("PATH", OrbeRuntimeEnv.removingGUIDirectories(from: path), 1)
    }

    AppPreferences.current.registerDefault(true, forKey: "ApplePersistenceIgnoreState")
    let launchMode = AppLaunchMode.current

    let stateDirLock: StateDirLock?
    switch StateDir.base().map({ StateDirLock.acquire(.instance, in: $0) }) {
    case .acquired(let lock):
      stateDirLock = lock
    case .held(let holder):
      NSApplication.shared.setActivationPolicy(.prohibited)
      if launchMode.opensScreen {
        let running = holder.flatMap(NSRunningApplication.init(processIdentifier:))
        running?.unhide()
        running?.activate()
      }
      let pid = holder.map(String.init) ?? "unknown"
      Log.state.notice(
        "state directory in use by another Orbe (pid \(pid, privacy: .public)), exiting")
      exit(0)
    case .unavailable(let reason, let path):
      Log.state.warning(
        """
        continuing without state directory lock: \(reason.summary, privacy: .public) \
        (\(path, privacy: .private))
        """)
      stateDirLock = nil
    case nil:
      stateDirLock = nil
    }

    for (name, value) in CompletionShim.environmentChanges() {
      if let value { setenv(name, value, 1) } else { unsetenv(name) }
    }

    ShellPATH.shared.start()

    if !launchMode.presentsUI { SystemBeep.current = {} }
    let app = NSApplication.shared
    // `.latencyCritical` を外すと、Orbe が見えていない間の優先度が下がり、制御 API の応答が遅れる。
    let appNapPrevention = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
      reason: "responding to agents and running jobs")
    app.setActivationPolicy(launchMode.activationPolicy)
    TerminalFonts.registerBundled()
    _ = Ghostty.shared
    let delegate = AppDelegate(launchMode: launchMode)
    app.delegate = delegate
    if launchMode.opensScreen { LaunchEvent.observeFirst { delegate.launched(by: $0) } }
    // ローカル変数は最後の使用の後に解放されうる。stateDirLock が解放されると state ディレクトリの専有が外れる。
    // appNapPrevention が解放されると App Nap の停止が終わる。delegate は弱参照でしか持たれない。
    withExtendedLifetime((stateDirLock, appNapPrevention, delegate)) { app.run() }
  }
}
