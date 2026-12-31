import Foundation

enum HarnessHooksManifestParser {
  struct Section: Equatable, Sendable {
    var handlers: [HarnessExtensionHookHandler] = []
    var incomplete = false
    var isUnsupportedFormat = false
    var diagnostics: [HarnessExtensionDiagnostic] = []
  }

  struct Context {
    let reader: HarnessExtensionPackageReader
    let plugin: String?
    let mayHoldOtherToolFormat: Bool
  }

  static let fileName = "hooks.json"
  static let maxEvents = 64
  static let maxHandlersPerEvent = 128

  private static let rootVariables: [HarnessPluginRootVariable] = [.agentPlugins]
  private static let handlerKeys: Set<String> = ["command", "args", "extensions"]
  private static let agentPluginsEvents = Set(HarnessHookEvent.allCases.map(\.rawValue))
    .union(["PreToolUse"])

  private enum HandlerOutcome {
    case parsed(HarnessExtensionHookHandler)
    case truncated
  }

  private struct Fields {
    var command: String?
    var args: [String] = []
    var diagnostics: [HarnessExtensionDiagnostic] = []
  }

  static func parse(
    data: Data, context: Context, budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> Section {
    let object: [String: HarnessJSONValue]
    switch HarnessExtensionJSONDocument.parseObject(data, fileName: fileName) {
    case .failure(let diagnostic):
      return Section(incomplete: true, diagnostics: [diagnostic])
    case .success(let parsed):
      object = parsed
    }
    if context.plugin != nil, isOtherToolFormat(object) {
      return Section(isUnsupportedFormat: true)
    }
    if context.mayHoldOtherToolFormat, !isAgentPluginsFormat(object) {
      return Section(isUnsupportedFormat: true)
    }
    var section = Section()
    for key in HarnessExtensionJSONDocument.sortedKeys(object) where key != "hooks" {
      guard let value = object[key] else { continue }
      if let diagnostic = topLevelDiagnostic(key: key, value: value) {
        HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &section.diagnostics)
      }
    }
    guard let rawHooks = object["hooks"] else {
      section.incomplete = true
      section.diagnostics.append(
        .error(.missingRequiredKey("hooks"), "必須キー「hooks」がありません。"))
      return section
    }
    guard let events = rawHooks.objectValue else {
      section.incomplete = true
      section.diagnostics.append(
        .error(.typeMismatch(key: "hooks"), "キー「hooks」はオブジェクトである必要があります。"))
      return section
    }
    parseEvents(events, context: context, budget: &budget, into: &section)
    return section
  }

  private static func isOtherToolFormat(_ object: [String: HarnessJSONValue]) -> Bool {
    guard object["version"] == nil else { return true }
    let handlers = (object["hooks"]?.objectValue ?? [:]).values.flatMap { $0.arrayValue ?? [] }
    return handlers.contains { $0.objectValue?["hooks"]?.arrayValue != nil }
  }

  private static func isAgentPluginsFormat(_ object: [String: HarnessJSONValue]) -> Bool {
    guard object["$schema"] == nil else { return true }
    guard let events = object["hooks"]?.objectValue else { return false }
    return events.isEmpty
      || events.contains { event, handlers in
        agentPluginsEvents.contains(event)
          && (handlers.arrayValue ?? []).contains(where: isAgentPluginsHandler)
      }
  }

  private static func isAgentPluginsHandler(_ value: HarnessJSONValue) -> Bool {
    guard let handler = value.objectValue else { return false }
    return handler["command"]?.stringValue != nil && handler.keys.allSatisfy(handlerKeys.contains)
  }

  private static func topLevelDiagnostic(
    key: String, value: HarnessJSONValue
  ) -> HarnessExtensionDiagnostic? {
    guard key == "$schema" else {
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      return .warning(.unknownKey(key), "未定義のキー「\(label)」を無視しました。")
    }
    if case .failure(let diagnostic) = HarnessExtensionJSONDocument.plainText(value, key: key) {
      return diagnostic
    }
    return nil
  }

