import Foundation

/// `hooks.json`（`{ "hooks": { "<イベント名>": [ { "command", "args", "extensions" } ] } }`、agent-plugins.org v1.1）
/// パーサ。イベント単位・ハンドラ単位で隔離して検証し、不正な部分だけを除外する。ハンドラは閉じたスキーマとし、
/// 未知キーを持つハンドラは実行しない。
enum HarnessHooksManifestParser {
  struct Section: Equatable, Sendable {
    var handlers: [HarnessExtensionHookHandler] = []
    var incomplete = false
    var diagnostics: [HarnessExtensionDiagnostic] = []
  }

  struct Context {
    let reader: HarnessExtensionPackageReader
    let plugin: String?
  }

  static let fileName = "hooks.json"
  static let maxEvents = 64
  static let maxHandlersPerEvent = 128
  static let maxArgs = 256
  static let pluginRootToken = "${PLUGIN_ROOT}"

  private static let handlerKeys: Set<String> = ["command", "args", "extensions"]

  private enum HandlerOutcome {
    case parsed(HarnessExtensionHookHandler)
    case truncated
  }

  private enum CommandOutcome {
    case resolved(HarnessExtensionHookCommand)
    case invalid(HarnessExtensionDiagnostic)
    case truncated
  }

  private struct Fields {
    var command: String?
    var args: [String] = []
    var diagnostics: [HarnessExtensionDiagnostic] = []
  }

  /// トップレベルが壊れている場合はハンドラ 0 件の不完全セクションを返す。予算が尽きたハンドラ以降は読み込まない。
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
    switch resolveCommand(command, reader: context.reader, budget: &budget) {
    case .resolved(let resolved):
      return handler(event, context, command: resolved, args: fields.args)
    case .invalid(let diagnostic):
      return handler(event, context, command: nil, diagnostics: [diagnostic])
    case .truncated:
      return .truncated
    }
  }

  /// `command` が `nil` のハンドラは実行しない。
  private static func handler(
    _ event: HarnessHookEvent, _ context: Context, command: HarnessExtensionHookCommand?,
    args: [String] = [], diagnostics: [HarnessExtensionDiagnostic] = []
  ) -> HandlerOutcome {
    .parsed(
      HarnessExtensionHookHandler(
        event: event, source: context.reader.source, plugin: context.plugin,
        pluginRootPath: context.reader.rootPath, command: command, args: args,
        validity: command == nil ? .invalid : .valid, diagnostics: diagnostics))
  }

  /// `command` は未解決のまま返す。`args` 各要素の `${PLUGIN_ROOT}` は `pluginRoot` へ置換する。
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
      switch validateCommand(value) {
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
      switch validateArgs(value, pluginRoot: pluginRoot) {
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

  private static func validateCommand(
    _ value: HarnessJSONValue
  ) -> Result<String, HarnessExtensionDiagnostic> {
    switch HarnessExtensionJSONDocument.plainText(value, key: "command") {
    case .failure(let diagnostic):
      return .failure(diagnostic)
    case .success(let text):
      guard !text.isEmpty else {
        return .failure(.error(.emptyValue(key: "command"), "キー「command」は空にできません。"))
      }
      guard !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
      else {
        return .failure(.error(.forbiddenCharacter, "キー「command」に制御文字は使用できません。"))
      }
      return .success(text)
    }
  }

  private static func validateArgs(
    _ value: HarnessJSONValue, pluginRoot: String
  ) -> Result<[String], HarnessExtensionDiagnostic> {
    guard let items = value.arrayValue else {
      return .failure(.error(.typeMismatch(key: "args"), "キー「args」は文字列配列である必要があります。"))
    }
    guard items.count <= maxArgs else {
      return .failure(.error(.tooManyItems(key: "args"), "キー「args」の要素数が上限（256 件）を超えています。"))
    }
    var args: [String] = []
    for item in items {
      switch HarnessExtensionJSONDocument.plainText(item, key: "args") {
      case .failure(let diagnostic):
        return .failure(diagnostic)
      case .success(let text):
        args.append(text.replacingOccurrences(of: pluginRootToken, with: pluginRoot))
      }
    }
    return .success(args)
  }

  /// 中身は解釈しない（他クライアント向けの拡張領域）。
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

  /// `${PLUGIN_ROOT}/` で始まるパスと `/` を含む相対パスはパッケージ境界内で解決し、絶対パスは字句だけを検証し、
  /// `/` を含まない名前は起動時に `PATH` で解決する裸コマンドとして保持する。
  private static func resolveCommand(
    _ command: String, reader: HarnessExtensionPackageReader,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> CommandOutcome {
    let invalid = CommandOutcome.invalid(
      .error(.invalidHookCommand, "キー「command」に指定できない形式のパスです。"))
    let prefix = pluginRootToken + "/"
    if command.hasPrefix(prefix) {
      let relative = String(command.dropFirst(prefix.count))
      guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains(pluginRootToken) else {
        return invalid
      }
      return resolvePackageRelative(relative, raw: command, reader: reader, budget: &budget)
    }
    guard !command.contains(pluginRootToken) else { return invalid }
    if command.hasPrefix("/") {
      let components = command.split(separator: "/", omittingEmptySubsequences: false)
      guard command != "/", !command.hasSuffix("/"), !components.contains("..") else {
        return invalid
      }
      return .resolved(.absolutePath(command))
    }
    if command.contains("/") {
      return resolvePackageRelative(command, raw: command, reader: reader, budget: &budget)
    }
    guard command != ".", command != "..",
      !command.unicodeScalars.contains(where: \.properties.isWhitespace)
    else { return invalid }
    return .resolved(.bareCommand(command))
  }

  private static func resolvePackageRelative(
    _ relative: String, raw: String, reader: HarnessExtensionPackageReader,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> CommandOutcome {
    guard !budget.isExhausted else { return .truncated }
    do {
      switch try reader.resolveExecutablePath(relative, budget: &budget) {
      case .resolved(let path):
        return .resolved(.packageRelative(resolvedPath: path, raw: raw))
      case .absent:
        return .invalid(.error(.notFound, "キー「command」で指定した実行ファイルが見つかりません。"))
      case .notExecutable:
        return .invalid(.error(.notExecutable, "キー「command」で指定したファイルに実行権限がありません。"))
      }
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return .truncated
    } catch {
      return .invalid(.fromConfinement((error as? HarnessFileConfinement.Failure) ?? .unreadable))
    }
  }
}
