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

  private enum ServerOutcome {
    case parsed(HarnessExtensionMCPServer)
    case truncated
  }

  private enum TransportKind {
    case stdio
    case http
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
      switch HarnessExtensionCommandResolver.resolve(
        fields.command, malformed: .invalidMCPCommand, reader: context.reader, budget: &budget)
      {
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
}
