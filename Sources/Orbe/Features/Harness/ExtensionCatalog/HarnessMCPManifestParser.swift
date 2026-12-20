import Foundation

/// `mcp.json`（`{ "mcpServers": { "<サーバー名>": { ... } } }`）パーサ。サーバーごとに隔離して検証し、不正な定義だけを
/// 除外する。サーバー定義は閉じたスキーマとし、実行時の意味が変わる未知キーと `cwd` を拒否する。
enum HarnessMCPManifestParser {
  struct Section: Equatable, Sendable {
    var servers: [HarnessExtensionMCPServer] = []
    var incomplete = false
    var diagnostics: [HarnessExtensionDiagnostic] = []
  }

  struct Context {
    let reader: HarnessExtensionPackageReader
    let plugin: String?
  }

  static let fileName = "mcp.json"
  static let maxServers = 512
  static let pluginRootToken = "${PLUGIN_ROOT}"

  private enum ServerOutcome {
    case parsed(HarnessExtensionMCPServer)
    case truncated
  }

  private enum TransportKind {
    case stdio
    case http
  }

  private enum CommandOutcome {
    case resolved(HarnessExtensionMCPCommand)
    case invalid(HarnessExtensionDiagnostic)
    case truncated
  }

  /// トップレベルが壊れている場合はサーバー 0 件の不完全セクションを返す。予算が尽きたサーバー以降は読み込まない。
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
    for key in HarnessExtensionJSONDocument.sortedKeys(object) where key != "mcpServers" {
      guard let value = object[key] else { continue }
      if let diagnostic = topLevelDiagnostic(key: key, value: value) {
        HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &section.diagnostics)
      }
    }
    guard let rawServers = object["mcpServers"] else {
      section.incomplete = true
      section.diagnostics.append(
        .error(.missingRequiredKey("mcpServers"), "必須キー「mcpServers」がありません。"))
      return section
    }
    guard let servers = rawServers.objectValue else {
      section.incomplete = true
      section.diagnostics.append(
        .error(.typeMismatch(key: "mcpServers"), "キー「mcpServers」はオブジェクトである必要があります。"))
      return section
    }
    parseServers(servers, context: context, budget: &budget, into: &section)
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

  private static func parseServers(
    _ servers: [String: HarnessJSONValue], context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget, into section: inout Section
  ) {
    let keys = HarnessExtensionJSONDocument.sortedKeys(servers)
    if keys.count > maxServers {
      section.incomplete = true
      section.diagnostics.append(
        .error(
          .entryLimitExceeded, "MCP サーバー数が上限（512 件）を超えたため、先頭 512 件だけを読み込みました。"))
    }
    for key in keys.prefix(maxServers) {
      guard let value = servers[key] else { continue }
      switch parseServer(name: key, value: value, context: context, budget: &budget) {
      case .parsed(let server):
        section.servers.append(server)
      case .truncated:
        section.incomplete = true
        section.diagnostics.append(.layerReadLimitExceeded())
        return
      }
    }
  }

  private static func parseServer(
    name: String, value: HarnessJSONValue, context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> ServerOutcome {
    let invalid = { (diagnostics: [HarnessExtensionDiagnostic]) in
      ServerOutcome.parsed(
        HarnessExtensionMCPServer(
          name: name, source: context.reader.source, plugin: context.plugin,
          pluginRootPath: context.reader.rootPath, transport: nil,
          validity: .invalid, diagnostics: diagnostics))
    }
    if let diagnostic = nameDiagnostic(name) { return invalid([diagnostic]) }
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    guard let object = value.objectValue else {
      return invalid([
        .error(.typeMismatch(key: name), "MCP サーバー「\(label)」の定義はオブジェクトである必要があります。")
      ])
    }
    let transport: HarnessExtensionMCPTransport
    switch transportKind(object) {
    case .failure(let diagnostic):
      return invalid([diagnostic])
    case .success(.http):
      switch HarnessMCPServerFields.http(object) {
      case .invalid(let diagnostics): return invalid(diagnostics)
      case .valid(let parsed): transport = parsed
      }
    case .success(.stdio):
      let fields: HarnessMCPServerFields.Stdio
      switch HarnessMCPServerFields.stdio(object, pluginRoot: context.reader.rootPath) {
      case .invalid(let diagnostics): return invalid(diagnostics)
      case .valid(let parsed): fields = parsed
      }
      switch resolveCommand(fields.command, reader: context.reader, budget: &budget) {
      case .resolved(let command):
        transport = .stdio(command: command, args: fields.args, env: fields.env)
      case .invalid(let diagnostic):
        return invalid([diagnostic])
      case .truncated:
        return .truncated
      }
    }
    return .parsed(
      HarnessExtensionMCPServer(
        name: name, source: context.reader.source, plugin: context.plugin,
        pluginRootPath: context.reader.rootPath, transport: transport,
        validity: .valid, diagnostics: []))
  }

  private static func nameDiagnostic(_ name: String) -> HarnessExtensionDiagnostic? {
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    guard HarnessIdentifier.isValidMCPServerName(name) else {
      return .error(.invalidMCPServerName(name), "MCP サーバー名「\(label)」が規約に違反しています。")
    }
    guard !HarnessIdentifier.isReservedMCPServerName(name) else {
      return .error(.reservedMCPServerName(name), "MCP サーバー名「\(label)」は予約されているため使用できません。")
    }
    return nil
  }

  /// `type` 省略時は `command` があり `url` がない定義だけを stdio とみなす。
  private static func transportKind(
    _ object: [String: HarnessJSONValue]
  ) -> Result<TransportKind, HarnessExtensionDiagnostic> {
    guard let rawType = object["type"] else {
      guard object["command"] != nil, object["url"] == nil else {
        return .failure(.error(.missingRequiredKey("type"), "必須キー「type」がありません。"))
      }
      return .success(.stdio)
    }
    guard let type = rawType.stringValue else {
      return .failure(.error(.typeMismatch(key: "type"), "キー「type」は文字列である必要があります。"))
    }
    switch type {
    case "stdio":
      return .success(.stdio)
    case "streamable-http", "http":
      return .success(.http)
    default:
      let label = HarnessExtensionDiagnostic.safeLabel(type)
      return .failure(
        .error(.unsupportedMCPTransport(type), "MCP サーバーの接続方式「\(label)」には対応していません。"))
    }
  }

  /// `${PLUGIN_ROOT}/` で始まるパスと `/` を含む相対パスはパッケージ境界内で解決し、絶対パスは構文だけを検証し、
  /// `/` を含まない名前は接続時に `PATH` で解決する裸コマンドとして保持する。`/` は直後の結合文字に吸収されないよう
  /// UTF-8 バイト単位で判定する。
  private static func resolveCommand(
    _ command: String, reader: HarnessExtensionPackageReader,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> CommandOutcome {
    typealias Path = HarnessAdapterPathValidator
    let invalid = CommandOutcome.invalid(
      .error(.invalidMCPCommand, "キー「command」に指定できない形式のパスです。"))
    let prefix = (pluginRootToken + "/").utf8
    if command.utf8.starts(with: prefix) {
      guard
        let relative = String(validating: command.utf8.dropFirst(prefix.count), as: UTF8.self),
        !relative.isEmpty, !Path.hasLeadingSlash(relative), !relative.contains(pluginRootToken)
      else { return invalid }
      return resolvePackageRelative(relative, raw: command, reader: reader, budget: &budget)
    }
    guard !command.contains(pluginRootToken) else { return invalid }
    if Path.hasLeadingSlash(command) {
      guard !Path.hasTrailingSlash(command),
        !Path.splitSlashUTF8(command).contains(where: Path.isDotDotUTF8)
      else { return invalid }
      return .resolved(.absolutePath(command))
    }
    if command.utf8.contains(0x2F) {
      return resolvePackageRelative(command, raw: command, reader: reader, budget: &budget)
    }
    guard !Path.isDotUTF8(command), !Path.isDotDotUTF8(command),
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
