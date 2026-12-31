import Foundation

enum HarnessMCPServerFields {
  enum Parsed<Value> {
    case valid(Value)
    case invalid([HarnessExtensionDiagnostic])
  }

  struct Stdio {
    let command: String
    let args: [String]
    let env: [HarnessACPMCPServer.EnvEntry]
  }

  static let maxEnv = 256
  static let maxHeaders = 128

  private static let headerSymbols = Set("!#$%&'*+-.^_`|~".utf8)

  static func stdio(_ object: [String: HarnessJSONValue], pluginRoot: String) -> Parsed<Stdio> {
    var diagnostics: [HarnessExtensionDiagnostic] = []
    var command: String?
    var args: [String] = []
    var env: [HarnessACPMCPServer.EnvEntry] = []
    if let value = object["command"] {
      record(HarnessExtensionCommandResolver.validateText(value), into: &diagnostics) {
        command = $0
      }
    } else {
      HarnessExtensionDiagnostic.appendBounded(
        .error(.missingRequiredKey("command"), "必須キー「command」がありません。"), into: &diagnostics)
    }
    if let value = object["args"] {
      record(
        HarnessExtensionCommandResolver.validateArgs(
          value, rootVariables: HarnessPluginRootVariable.allCases, pluginRoot: pluginRoot),
        into: &diagnostics
      ) { args = $0 }
    }
    if let value = object["env"] {
      record(validateEnv(value, pluginRoot: pluginRoot), into: &diagnostics) { env = $0 }
    }
    guard let command, diagnostics.isEmpty else { return .invalid(diagnostics) }
    return .valid(Stdio(command: command, args: args, env: env))
  }

  static func http(_ object: [String: HarnessJSONValue]) -> Parsed<HarnessExtensionMCPTransport> {
    var diagnostics: [HarnessExtensionDiagnostic] = []
    var url: String?
    var headers: [HarnessACPMCPServer.HTTPHeader] = []
    if let value = object["url"] {
      record(validateURL(value), into: &diagnostics) { url = $0 }
    } else {
      HarnessExtensionDiagnostic.appendBounded(
        .error(.missingRequiredKey("url"), "必須キー「url」がありません。"), into: &diagnostics)
    }
    if let value = object["headers"] {
      record(validateHeaders(value), into: &diagnostics) { headers = $0 }
    }
    guard let url, diagnostics.isEmpty else { return .invalid(diagnostics) }
    return .valid(.http(url: url, headers: headers))
  }

  private static func record<Value>(
    _ result: Result<Value, HarnessExtensionDiagnostic>,
    into diagnostics: inout [HarnessExtensionDiagnostic], _ store: (Value) -> Void
  ) {
    switch result {
    case .success(let value):
      store(value)
    case .failure(let diagnostic):
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &diagnostics)
    }
  }

  private static func validateEnv(
    _ value: HarnessJSONValue, pluginRoot: String
  ) -> Result<[HarnessACPMCPServer.EnvEntry], HarnessExtensionDiagnostic> {
    guard let object = value.objectValue else {
      return .failure(.error(.typeMismatch(key: "env"), "キー「env」はオブジェクトである必要があります。"))
    }
    guard object.count <= maxEnv else {
      return .failure(.error(.tooManyItems(key: "env"), "キー「env」の要素数が上限（256 件）を超えています。"))
    }
    var entries: [HarnessACPMCPServer.EnvEntry] = []
    for key in HarnessExtensionJSONDocument.sortedKeys(object) {
      guard let raw = object[key] else { continue }
      guard !key.isEmpty, !key.utf8.contains(UInt8(ascii: "=")), !containsControl(key),
        !HarnessIdentifier.containsForbiddenScalarCharacter(key)
      else {
        let label = HarnessExtensionDiagnostic.safeLabel(key)
        return .failure(.error(.invalidEntryName, "環境変数名「\(label)」は使用できません。"))
      }
      switch HarnessExtensionJSONDocument.plainText(raw, key: "env.\(key)") {
      case .failure(let diagnostic):
        return .failure(diagnostic)
      case .success(let text):
        entries.append(
          .init(
            name: key,
            value: HarnessExtensionCommandResolver.expand(
              text, HarnessPluginRootVariable.allCases, pluginRoot: pluginRoot)))
      }
    }
    return .success(entries)
  }

  private static func validateURL(
    _ value: HarnessJSONValue
  ) -> Result<String, HarnessExtensionDiagnostic> {
    let invalid = HarnessExtensionDiagnostic.error(
      .invalidMCPURL, "キー「url」は認証情報とフラグメントを含まない http または https の URL である必要があります。")
    switch HarnessExtensionJSONDocument.plainText(value, key: "url") {
    case .failure(let diagnostic):
      return .failure(diagnostic)
    case .success(let text):
      guard !text.isEmpty, !containsControl(text),
        !text.unicodeScalars.contains(where: \.properties.isWhitespace),
        let components = URLComponents(string: text),
        let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
        let host = components.host, !host.isEmpty,
        components.user == nil, components.password == nil, components.fragment == nil
      else { return .failure(invalid) }
      return .success(text)
    }
  }

  private static func validateHeaders(
    _ value: HarnessJSONValue
  ) -> Result<[HarnessACPMCPServer.HTTPHeader], HarnessExtensionDiagnostic> {
    guard let object = value.objectValue else {
      return .failure(
        .error(.typeMismatch(key: "headers"), "キー「headers」はオブジェクトである必要があります。"))
    }
    guard object.count <= maxHeaders else {
      return .failure(
        .error(.tooManyItems(key: "headers"), "キー「headers」の要素数が上限（128 件）を超えています。"))
    }
    var headers: [HarnessACPMCPServer.HTTPHeader] = []
    var seen: Set<String> = []
    for key in HarnessExtensionJSONDocument.sortedKeys(object) {
      guard let raw = object[key] else { continue }
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      guard isHeaderName(key) else {
        return .failure(.error(.invalidMCPHeaderName(key), "HTTP ヘッダー名「\(label)」は使用できません。"))
      }
      guard seen.insert(key.lowercased()).inserted else {
        return .failure(.error(.duplicateKey(key), "HTTP ヘッダー名「\(label)」が重複しています。"))
      }
      switch HarnessExtensionJSONDocument.plainText(raw, key: "headers.\(key)") {
      case .failure(let diagnostic):
        return .failure(diagnostic)
      case .success(let text):
        guard !text.utf8.contains(0x0D), !text.utf8.contains(0x0A) else {
          return .failure(
            .error(.forbiddenCharacter, "HTTP ヘッダー「\(label)」の値に改行は使用できません。"))
        }
        headers.append(.init(name: key, value: text))
      }
    }
    return .success(headers)
  }

  private static func isHeaderName(_ name: String) -> Bool {
    let bytes = name.utf8
    return !bytes.isEmpty
      && bytes.allSatisfy { byte in
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
          || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
          || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
          || headerSymbols.contains(byte)
      }
  }

  private static func containsControl(_ text: String) -> Bool {
    text.unicodeScalars.contains { $0.properties.generalCategory == .control }
  }
}
