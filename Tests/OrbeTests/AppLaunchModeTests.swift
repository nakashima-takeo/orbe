import AppKit
import OrbeSound
import XCTest

@testable import Orbe

final class AppLaunchModeTests: OrbeTestCase {
  func testBackgroundOnlyRequiresAnAffirmativePlistValue() {
    let launches: [(arguments: [String], mode: AppLaunchMode)] = [
      (["Orbe"], .interactive), (["Orbe", "--background"], .screenClosed),
    ]
    for (arguments, mode) in launches {
      let affirmative: [Any] = [true, "1", " TRUE\n", "\tYeS "]
      for value in affirmative {
        XCTAssertEqual(
          AppLaunchMode.resolve(infoDictionaryValue: value, arguments: arguments), .backgroundOnly,
          "\(value) \(arguments)")
      }
      let other: [Any?] = [nil, false, "0", "false", "no", "", "unknown", NSNumber(value: 1)]
      for value in other {
        XCTAssertEqual(
          AppLaunchMode.resolve(infoDictionaryValue: value, arguments: arguments), mode,
          "\(String(describing: value)) \(arguments)")
      }
    }
  }

  func testOnlyAnUnattendedLaunchForbidsActivationAndDesktopUI() {
    for mode in [AppLaunchMode.interactive, .screenClosed] {
      XCTAssertTrue(mode.presentsUI, "\(mode)")
      XCTAssertEqual(mode.activationPolicy, .regular, "\(mode)")
    }
    XCTAssertFalse(AppLaunchMode.backgroundOnly.presentsUI)
    XCTAssertEqual(AppLaunchMode.backgroundOnly.activationPolicy, .prohibited)
  }

  func testALoginLaunchClosesTheScreenWithoutLeavingTheBackgroundOnlyMode() {
    XCTAssertEqual(AppLaunchMode.interactive.openedAtLogin, .screenClosed)
    XCTAssertEqual(AppLaunchMode.screenClosed.openedAtLogin, .screenClosed)
    XCTAssertEqual(AppLaunchMode.backgroundOnly.openedAtLogin, .backgroundOnly)
  }

  @MainActor func testTheScreenOpensOnReopeningAndUnhidingExceptInAnUnattendedLaunch() {
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    let window = OrbeWindowFake()
    let wc = WindowController(window: window, terminals: TabTerminalsFake())
    defer { wc.finalizeHarnessForTermination() }
    let operations: [(name: String, perform: @MainActor (AppDelegate) -> Void)] = [
      ("開き直す", { _ = $0.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false) }),
      (
        "隠した状態の解除",
        { $0.applicationDidUnhide(Notification(name: NSApplication.didUnhideNotification)) }
      ),
    ]
    for (mode, opens) in [(AppLaunchMode.screenClosed, true), (.backgroundOnly, false)] {
      let delegate = AppDelegate(launchMode: mode)
      delegate.windowController = wc
      for (name, perform) in operations {
        window.isScreenOpen = false

        perform(delegate)

        XCTAssertEqual(window.isOpen, opens, "\(mode) \(name)")
      }
    }
  }

  func testOnlyAnUnattendedLaunchAvoidsTheAudioOutput() {
    let output = SoundPlayerFake()
    let original = AgentSoundOutput.makeOverride
    defer { AgentSoundOutput.makeOverride = original }
    var creations = 0
    AgentSoundOutput.makeOverride = {
      creations += 1
      return output
    }

    func playAndStop(_ mode: AppLaunchMode) {
      let player = mode.makeSoundPlayer()
      player.play(.synth(.glass), event: .waiting, volume: 40)
      player.stopPreview()
    }

    playAndStop(.backgroundOnly)
    XCTAssertEqual(creations, 0)
    XCTAssertEqual(output.played, [])
    XCTAssertEqual(output.stopCount, 0)

    for (count, mode) in [(1, AppLaunchMode.interactive), (2, .screenClosed)] {
      playAndStop(mode)
      XCTAssertEqual(creations, count, "\(mode)")
      XCTAssertEqual(output.played.count, count, "\(mode)")
      XCTAssertEqual(output.played.last, .synth(.glass, event: .waiting, volume: 40), "\(mode)")
      XCTAssertEqual(output.stopCount, count, "\(mode)")
    }
  }

  func testSystemPreferencesReturnRegisteredDefaultForUnsetKey() {
    let preferences = SystemPreferences()
    let key = UUID().uuidString
    XCTAssertNil(preferences.bool(forKey: key))
    preferences.registerDefault(true, forKey: key)
    XCTAssertEqual(preferences.bool(forKey: key), true)
  }

  func testRegisteredRestorationDefaultRespectsExplicitPreferences() {
    let preferences = AppPreferences.current
    let key = "ApplePersistenceIgnoreState"
    XCTAssertNil(preferences.bool(forKey: key))
    preferences.registerDefault(true, forKey: key)
    XCTAssertEqual(preferences.bool(forKey: key), true)
    preferences.set(false, forKey: key)
    XCTAssertEqual(preferences.bool(forKey: key), false)
    preferences.registerDefault(true, forKey: key)
    XCTAssertEqual(preferences.bool(forKey: key), false)
  }
}