  private static func parseEvents(
    _ events: [String: HarnessJSONValue], context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget, into section: inout Section
  ) {
    let keys = HarnessExtensionJSONDocument.sortedKeys(events)
    if keys.count > maxEvents {
      section.incomplete = true
      section.diagnostics.append(
        .error(.entryLimitExceeded, "イベント数が上限（64 件）を超えたため、先頭 64 件だけを読み込みました。"))
    }
    for key in keys.prefix(maxEvents) {
      guard let value = events[key] else { continue }
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      guard let event = HarnessHookEvent(rawValue: key) else {
        HarnessExtensionDiagnostic.appendBounded(
          .error(.unsupportedHookEvent(key), "イベント「\(label)」には対応していません。"),
          into: &section.diagnostics)
        continue
      }
      guard let items = value.arrayValue else {
        HarnessExtensionDiagnostic.appendBounded(
          .error(.typeMismatch(key: key), "イベント「\(label)」の値は配列である必要があります。"),
          into: &section.diagnostics)
        continue
      }
      guard !items.isEmpty else {
        HarnessExtensionDiagnostic.appendBounded(
          .error(.emptyValue(key: key), "イベント「\(label)」の配列は空にできません。"),
          into: &section.diagnostics)
        continue
      }
      if items.count > maxHandlersPerEvent {
        section.incomplete = true
        HarnessExtensionDiagnostic.appendBounded(
          .error(
            .entryLimitExceeded,
            "イベント「\(label)」のハンドラ数が上限（128 件）を超えたため、先頭 128 件だけを読み込みました。"),
          into: &section.diagnostics)
      }
      for item in items.prefix(maxHandlersPerEvent) {
        switch parseHandler(event: event, value: item, context: context, budget: &budget) {
        case .parsed(let handler):
          section.handlers.append(handler)
        case .truncated:
          section.incomplete = true
          section.diagnostics.append(.layerReadLimitExceeded())
          return
        }
      }
    }
  }

  private static func parseHandler(
    event: HarnessHookEvent, value: HarnessJSONValue, context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> HandlerOutcome {
    guard let object = value.objectValue else {
      let label = HarnessExtensionDiagnostic.safeLabel(event.rawValue)
      return handler(
        event, context, command: nil,
        diagnostics: [
          .error(.typeMismatch(key: event.rawValue), "イベント「\(label)」のハンドラはオブジェクトである必要があります。")
        ])
    }
    let fields = handlerFields(object, pluginRoot: context.reader.rootPath)
    guard let command = fields.command, fields.diagnostics.isEmpty else {
      return handler(event, context, command: nil, diagnostics: fields.diagnostics)
    }
    switch HarnessExtensionCommandResolver.resolve(
      command, malformed: .invalidHookCommand, rootVariables: rootVariables,
      reader: context.reader, budget: &budget)
    {
    case .resolved(let resolved):
      return handler(event, context, command: resolved, args: fields.args)
    case .invalid(let diagnostic):
      return handler(event, context, command: nil, diagnostics: [diagnostic])
    case .truncated:
      return .truncated
    }
  }

  private static func handler(
    _ event: HarnessHookEvent, _ context: Context, command: HarnessExtensionCommand?,
    args: [String] = [], diagnostics: [HarnessExtensionDiagnostic] = []
  ) -> HandlerOutcome {
    .parsed(
      HarnessExtensionHookHandler(
        event: event, source: context.reader.source, plugin: context.plugin,
        pluginRootPath: context.reader.rootPath, command: command, args: args,
        validity: command == nil ? .invalid : .valid, diagnostics: diagnostics))
  }

  private static func handlerFields(
    _ object: [String: HarnessJSONValue], pluginRoot: String
  ) -> Fields {
    var fields = Fields()
    for key in HarnessExtensionJSONDocument.sortedKeys(object) where !handlerKeys.contains(key) {
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      HarnessExtensionDiagnostic.appendBounded(
        .error(.unknownKey(key), "未定義のキー「\(label)」は使用できません。"), into: &fields.diagnostics)
    }
    if let value = object["command"] {
      switch HarnessExtensionCommandResolver.validateText(value) {
      case .success(let command): fields.command = command
      case .failure(let diagnostic):
        HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &fields.diagnostics)
      }
    } else {
      HarnessExtensionDiagnostic.appendBounded(
        .error(.missingRequiredKey("command"), "必須キー「command」がありません。"),
        into: &fields.diagnostics)
    }
    if let value = object["args"] {
      switch HarnessExtensionCommandResolver.validateArgs(
        value, rootVariables: rootVariables, pluginRoot: pluginRoot)
      {
      case .success(let args): fields.args = args
      case .failure(let diagnostic):
        HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &fields.diagnostics)
      }
    }
    if let diagnostic = extensionsDiagnostic(object["extensions"]) {
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &fields.diagnostics)
    }
    return fields
  }

  private static func extensionsDiagnostic(_ value: HarnessJSONValue?)
    -> HarnessExtensionDiagnostic?
  {
    guard let value else { return nil }
    guard let members = value.objectValue, members.values.allSatisfy({ $0.objectValue != nil })
    else {
      return .error(
        .typeMismatch(key: "extensions"), "キー「extensions」はオブジェクトを値に持つオブジェクトである必要があります。")
    }
    return nil
  }
}
