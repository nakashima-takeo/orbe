import GhosttyKit
import XCTest

@testable import Orbe

final class GuiConfigTests: OrbeTestCase {

  override func setUpWithError() throws {
    try super.setUpWithError()
    _ = Ghostty.shared
  }

  func testChosenValuesTakeEffectInGhosttyOverUserLayer() throws {
    try writeUserLayer(
      "font-size = 12\nbackground-opacity = 0.5\n"
        + "background-blur = false\ncursor-style-blink = true\n")

    GuiConfig.regenerate(
      from: settings(
        fontSize: 17, backgroundOpacity: 37, backgroundBlur: true, cursorStyleBlink: false))

    let cfg = Config.load()
    defer { ghostty_config_free(cfg) }
    XCTAssertEqual(get(Float.self, "font-size", cfg), 17)
    XCTAssertEqual(try XCTUnwrap(get(Double.self, "background-opacity", cfg)), 0.37, accuracy: 1e-9)
    XCTAssertEqual(get(Int16.self, "background-blur", cfg).map { $0 > 0 }, true, "ブラーが有効")
    XCTAssertEqual(get(Bool.self, "cursor-style-blink", cfg), false)
  }

  func testUntouchedKeysLeaveUserLayerInEffect() throws {
    try writeUserLayer(
      "font-size = 12\nbackground-opacity = 0.5\n"
        + "background-blur = true\ncursor-style-blink = false\n")

    GuiConfig.regenerate(from: settings())

    let cfg = Config.load()
    defer { ghostty_config_free(cfg) }
    XCTAssertEqual(get(Float.self, "font-size", cfg), 12)
    XCTAssertEqual(try XCTUnwrap(get(Double.self, "background-opacity", cfg)), 0.5, accuracy: 1e-9)
    XCTAssertEqual(get(Int16.self, "background-blur", cfg).map { $0 > 0 }, true)
    XCTAssertEqual(get(Bool.self, "cursor-style-blink", cfg), false)
  }

  func testEveryGeneratedLineIsAcceptedByGhostty() throws {
    var layer = settingsLayer(
      fontSize: 14, backgroundOpacity: 80, backgroundBlur: false, cursorStyleBlink: true)
    layer[SettingKeys.fontFamily] = "Menlo"
    layer[SettingKeys.emojiFont] = .noto
    layer[SettingKeys.theme] = .dark
    GuiConfig.regenerate(from: EffectiveSettings(layer))

    let cfg = Config.load()
    defer { ghostty_config_free(cfg) }
    XCTAssertEqual(diagnostics(cfg), [], "gui.conf に ghostty が解釈できない行がある")
  }

  func testThemeLineAlwaysPresentAndEmojiMapFollowsMode() throws {
    for theme in [nil, ThemeMode.auto, .light, .dark] {
      var layer = SettingsLayer()
      layer[SettingKeys.theme] = theme
      GuiConfig.regenerate(from: EffectiveSettings(layer))
      XCTAssertEqual(try lines(withKey: "theme").count, 1, "theme=\(String(describing: theme))")
    }

    GuiConfig.regenerate(from: settings())
    XCTAssertEqual(try lines(withKey: "font-codepoint-map").count, 1, "既定（noto）は map を出す")

    var apple = SettingsLayer()
    apple[SettingKeys.emojiFont] = .apple
    GuiConfig.regenerate(from: EffectiveSettings(apple))
    XCTAssertEqual(try lines(withKey: "font-codepoint-map"), [], "apple は map を出さない")
  }

  func testFontFamilyResetsChainBeforeChosenFamily() throws {
    var layer = SettingsLayer()
    layer[SettingKeys.fontFamily] = "SF Mono"
    GuiConfig.regenerate(from: EffectiveSettings(layer))
    XCTAssertEqual(
      try lines(withKey: "font-family"), ["font-family = \"\"", "font-family = SF Mono"])
  }

