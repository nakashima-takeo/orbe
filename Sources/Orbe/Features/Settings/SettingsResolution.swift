import Foundation

enum SettingsScope { case global, workspace }

struct SettingChange: Equatable {
  let id: SettingID
  let value: SettingValue?

  init(id: SettingID, value: SettingValue?) {
    self.id = id
    self.value = value
  }

  init<V>(_ key: SettingKey<V>, _ v: V?) {
    id = key.id
    value = v?.settingValue
  }

  init<V>(_ key: DefaultedSettingKey<V>, _ v: V?) {
    id = key.id
    value = v?.settingValue
  }

  init?(key: String, jsonValue: Any) {
    guard let d = SettingsRegistry.all.first(where: { $0.key == key }) else { return nil }
    if jsonValue is NSNull {
      self.init(id: d.id, value: nil)
      return
    }
    guard let v = d.domain.validate(jsonValue) else { return nil }
    self.init(id: d.id, value: v)
  }
}

struct EffectiveSettings {
  let layer: SettingsLayer

  init(_ layer: SettingsLayer) { self.layer = layer }

  subscript<V>(key: SettingKey<V>) -> V? { layer[key] }

  subscript<V>(key: DefaultedSettingKey<V>) -> V {
    if let v = layer[key] { return v }
    guard let dv = SettingsRegistry.descriptor(key.id).defaultValue(),
      let v = V(settingValue: dv)
    else {
      preconditionFailure(
        "DefaultedSettingKey \(key.id) has no default value (registry invariant violated)")
    }
    return v
  }

  func value(_ id: SettingID) -> SettingValue? { layer.value(id) }

  func agentLaunchCommand(for command: String) -> String? {
    SettingKeys.agentLaunchCommand(for: command).flatMap { self[$0] }
  }

  var harnessFallbackThreshold: HarnessFallbackThreshold {
    self[SettingKeys.harnessFallbackThreshold]
  }

  var harnessFallbackOverage: HarnessOveragePolicy { self[SettingKeys.harnessFallbackOverage] }
}
