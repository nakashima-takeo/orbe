import Foundation

/// `plugin.json`・`roles.json` 共通の厳密前処理（1 MiB 上限・BOM 禁止・NUL 禁止・厳密 UTF-8）と値検証。
enum HarnessExtensionJSONDocument {
  static func parseObject(
    _ data: Data, fileName: String
  ) -> Result<[String: HarnessJSONValue], HarnessExtensionDiagnostic> {
    guard data.count <= HarnessFileConfinement.Limits.maxMarkdownBytes else {
      return .failure(.error(.fileTooLarge, "ファイルサイズが上限（1 MiB）を超えています。"))
    }
    if data.starts(with: [0xEF, 0xBB, 0xBF]) {
      return .failure(.error(.bomNotAllowed, "\(fileName) に UTF-8 BOM は使用できません。"))
    }
    guard !data.contains(0x00) else {
      return .failure(.error(.forbiddenCharacter, "\(fileName) に NUL バイトは使用できません。"))
    }
    guard String(validating: data, as: UTF8.self) != nil else {
      return .failure(.error(.invalidUTF8, "UTF-8 として解釈できないバイト列が含まれています。"))
    }
    guard let value = HarnessJSONValue.parse(line: data) else {
      return .failure(.error(.invalidJSON, "\(fileName) を JSON として解釈できません。"))
    }
    guard let object = value.objectValue else {
      return .failure(
        .error(.typeMismatch(key: fileName), "\(fileName) の最上位は JSON オブジェクトである必要があります。"))
    }
    return .success(object)
  }

  /// 文字列型・禁止文字なし・トリム後非空を検証し、トリム済みの値を返す。
  static func nonEmptyText(
    _ value: HarnessJSONValue, key: String
  ) -> Result<String, HarnessExtensionDiagnostic> {
    switch plainText(value, key: key) {
    case .failure(let diagnostic):
      return .failure(diagnostic)
    case .success(let text):
      let trimmed = HarnessInstructionText.trimUnicodeWhitespace(text)
      guard !trimmed.isEmpty else {
        let label = HarnessExtensionDiagnostic.safeLabel(key)
        return .failure(.error(.emptyValue(key: key), "キー「\(label)」は空にできません。"))
      }
      return .success(trimmed)
    }
  }

  /// 文字列型・禁止文字なしを検証する。
  static func plainText(
    _ value: HarnessJSONValue, key: String
  ) -> Result<String, HarnessExtensionDiagnostic> {
    let label = HarnessExtensionDiagnostic.safeLabel(key)
    guard let text = value.stringValue else {
      return .failure(.error(.typeMismatch(key: key), "キー「\(label)」は文字列である必要があります。"))
    }
    guard !HarnessIdentifier.containsForbiddenScalarCharacter(text) else {
      return .failure(.error(.forbiddenCharacter, "キー「\(label)」に禁止された制御文字が含まれています。"))
    }
    return .success(text)
  }

  /// キーを生 UTF-8 バイト列昇順に並べる（`JSONSerialization` の辞書順に依存しない決定論的な処理順）。
  static func sortedKeys(_ object: [String: HarnessJSONValue]) -> [String] {
    object.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
  }
}
