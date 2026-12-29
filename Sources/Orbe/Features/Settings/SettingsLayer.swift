import Foundation

struct SettingsLayer: Equatable {
  private var values: [SettingID: SettingValue]

  init(_ values: [SettingID: SettingValue] = [:]) { self.values = values }

  subscript<V>(key: SettingKey<V>) -> V? {
    get { values[key.id].flatMap(V.init(settingValue:)) }
    set { values[key.id] = newValue?.settingValue }
  }

  subscript<V>(key: DefaultedSettingKey<V>) -> V? {
    get { values[key.id].flatMap(V.init(settingValue:)) }
    set { values[key.id] = newValue?.settingValue }
  }

  func value(_ id: SettingID) -> SettingValue? { values[id] }

  mutating func apply(_ change: SettingChange) { values[change.id] = change.value }

  func overlaid(with override: SettingsLayer) -> SettingsLayer {
    var out = values
    for (id, v) in override.values { out[id] = v }
    return SettingsLayer(out)
  }

  func strippingGlobalOnly() -> SettingsLayer {
    SettingsLayer(
      values.filter { id, _ in SettingsRegistry.descriptor(id).allowsWorkspaceOverride })
  }

  func normalizedForDecode() -> SettingsLayer {
    var normalized = SettingsLayer()
    for (id, raw) in values {
      normalized.values[id] = SettingsRegistry.descriptor(id).domain.normalizeForDecode(raw)
    }
    return normalized
  }

  var isEmpty: Bool { values.isEmpty }
}

extension SettingsLayer: Codable {
  private struct DynamicKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    init(_ s: String) { stringValue = s }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: DynamicKey.self)
    for descriptor in SettingsRegistry.all {
      guard let v = values[descriptor.id] else { continue }
      let key = DynamicKey(descriptor.key)
      switch v {
      case .int(let n): try c.encode(n, forKey: key)
      case .bool(let b): try c.encode(b, forKey: key)
      case .string(let s): try c.encode(s, forKey: key)
      case .stringMap(let m): try c.encode(m, forKey: key)
      }
    }
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: DynamicKey.self)
    var out: [SettingID: SettingValue] = [:]
    for key in c.allKeys {
      guard let descriptor = SettingsRegistry.all.first(where: { $0.key == key.stringValue })
      else { continue }
      if let v = try? descriptor.domain.decodeValue(from: c, forKey: key) { out[descriptor.id] = v }
    }
    self.init(out)
  }
}