  func testMultilineFontFamilyCannotAddDirectivesToGuiConf() throws {
    let raw = #"""
      {"version":1,"values":{"font-family":"Menlo\nbackground-blur = false","font-size":16}}
      """#
    try Data(raw.utf8).write(to: settingsFile())
    GuiConfig.regenerate(from: EffectiveSettings(SettingsPersistence.loadGlobal()))

    XCTAssertEqual(try lines(withKey: "font-family"), [])
    XCTAssertEqual(try lines(withKey: "background-blur"), [])
    XCTAssertEqual(try lines(withKey: "font-size"), ["font-size = 16"])
  }

  func testOnlyTerminalAppearanceSettingsChangeGuiConf() throws {
    let terminalKeys: Set = [
      "font-size", "font-family", "theme", "emoji-font",
      "background-opacity", "background-blur", "cursor-style-blink",
    ]
    GuiConfig.regenerate(from: settings())
    let baseline = try content()

    var changing: [String] = []
    for descriptor in SettingsRegistry.all {
      let sample = try sampleValue(for: descriptor)
      GuiConfig.regenerate(from: EffectiveSettings(SettingsLayer([descriptor.id: sample])))
      if try content() != baseline { changing.append(descriptor.key) }
    }
    XCTAssertTrue(changing.contains("font-size"), "値を立てても何も変わらない＝検査が空振りしている")
    XCTAssertEqual(
      Set(changing).subtracting(terminalKeys), [], "端末の見た目以外の項目が gui.conf に出ている")
  }

  private func settingsLayer(
    fontSize: Int? = nil, backgroundOpacity: Int? = nil, backgroundBlur: Bool? = nil,
    cursorStyleBlink: Bool? = nil
  ) -> SettingsLayer {
    var layer = SettingsLayer()
    layer[SettingKeys.fontSize] = fontSize
    layer[SettingKeys.backgroundOpacity] = backgroundOpacity
    layer[SettingKeys.backgroundBlur] = backgroundBlur
    layer[SettingKeys.cursorStyleBlink] = cursorStyleBlink
    return layer
  }

  private func settings(
    fontSize: Int? = nil, backgroundOpacity: Int? = nil, backgroundBlur: Bool? = nil,
    cursorStyleBlink: Bool? = nil
  ) -> EffectiveSettings {
    EffectiveSettings(
      settingsLayer(
        fontSize: fontSize, backgroundOpacity: backgroundOpacity, backgroundBlur: backgroundBlur,
        cursorStyleBlink: cursorStyleBlink))
  }

  private func sampleValue(for descriptor: SettingDescriptor) throws -> SettingValue {
    switch descriptor.domain {
    case .intRange(let range, _, _): return .int(range.lowerBound)
    case .toggle: return .bool(false)
    case .enumeration(let values): return .string(try XCTUnwrap(values.last))
    case .fontFamily, .openEnumeration: return .string("Menlo")
    case .stringMap: return .stringMap(["working": "gearshape"])
    case .customSoundSource:
      return CustomSoundSource(file: "sample.wav", name: "sample.mp3", duration: 1).settingValue
    case .pathTemplate: return .string("~/worktrees/{slug}")
    case .launchCommand(let defaultCommand): return .string(defaultCommand)
    case .intChoices(let values, _): return .int(try XCTUnwrap(values.last))
    }
  }

  private func writeUserLayer(_ text: String) throws {
    let url = try XCTUnwrap(Config.userFileURLOverride)
    try text.write(to: url, atomically: true, encoding: .utf8)
  }

  private func content() throws -> String {
    try String(contentsOf: guiConfFile(), encoding: .utf8)
  }

  private func lines(withKey key: String) throws -> [String] {
    try content().split(separator: "\n").map(String.init).filter { $0.hasPrefix("\(key) =") }
  }

  private func get<T: Numeric & BitwiseCopyable>(
    _ type: T.Type, _ key: String, _ cfg: ghostty_config_t
  ) -> T? {
    var value: T = 0
    let ok = key.withCString { ghostty_config_get(cfg, &value, $0, UInt(key.utf8.count)) }
    return ok ? value : nil
  }

  private func get(_ type: Bool.Type, _ key: String, _ cfg: ghostty_config_t) -> Bool? {
    var value = false
    let ok = key.withCString { ghostty_config_get(cfg, &value, $0, UInt(key.utf8.count)) }
    return ok ? value : nil
  }

  private func diagnostics(_ cfg: ghostty_config_t) -> [String] {
    (0..<ghostty_config_diagnostics_count(cfg)).map {
      String(cString: ghostty_config_get_diagnostic(cfg, $0).message)
    }
  }
}
