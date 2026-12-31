import XCTest

@testable import Orbe

extension WindowControllerControlTests {
  private func assertInvalidSetting(
    _ controller: WindowController, key: String, value: Any,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let result = controller.session.controlConfigSet(
      key: key, value: value, scope: "global", workspaceId: nil)
    XCTAssertEqual(
      failure(result)?.code, -32602, "\(key) \(value)", file: file, line: line)
    let data = try JSONSerialization.data(withJSONObject: [key: value, "font-size": 18])
    let layer = try JSONDecoder().decode(SettingsLayer.self, from: data)
    XCTAssertEqual(
      layer, SettingsLayer([.fontSize: .int(18)]), "\(key) \(value)", file: file, line: line)
  }

  func testConfigListReportsNormalizedValuesAndDomainMetadata() throws {
    let raw = """
      {"version":1,"values":{"theme":"unknown","font-size":100000,
       "notification-sound-custom-done":{"file":"a.wav","duration":"2.5","future":"x"}}}
      """
    try Data(raw.utf8).write(to: settingsFile())
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    let result = try controller.session.controlConfigList(workspaceId: nil).get()
    let rows = try XCTUnwrap((result as? [String: Any])?["settings"] as? [[String: Any]])
    XCTAssertEqual(rows.count, SettingID.allCases.count)
    func row(_ key: String) throws -> [String: Any] {
      try XCTUnwrap(rows.first { $0["key"] as? String == key }, key)
    }
    func domain(_ key: String, type: String) throws -> [String: Any] {
      let item = try row(key)
      XCTAssertEqual(item["type"] as? String, type, key)
      return try XCTUnwrap(item["domain"] as? [String: Any], key)
    }
    XCTAssertEqual(try row("theme")["scope"] as? String, "default")
    XCTAssertEqual(try row("theme")["value"] as? String, "auto")
    XCTAssertEqual(try row("font-size")["value"] as? Int, 72)
    XCTAssertEqual(
      try domain("default-agent", type: "enum")["values"] as? [String], ["harness"])
    XCTAssertEqual(
      try domain("font-family", type: "enum")["values"] as? [String], FontCatalog.names())
    XCTAssertEqual(try domain("tab-title-font-family", type: "enum")["values"] as? [String], [])
    let icons = try domain("agent-state-icons", type: "map")
    XCTAssertEqual(icons["keys"] as? [String], AgentStateIcon.Kind.allCases.map(\.state))
    XCTAssertNotNil(icons["symbols"] as? [String: [String]])
    for key in ["notification-sound-custom-done", "notification-sound-custom-waiting"] {
      XCTAssertEqual(
        try domain(key, type: "map")["keys"] as? [String], ["file", "name", "duration"])
    }
    XCTAssertEqual(
      try row("notification-sound-custom-done")["value"] as? [String: String],
      ["file": "a.wav", "name": "a.wav", "duration": "2.500"])
  }

