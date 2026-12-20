import Foundation

/// `roles.json`（`{ "<役割名>": { "description", "instructions" | "instructionsFile" } }`）パーサ。
/// 役割ごとに隔離して検証し、不正な役割だけを除外する。`instructionsFile` はパッケージ境界内から読み込む。
enum HarnessRolesManifestParser {
  struct Section: Equatable, Sendable {
    var roles: [HarnessExtensionRole] = []
    var incomplete = false
    var diagnostics: [HarnessExtensionDiagnostic] = []
  }

  struct Context {
    let reader: HarnessExtensionPackageReader
    let plugin: String?
  }

  static let fileName = "roles.json"
  static let maxRoles = 512

  private static let allowedKeys: Set<String> = ["description", "instructions", "instructionsFile"]

  private enum RoleOutcome {
    case parsed(HarnessExtensionRole)
    case truncated
  }

  private enum FileOutcome {
    case loaded(String?, path: String)
    case invalid(HarnessExtensionDiagnostic)
    case truncated
  }

  private struct Fields {
    var description: String?
    var instructions: String?
    var instructionsFile: String?
    var diagnostics: [HarnessExtensionDiagnostic] = []

    var hasError: Bool { diagnostics.contains { $0.severity == .error } }
  }

  /// トップレベルが壊れている場合は役割 0 件の不完全セクションを返す。予算が尽きた役割以降は読み込まない。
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
    let keys = HarnessExtensionJSONDocument.sortedKeys(object)
    if keys.count > maxRoles {
      section.incomplete = true
      section.diagnostics.append(
        .error(.entryLimitExceeded, "役割数が上限（512 件）を超えたため、先頭 512 件だけを読み込みました。"))
    }
    for key in keys.prefix(maxRoles) {
      guard let value = object[key] else { continue }
      switch parseRole(name: key, value: value, context: context, budget: &budget) {
      case .parsed(let role):
        section.roles.append(role)
      case .truncated:
        section.incomplete = true
        section.diagnostics.append(.layerReadLimitExceeded())
        return section
      }
    }
    return section
  }

  private static func parseRole(
    name: String, value: HarnessJSONValue, context: Context,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> RoleOutcome {
    let qualified = HarnessIdentifier.QualifiedName(plugin: context.plugin, localName: name)
    let label = HarnessExtensionDiagnostic.safeLabel(name)
    guard HarnessIdentifier.isValidSegment(name) else {
      return .parsed(
        invalidRole(
          qualified, context: context,
          [.error(.invalidRoleName(name), "役割名「\(label)」が規約に違反しています。")]))
    }
    guard let object = value.objectValue else {
      return .parsed(
        invalidRole(
          qualified, context: context,
          [.error(.typeMismatch(key: name), "役割「\(label)」の定義はオブジェクトである必要があります。")]))
    }
    var fields = validateFields(object)
    guard !fields.hasError else {
      return .parsed(invalidRole(qualified, context: context, fields.diagnostics))
    }
    var instructionsFilePath: String?
    if let relativePath = fields.instructionsFile {
      switch loadInstructionsFile(relativePath, reader: context.reader, budget: &budget) {
      case .loaded(let text, let path):
        fields.instructions = text
        instructionsFilePath = path
      case .invalid(let diagnostic):
        return .parsed(invalidRole(qualified, context: context, [diagnostic]))
      case .truncated:
        return .truncated
      }
    }
    return .parsed(
      HarnessExtensionRole(
        name: qualified, source: context.reader.source, description: fields.description,
        instructions: fields.instructions, instructionsFilePath: instructionsFilePath,
        validity: .valid, diagnostics: fields.diagnostics))
  }

  private static func loadInstructionsFile(
    _ relativePath: String, reader: HarnessExtensionPackageReader,
    budget: inout HarnessExtensionPackageReader.LayerBudget
  ) -> FileOutcome {
    guard !budget.isExhausted else { return .truncated }
    let file: HarnessExtensionPackageReader.File
    do {
      guard let read = try reader.readOptionalFile(relativePath, budget: &budget) else {
        return .invalid(
          .error(.missingInstructionsFile, "instructionsFile で指定したファイルが見つかりません。"))
      }
      file = read
    } catch is HarnessFileConfinement.LayerBudgetExceeded {
      return .truncated
    } catch {
      return .invalid(.fromConfinement((error as? HarnessFileConfinement.Failure) ?? .unreadable))
    }
    switch decodeInstructionFile(file.data) {
    case .success(let text):
      return .loaded(text, path: file.path)
    case .failure(let diagnostic):
      return .invalid(diagnostic)
    }
  }

  private static func validateFields(_ object: [String: HarnessJSONValue]) -> Fields {
    var fields = Fields()
    for key in HarnessExtensionJSONDocument.sortedKeys(object) where !allowedKeys.contains(key) {
      let label = HarnessExtensionDiagnostic.safeLabel(key)
      HarnessExtensionDiagnostic.appendBounded(
        .error(.unknownKey(key), "未定義のキー「\(label)」は使用できません。"), into: &fields.diagnostics)
    }
    if let value = object["description"] {
      record(HarnessExtensionJSONDocument.nonEmptyText(value, key: "description"), into: &fields) {
        $0.description = $1
      }
    } else {
      HarnessExtensionDiagnostic.appendBounded(
        .error(.missingRequiredKey("description"), "必須キー「description」がありません。"),
        into: &fields.diagnostics)
    }
    switch (object["instructions"], object["instructionsFile"]) {
    case (.some, .some):
      HarnessExtensionDiagnostic.appendBounded(
        .error(
          .conflictingRoleInstructions, "キー「instructions」と「instructionsFile」は同時に指定できません。"),
        into: &fields.diagnostics)
    case (.some(let value), .none):
      record(validateInlineInstructions(value), into: &fields) { $0.instructions = $1 }
    case (.none, .some(let value)):
      record(validateInstructionsFile(value), into: &fields) { $0.instructionsFile = $1 }
    case (.none, .none):
      break
    }
    return fields
  }

  private static func record<Value>(
    _ result: Result<Value, HarnessExtensionDiagnostic>, into fields: inout Fields,
    _ store: (inout Fields, Value) -> Void
  ) {
    switch result {
    case .success(let value):
      store(&fields, value)
    case .failure(let diagnostic):
      HarnessExtensionDiagnostic.appendBounded(diagnostic, into: &fields.diagnostics)
    }
  }

  private static func validateInlineInstructions(
    _ value: HarnessJSONValue
  ) -> Result<String?, HarnessExtensionDiagnostic> {
    guard let text = value.stringValue else {
      return .failure(
        .error(.typeMismatch(key: "instructions"), "キー「instructions」は文字列である必要があります。"))
    }
    guard !text.utf8.contains(0) else {
      return .failure(.error(.forbiddenCharacter, "キー「instructions」に NUL 文字は使用できません。"))
    }
    let normalized = HarnessInstructionText.normalizeForPrompt(text)
    return .success(normalized.isEmpty ? nil : normalized)
  }

  /// 先頭 `/` を禁じ、最終成分が小文字 `.md` で終わる（`.md` 単体を除く）相対パスだけを受理する。
  private static func validateInstructionsFile(
    _ value: HarnessJSONValue
  ) -> Result<String, HarnessExtensionDiagnostic> {
    let invalid = HarnessExtensionDiagnostic.error(
      .invalidInstructionsFile,
      "キー「instructionsFile」はパッケージ内の `.md` ファイルを指す相対パスである必要があります。")
    guard let path = value.stringValue else {
      return .failure(
        .error(.typeMismatch(key: "instructionsFile"), "キー「instructionsFile」は文字列である必要があります。"))
    }
    let utf8 = path.utf8
    guard !utf8.isEmpty, utf8.first != 0x2F,
      !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
      !HarnessIdentifier.containsForbiddenScalarCharacter(path),
      let last = utf8.split(separator: 0x2F, omittingEmptySubsequences: false).last,
      last.count > 3, last.suffix(3).elementsEqual(".md".utf8)
    else { return .failure(invalid) }
    return .success(path)
  }

  private static func decodeInstructionFile(
    _ data: Data
  ) -> Result<String?, HarnessExtensionDiagnostic> {
    let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
    guard !bytes.contains(0) else {
      return .failure(.error(.forbiddenCharacter, "NUL バイトは使用できません。"))
    }
    guard let text = String(validating: bytes, as: UTF8.self) else {
      return .failure(.error(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。"))
    }
    let normalized = HarnessInstructionText.normalizeForPrompt(text)
    return .success(normalized.isEmpty ? nil : normalized)
  }

  private static func invalidRole(
    _ name: HarnessIdentifier.QualifiedName, context: Context,
    _ diagnostics: [HarnessExtensionDiagnostic]
  ) -> HarnessExtensionRole {
    HarnessExtensionRole(
      name: name, source: context.reader.source, description: nil, instructions: nil,
      instructionsFilePath: nil, validity: .invalid, diagnostics: diagnostics)
  }
}
