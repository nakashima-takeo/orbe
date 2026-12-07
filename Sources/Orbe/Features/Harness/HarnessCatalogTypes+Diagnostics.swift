import Foundation

/// スキル名・役割名・モデル名の字句規約。
enum HarnessCatalogIdentifier {
  static let maxNameBytes = 64
  static let maxModelScalars = 256
  static let reservedSkillNames: Set<String> = ["model"]

  static func isValidRoleName(_ name: String) -> Bool {
    let bytes = Array(name.utf8)
    guard !bytes.isEmpty, bytes.count <= maxNameBytes else { return false }
    guard isASCIIAlphaLowerOrDigit(bytes[0]) else { return false }
    return bytes.dropFirst().allSatisfy {
      isASCIIAlphaLowerOrDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
    }
  }

  static func isValidSkillName(_ name: String) -> Bool {
    isValidRoleName(name) && !reservedSkillNames.contains(name)
  }

  static func isReservedSkillName(_ name: String) -> Bool {
    reservedSkillNames.contains(name)
  }

  static func isValidModelName(_ model: String) -> Bool {
    let scalars = model.unicodeScalars
    guard !scalars.isEmpty, scalars.count <= maxModelScalars else { return false }
    guard model.trimmingCharacters(in: .whitespacesAndNewlines) == model else { return false }
    return !scalars.contains(where: isForbiddenModelScalar)
  }

  /// 復号済み frontmatter スカラー値の禁止文字検査（NUL・DEL・`\t`/`\n` 以外の制御文字・Bidi・行/段落区切り）。
  static func containsForbiddenScalarCharacter(_ text: String) -> Bool {
    containsForbiddenScalarCharacter(text[...].unicodeScalars)
  }

  /// スカラー列に対する禁止文字検査（NUL・DEL・`\t`/`\n` 以外の制御文字・Bidi・行/段落区切り）。
  static func containsForbiddenScalarCharacter(_ scalars: Substring.UnicodeScalarView) -> Bool {
    scalars.contains { scalar in
      if scalar.value == 0 || scalar.value == 0x7F { return true }
      let props = scalar.properties
      if props.isBidiControl { return true }
      switch props.generalCategory {
      case .control:
        return scalar != "\t" && scalar != "\n"
      case .lineSeparator, .paragraphSeparator:
        return true
      default:
        return false
      }
    }
  }

  private static func isForbiddenModelScalar(_ scalar: UnicodeScalar) -> Bool {
    if scalar.value == 0 || scalar.value == 0x7F { return true }
    let props = scalar.properties
    if props.isBidiControl { return true }
    switch props.generalCategory {
    case .control, .lineSeparator, .paragraphSeparator:
      return true
    default:
      return false
    }
  }

  private static func isASCIIAlphaLowerOrDigit(_ byte: UInt8) -> Bool {
    (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
      || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
  }
}

enum HarnessDiagnosticSeverity: String, Equatable, Sendable {
  case error
  case warning
}

enum HarnessCatalogDiagnosticCode: Equatable, Sendable {
  case notADirectory
  case notARegularFile
  case unsupportedFileType
  case symlinkRejected
  case symlinkEscape
  case symlinkLoop
  case symlinkTargetInvalid
  case brokenSymlink
  case missingSkillFile
  case fileTooLarge
  case skillTooLarge
  case skillTooManyEntries
  case skillDepthExceeded
  case entryLimitExceeded
  case layerSizeLimitExceeded
  case invalidEntryName
  case permissionDenied
  case unreadable
  case invalidUTF8
  case bomNotAllowed
  case missingFrontmatter
  case unterminatedFrontmatter
  case frontmatterTooLarge
  case invalidLineEnding
  case invalidSyntax
  case tabIndentation
  case invalidIndentation
  case unsupportedSyntax
  case invalidEscape
  case forbiddenCharacter
  case duplicateKey(String)
  case unknownKey(String)
  case missingRequiredKey(String)
  case typeMismatch(key: String)
  case emptyValue(key: String)
  case tooManyFrontmatterKeys
  case diagnosticLimitExceeded
  case tooManySequenceItems(key: String)
  case invalidSkillName(String)
  case reservedSkillName(String)
  case invalidRoleName(String)
  case skillNameMismatch(expected: String, actual: String)
  case duplicateReference(key: String, name: String)
  case unknownSkillReference(String)
  case unknownRoleReference(String)
  case roleCycle([String])
  case potentialRoleCycle([String])
}

struct HarnessCatalogDiagnostic: Equatable, Sendable {
  let severity: HarnessDiagnosticSeverity
  let code: HarnessCatalogDiagnosticCode
  let message: String
  let line: Int?