  func testAgentIconsAcceptUnknownStatesAndExplicitEmptyOverrides() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    let icons = ["working": "future.symbol", "future-state": "custom.symbol"]
    _ = try controller.session.controlConfigSet(
      key: "agent-state-icons", value: icons, scope: "global", workspaceId: nil
    ).get()
    XCTAssertEqual(SettingsPersistence.loadGlobal()[SettingKeys.agentStateIcons], icons)
    _ = try controller.session.controlConfigSet(
      key: "agent-state-icons", value: [String: String](), scope: "workspace", workspaceId: nil
    ).get()
    let override = try XCTUnwrap(controller.current.settingsOverride)
    let data = try JSONEncoder().encode(override)
    let restored = try JSONDecoder().decode(SettingsLayer.self, from: data)
    let effective = controller.settingsStore.effective(override: restored)
    XCTAssertEqual(effective[SettingKeys.agentStateIcons], [:])
  }

  func testConfigSetAcceptsSupportedAgentsIndependentlyOfAvailableCommands() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    XCTAssertTrue(try controller.session.controlListAgents(workspaceId: nil).get().isEmpty)
    for agent in ["claude", "codex", "agy", "harness"] {
      let response =
        try controller.session.controlConfigSet(
          key: "default-agent", value: agent, scope: "global", workspaceId: nil
        ).get() as? [String: Any]
      XCTAssertEqual(response?["value"] as? String, agent)
      XCTAssertEqual(SettingsPersistence.loadGlobal()[SettingKeys.defaultAgent], agent)
    }
    for name in ["", "codxe", "Claude", "agy "] {
      try assertInvalidSetting(controller, key: "default-agent", value: name)
    }
    XCTAssertEqual(SettingsPersistence.loadGlobal()[SettingKeys.defaultAgent], "harness")
  }

  func testConfigSetDistinguishesJSONBooleansFromNumbers() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    let input = try JSONSerialization.jsonObject(with: Data("[1,0,true,false]".utf8))
    let values = try XCTUnwrap(input as? [Any])
    for key in [
      "background-blur", "cursor-style-blink", "notification-sound-enabled",
      "notification-sound-custom-waiting-same-as-done", "scm-auto-fetch",
    ] {
      for number in values.prefix(2) {
        try assertInvalidSetting(controller, key: key, value: number)
      }
    }
    let timeout = "job-default-interaction-timeout"
    for (boolean, expected) in zip(values.suffix(2), [true, false]) {
      try assertInvalidSetting(controller, key: timeout, value: boolean)
      _ = try controller.session.controlConfigSet(
        key: "background-blur", value: boolean, scope: "global", workspaceId: nil
      ).get()
      XCTAssertEqual(SettingsPersistence.loadGlobal()[SettingKeys.backgroundBlur], expected)
    }
    _ = try controller.session.controlConfigSet(
      key: timeout, value: values[0], scope: "global", workspaceId: nil
    ).get()
    XCTAssertEqual(SettingsPersistence.loadGlobal()[SettingKeys.jobDefaultInteractionTimeout], 1)
  }

  func testFontFamiliesRequireNonemptySingleLineNames() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    for key in ["font-family", "tab-title-font-family"] {
      for name in [
        "", "   ", "\u{3000}", "A\nB", "A\rB", "A\tB", "\0A", "A\u{1F}", "A\u{7F}",
        "A\u{80}", "A\u{9F}",
      ] {
        try assertInvalidSetting(controller, key: key, value: name)
      }
    }
    let name = "  Unavailable Font  "
    let data = try JSONSerialization.data(
      withJSONObject: ["font-family": name, "tab-title-font-family": name])
    let layer = try JSONDecoder().decode(SettingsLayer.self, from: data)
    XCTAssertEqual(layer[SettingKeys.fontFamily], name)
    XCTAssertEqual(layer[SettingKeys.tabTitleFontFamily], name)
    let result = controller.session.controlConfigSet(
      key: "font-family", value: name, scope: "global", workspaceId: nil)
    XCTAssertEqual(failure(result)?.code, -32602)
    _ = try controller.session.controlConfigSet(
      key: "tab-title-font-family", value: name, scope: "global", workspaceId: nil
    ).get()
    XCTAssertEqual(SettingsPersistence.loadGlobal()[SettingKeys.tabTitleFontFamily], name)
  }

  func testCustomSoundsRejectInvalidFileAndDurationOnWriteAndDecode() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    for key in ["notification-sound-custom-done", "notification-sound-custom-waiting"] {
      for file in ["", "  ", ".", "..", "a/b.wav", "/\u{301}a", "a\n.wav", "\0a", "a\u{80}"] {
        try assertInvalidSetting(controller, key: key, value: ["file": file, "duration": "1"])
      }
      for duration in ["", "NaN", "inf", "1e306", "-1", "0", "0.0001", "10.0006", "11"] {
        try assertInvalidSetting(
          controller, key: key, value: ["file": "a.wav", "duration": duration])
      }
      try assertInvalidSetting(controller, key: key, value: ["duration": "1"])
      try assertInvalidSetting(controller, key: key, value: ["file": "a.wav"])
    }
  }

  func testConfigSetRejectsInvalidCustomSoundDisplayNames() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    for key in SettingKeys.customSoundSources {
      for name in ["", "  ", "\u{3000}", "a\nb", "a\tb", "a\u{7F}", "\u{9F}b"] {
        let value = ["file": "a.wav", "duration": "1", "name": name]
        let result = controller.session.controlConfigSet(
          key: SettingsRegistry.confKey(key.id), value: value, scope: "global", workspaceId: nil)
        XCTAssertEqual(failure(result)?.code, -32602, "\(key.id) \(value)")
      }
      XCTAssertNil(SettingsPersistence.loadGlobal()[key])
    }
  }

  func testCustomSoundValuesRoundTripAfterMillisecondRounding() throws {
    let controller = try restore(activeWorkspace: 0, [tabbed("main", tabs: [])])
    for key in SettingKeys.customSoundSources {
      let name = SettingsRegistry.confKey(key.id)
      for (input, expected) in [
        (
          ["file": "a.wav", "duration": "0.0005"],
          ["file": "a.wav", "duration": "0.001", "name": "a.wav"]
        ),
        (
          ["file": "b.wav", "duration": "10.0004", "name": " B "],
          ["file": "b.wav", "duration": "10.000", "name": " B "]
        ),
      ] {
        let source = try XCTUnwrap(CustomSoundSource(settingValue: .stringMap(input)))
        XCTAssertEqual(source.settingValue, .stringMap(expected))
        XCTAssertEqual(CustomSoundSource(settingValue: source.settingValue), source)
        let response =
          try controller.session.controlConfigSet(
            key: name, value: input, scope: "global", workspaceId: nil
          ).get() as? [String: Any]
        XCTAssertEqual(response?["value"] as? [String: String], expected)
        let layer = SettingsPersistence.loadGlobal()
        XCTAssertEqual(layer.value(key.id), .stringMap(expected))
        XCTAssertEqual(layer[key], source)
      }
      let extended = ["file": "a.wav", "duration": "2.5", "future": "x"]
      let result = controller.session.controlConfigSet(
        key: name, value: extended, scope: "global", workspaceId: nil)
      XCTAssertEqual(failure(result)?.code, -32602)
      let data = try JSONSerialization.data(withJSONObject: [name: extended])
      let layer = try JSONDecoder().decode(SettingsLayer.self, from: data)
      XCTAssertEqual(
        layer.value(key.id), .stringMap(["file": "a.wav", "name": "a.wav", "duration": "2.500"]))
    }
  }
}
