import AppKit
import OrbeSound
import XCTest

@testable import Orbe

final class AppLaunchModeTests: OrbeTestCase {
  func testBackgroundOnlyRequiresAnAffirmativePlistValue() {
    let affirmative: [Any] = [true, "1", " TRUE\n", "\tYeS "]
    for value in affirmative {
      XCTAssertEqual(
        AppLaunchMode.resolve(infoDictionaryValue: value, arguments: []), .backgroundOnly,
        "\(value)")
    }
    let other: [Any?] = [nil, false, "0", "false", "no", "", "unknown", NSNumber(value: 1)]
    for value in other {
      XCTAssertEqual(
        AppLaunchMode.resolve(infoDictionaryValue: value, arguments: []), .interactive,
        String(describing: value))
    }
  }

  func testOnlyInteractiveLaunchAllowsActivationAndDesktopUI() {
    XCTAssertTrue(AppLaunchMode.interactive.presentsUI)
    XCTAssertEqual(AppLaunchMode.interactive.activationPolicy, .regular)
    XCTAssertFalse(AppLaunchMode.backgroundOnly.presentsUI)
    XCTAssertEqual(AppLaunchMode.backgroundOnly.activationPolicy, .prohibited)
  }

  func testALoginLaunchClosesTheScreenWithoutLeavingTheBackgroundOnlyMode() {
    XCTAssertEqual(AppLaunchMode.interactive.openedAtLogin, .screenClosed)
    XCTAssertEqual(AppLaunchMode.screenClosed.openedAtLogin, .screenClosed)
    XCTAssertEqual(AppLaunchMode.backgroundOnly.openedAtLogin, .backgroundOnly)
  }

  func testOnlyInteractiveLaunchUsesTheAudioOutput() {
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

    playAndStop(.interactive)
    XCTAssertEqual(creations, 1)
    XCTAssertEqual(output.played, [.synth(.glass, event: .waiting, volume: 40)])
    XCTAssertEqual(output.stopCount, 1)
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