  init(
    severity: HarnessDiagnosticSeverity,
    code: HarnessCatalogDiagnosticCode,
    message: String,
    line: Int? = nil
  ) {
    self.severity = severity
    self.code = code
    self.message = message
    self.line = line
  }

  static func error(
    _ code: HarnessCatalogDiagnosticCode, _ message: String, line: Int? = nil
  ) -> HarnessCatalogDiagnostic {
    HarnessCatalogDiagnostic(severity: .error, code: code, message: message, line: line)
  }

  static func warning(
    _ code: HarnessCatalogDiagnosticCode, _ message: String, line: Int? = nil
  ) -> HarnessCatalogDiagnostic {
    HarnessCatalogDiagnostic(severity: .warning, code: code, message: message, line: line)
  }

  /// 上限（64 件）まで診断を追加する。65 件目到達時は末尾を `.error(.diagnosticLimitExceeded)` へ
  /// 差し替えて `false` を返す。
  @discardableResult
  static func appendBounded(
    _ diagnostic: HarnessCatalogDiagnostic,
    into list: inout [HarnessCatalogDiagnostic]
  ) -> Bool {
    let limit = HarnessFileConfinement.Limits.maxEntryDiagnostics
    if list.count < limit {
      list.append(diagnostic)
      return true
    }
    if list[limit - 1].code != .diagnosticLimitExceeded {
      list[limit - 1] = .error(
        .diagnosticLimitExceeded,
        "診断件数が上限（64 件）を超えたため、以降の診断を省略しました。")
    }
    return false
  }

  static func safeLabel(_ raw: String) -> String {
    let cleaned = HarnessTextSanitizer.sanitizeTitle(raw, limit: 120)
    return cleaned.isEmpty ? "（空）" : cleaned
  }

  static func fromConfinement(_ failure: HarnessFileConfinement.Failure) -> HarnessCatalogDiagnostic
  {
    switch failure {
    case .notFound:
      .error(.unreadable, "対象のファイルまたはディレクトリが見つかりません。")
    case .notADirectory:
      .error(.notADirectory, "ディレクトリではありません。")
    case .notARegularFile:
      .error(.notARegularFile, "通常ファイルではありません。")
    case .unsupportedFileType:
      .error(.unsupportedFileType, "未対応のファイル種別です。")
    case .symlinkRejected:
      .error(.symlinkRejected, "リポジトリ層ではこの位置のシンボリックリンクを許可していません。")
    case .symlinkEscape:
      .error(.symlinkEscape, "許可境界外を指すシンボリックリンクです。")
    case .symlinkLoop:
      .error(.symlinkLoop, "シンボリックリンクが循環しているか展開上限を超えています。")
    case .symlinkTargetInvalid:
      .error(.symlinkTargetInvalid, "シンボリックリンクの参照先が不正です。")
    case .brokenSymlink:
      .error(.brokenSymlink, "参照先が存在しないシンボリックリンクです。")
    case .missingSkillFile:
      .error(.missingSkillFile, "SKILL.md が見つかりません。")
    case .fileTooLarge:
      .error(.fileTooLarge, "ファイルサイズが上限（1 MiB）を超えています。")
    case .skillTooLarge:
      .error(.skillTooLarge, "スキルディレクトリの合計サイズが上限（16 MiB）を超えています。")
    case .skillTooManyEntries:
      .error(.skillTooManyEntries, "スキルディレクトリ内のエントリ数が上限（1,024 件）を超えています。")
    case .skillDepthExceeded:
      .error(.skillDepthExceeded, "スキルディレクトリの階層が上限（32 段）を超えています。")
    case .invalidUTF8Path:
      .error(.invalidEntryName, "UTF-8 として解釈できないファイル名またはリンク先が含まれています。")
    case .permissionDenied:
      .error(.permissionDenied, "読み取り権限がありません。")
    case .unreadable:
      .error(.unreadable, "ファイルまたはディレクトリを読み取れません。")
    }
  }
}

enum HarnessCatalogLayerKind: String, Equatable, Sendable {
  case root
  case skills
  case roles
}

struct HarnessCatalogLayerDiagnostic: Equatable, Sendable {
  let source: HarnessRoleSource
  let kind: HarnessCatalogLayerKind
  let path: String
  let diagnostic: HarnessCatalogDiagnostic
}
