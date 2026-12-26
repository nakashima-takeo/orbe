import Foundation

enum HarnessExtensionCommand: Equatable, Sendable {
  case packageRelative(resolvedPath: String, raw: String)
  case absolutePath(String)
  case bareCommand(String)
}

enum HarnessExtensionCommandResolver {
  enum Outcome {
    case resolved(HarnessExtensionCommand)
    case invalid(HarnessExtensionDiagnostic)
    case truncated
  }

  static let pluginRootToken = "${PLUGIN_ROOT}"
  static let pluginDataToken = "${PLUGIN_DATA}"
  static let maxArgs = 256

  static func validateText(_ value: HarnessJSONValue) -> Result<String, HarnessExtensionDiagnostic>
  {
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
      if let diagnostic = unsupportedPlaceholder(in: text, key: "command") {
        return .failure(diagnostic)
      }
      return .success(text)
    }
  }

  static func unsupportedPlaceholder(
    in text: String, key: String
  ) -> HarnessExtensionDiagnostic? {
    guard text.range(of: pluginDataToken, options: .literal) != nil else { return nil }
    return .error(
      .unsupportedPlaceholder(pluginDataToken), "キー「\(key)」の \(pluginDataToken) には対応していません。")
  }

  static func validateArgs(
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
        if let diagnostic = unsupportedPlaceholder(in: text, key: "args") {
          return .failure(diagnostic)
        }
        args.append(expandPluginRoot(text, pluginRoot: pluginRoot))
      }
    }
    return .success(args)
  }

  static func expandPluginRoot(_ text: String, pluginRoot: String) -> String {
    text.replacingOccurrences(of: pluginRootToken, with: pluginRoot, options: .literal)
  }

  static func resolve(
    _ command: String, malformed: HarnessExtensionDiagnosticCode,
    reader: HarnessExtensionPackageReader, budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> Outcome {
    typealias Path = HarnessAdapterPathValidator
    let invalid = Outcome.invalid(.error(malformed, "キー「command」に指定できない形式のパスです。"))
    let prefix = (pluginRootToken + "/").utf8
    if command.utf8.starts(with: prefix) {
      guard
        let relative = String(validating: command.utf8.dropFirst(prefix.count), as: UTF8.self),
        !relative.isEmpty, !Path.hasLeadingSlash(relative),
        relative.range(of: pluginRootToken, options: .literal) == nil
      else { return invalid }
      return resolvePackageRelative(relative, raw: command, reader: reader, budget: &budget)
    }
    guard command.range(of: pluginRootToken, options: .literal) == nil else { return invalid }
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
  ) -> Outcome {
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
