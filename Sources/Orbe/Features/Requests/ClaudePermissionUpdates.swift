import Foundation

// 「今後も許可」で claude が保存する設定。すべてを説明できるときだけ作る。
struct ClaudePermissionUpdates: Equatable, Sendable {
  fileprivate enum Change: Equatable, Sendable {
    case rules([String])
    case directories([String])
    case acceptsEdits
  }

  fileprivate enum Destination: String, Sendable {
    case session, localSettings, projectSettings, userSettings
  }

  fileprivate struct Item: Equatable, Sendable {
    let change: Change
    let destination: Destination
  }

  let suggestions: HarnessJSONValue
  private let items: [Item]

  init?(_ suggestions: HarnessJSONValue?) {
    guard let suggestions, let values = suggestions.arrayValue, !values.isEmpty else { return nil }
    let items = values.compactMap { Item($0) }
    guard items.count == values.count else { return nil }
    self.suggestions = suggestions
    self.items = items
  }

  func text(_ localization: LocalizationStore) -> String {
    items.map { $0.text(localization) }.joined(separator: "\n\n")
  }

  static func acceptingEditsInSession(_ localization: LocalizationStore) -> String {
    Item(change: .acceptsEdits, destination: .session).text(localization)
  }
}

extension ClaudePermissionUpdates.Item {
  fileprivate init?(_ value: HarnessJSONValue) {
    guard
      let destination = value["destination"]?.stringValue
        .flatMap(ClaudePermissionUpdates.Destination.init(rawValue:)),
      let change = ClaudePermissionUpdates.Change(value)
    else { return nil }
    self.init(change: change, destination: destination)
  }

  fileprivate func text(_ localization: LocalizationStore) -> String {
    let scope: L10nKey =
      switch destination {
      case .session: .requestScopeSession
      case .localSettings: .requestScopeLocal
      case .projectSettings: .requestScopeProject
      case .userSettings: .requestScopeUser
      }
    return (change.lines(localization) + [localization.string(scope)]).joined(separator: "\n")
  }
}

extension ClaudePermissionUpdates.Change {
  fileprivate init?(_ value: HarnessJSONValue) {
    switch value["type"]?.stringValue {
    case "addRules" where value["behavior"]?.stringValue == "allow":
      guard let rules = Self.texts(value["rules"], Self.rule) else { return nil }
      self = .rules(rules)
    case "addDirectories":
      guard let directories = Self.texts(value["directories"], \.stringValue) else { return nil }
      self = .directories(directories)
    case "setMode" where value["mode"]?.stringValue == "acceptEdits": self = .acceptsEdits
    default: return nil
    }
  }

  // 見せる文字と保存される文字が違うものは、説明できない。
  private static func texts(
    _ value: HarnessJSONValue?, _ read: (HarnessJSONValue) -> String?
  ) -> [String]? {
    guard let values = value?.arrayValue, !values.isEmpty else { return nil }
    let texts = values.compactMap(read)
      .filter { !$0.isEmpty && HarnessTextSanitizer.sanitizeOutput($0) == $0 }
    return texts.count == values.count ? texts : nil
  }

  private static func rule(_ value: HarnessJSONValue) -> String? {
    guard let toolName = value["toolName"]?.stringValue else { return nil }
    guard let content = value["ruleContent"] else { return toolName }
    return content.stringValue.map { "\(toolName)(\($0))" }
  }

  fileprivate func lines(_ localization: LocalizationStore) -> [String] {
    switch self {
    case .rules(let rules): [localization.string(.requestScopeRules)] + rules
    case .directories(let paths): [localization.string(.requestScopeDirectories)] + paths
    case .acceptsEdits: [localization.string(.requestScopeAcceptEdits)]
    }
  }
}
