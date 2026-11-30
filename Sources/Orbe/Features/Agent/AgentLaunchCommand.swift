import Foundation

/// 対話エージェントのカスタム起動コマンド文字列の既定導出・構文検証・診断。
///
/// 検証は 2 段に分ける:
/// 1. 同期字句検査（`inspect` / `normalizeAndCheckSyntax`）— 打鍵ごとのライブ診断と永続読出で使う
///    （外部プロセスを起こさない）。
/// 2. 保存時最終裏取り（`validateForSave`）— 第 1 段を通過した値に対して `/bin/sh -n -c -- '<cmd> "$@"'` を
///    実行し、1 行制御構文など POSIX sh の文法エラーを保存前に塞ぐ（パレット確定・`config_set` 専用）。
enum AgentLaunchCommand {
  /// 保存・確定を拒否する構文エラー。
  enum SyntaxError: Error, Equatable {
    case controlCharacter
    case empty
    case unclosedSingleQuote
    case unclosedDoubleQuote
    case unclosedSubstitution(String)
    case unclosedGroup(String)
    case heredoc
    case trailingBackslash
    case comment
    case consecutiveOperator(String)
    case trailingOperator(String)
    case trailingCompoundEnd(String)
    case noCommand
    case shellSyntax
  }

  /// 保存・確定は許可するが設定パレットに警告バナーを出す注意。
  enum Warning: Equatable {
    case missingRequiredArgument(String)
    case compoundCommand
  }

  /// 同期字句検査の結果。
  struct Inspection: Equatable {
    let normalized: String
    let error: SyntaxError?
    let warnings: [Warning]
  }

  /// エージェントの既定起動コマンド文字列（`AgentCatalog.profile` が SSOT）。
  static func defaultCommand(for command: String) -> String {
    guard let profile = AgentCatalog.profile(command) else { return command }
    return ([command] + profile.requiredArguments).joined(separator: " ")
  }

  /// プレビュー用の再開引数チップ文字列（例: `--resume <id>`）。
  static func resumeArgsHint(for command: String) -> String? {
    guard let profile = AgentCatalog.profile(command) else { return nil }
    return "\(profile.resumeFlag) <id>"
  }

  /// 前後の ASCII スペース（`0x20`）のみを取り除く。
  static func trimASCIISpaces(_ raw: String) -> String {
    let scalars = raw.unicodeScalars
    guard let start = scalars.firstIndex(where: { $0 != " " }),
      let end = scalars.lastIndex(where: { $0 != " " })
    else { return "" }
    return String(scalars[start...end])
  }

  /// 文字列に制御文字（C0・DEL・C1）が含まれるか。
  static func containsControlCharacter(_ raw: String) -> Bool {
    raw.unicodeScalars.contains { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }
  }

  /// 同期字句検査＋警告診断（打鍵ごとのライブ診断で使う）。
  static func inspect(_ raw: String, agent: String) -> Inspection {
    if containsControlCharacter(raw) {
      return Inspection(normalized: raw, error: .controlCharacter, warnings: [])
    }
    let normalized = trimASCIISpaces(raw)
    if normalized.isEmpty {
      return Inspection(normalized: "", error: .empty, warnings: [])
    }
    var lexer = Lexer(normalized)
    switch lexer.tokenize() {
    case .failure(let error):
      return Inspection(normalized: normalized, error: error, warnings: [])
    case .success(let tokens):
      if let error = validateTokens(tokens) {
        return Inspection(normalized: normalized, error: error, warnings: [])
      }
      let warnings = collectWarnings(tokens: tokens, agent: agent)
      return Inspection(normalized: normalized, error: nil, warnings: warnings)
    }
  }

  /// 同期の正規化＋第 1 段構文検査（永続読出 `SettingDomain.decodeValue` が使う）。
  static func normalizeAndCheckSyntax(_ raw: String) -> Result<String, SyntaxError> {
    let result = inspect(raw, agent: "")
    if let error = result.error { return .failure(error) }
    return .success(result.normalized)
  }

  /// 保存時の 2 段構文検証（パレット確定・`config_set` 専用）。
  /// 第 1 段の同期検査を通過した値にだけ `/bin/sh -n -c -- '<cmd> "$@"'` で POSIX sh 構文を最終裏取りする。
  static func validateForSave(_ raw: String) -> Result<String, SyntaxError> {
    switch normalizeAndCheckSyntax(raw) {
    case .failure(let error):
      return .failure(error)
    case .success(let normalized):
      return checkShellSyntax(normalized) ? .success(normalized) : .failure(.shellSyntax)
    }
  }

  /// `/bin/sh -n -c -- '<cmd> "$@"'` による実行なしの POSIX sh 構文検査。
  /// `--` を挟み、`-` で始まるコマンド文字列が `/bin/sh` のオプションとして誤認されるのを防ぐ。
  static func checkShellSyntax(_ normalized: String, timeout: TimeInterval = 2.0) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-n", "-c", "--", normalized + " \"$@\""]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in done.signal() }
    do {
      try process.run()
    } catch {
      return false
    }
    if done.wait(timeout: .now() + timeout) == .timedOut {
      process.terminate()
      return false
    }
    return process.terminationStatus == 0
  }
}

// MARK: - トークン構造検証・警告収集

private extension AgentLaunchCommand {
  static let compoundEndReservedWords: Set<String> = ["}", "fi", "done", "esac"]
  static let commandPrefixWords: Set<String> = [
    "!", "if", "while", "until", "then", "do", "else", "elif", "{",
  ]

  struct GroupScanState {
    var parenDepth = 0
    var braceDepth = 0
    var atCommandStart = true

    mutating func consumeWord(_ w: WordToken, afterRedirect: Bool) {
      guard !afterRedirect else { return }
      if atCommandStart, w.isPlain, w.raw == "{" {
        braceDepth += 1
      } else if atCommandStart, w.isPlain, w.raw == "}", braceDepth > 0 {
        braceDepth -= 1
        atCommandStart = true
      } else if atCommandStart, w.isPlain,
        commandPrefixWords.contains(w.raw) || compoundEndReservedWords.contains(w.raw)
      {
        atCommandStart = true
      } else if atCommandStart, w.isAssignment {
        atCommandStart = true
      } else {
        atCommandStart = false
      }
    }
  }

  /// トークン列の構造検証（演算子位置・グループ対応・末尾複合終端・実行語有無）。
  static func validateTokens(_ tokens: [Token]) -> SyntaxError? {
    guard !tokens.isEmpty else { return .empty }
    if let opError = validateOperatorsAndGroups(tokens) { return opError }
    let trimmed = trimmingTrailingRedirects(tokens)
    if case .rparen = trimmed.last { return .trailingCompoundEnd(")") }
    return validateLastSimpleCommand(tokens)
  }

  /// 末尾に連なるリダイレクト（`.redirectOp` + 対象 `.word`）を除いたトークン列を返す。
  static func trimmingTrailingRedirects(_ tokens: [Token]) -> ArraySlice<Token> {
    var end = tokens.count
    while end >= 2, case .word = tokens[end - 1], case .redirectOp = tokens[end - 2] {
      end -= 2
    }
    return tokens[..<end]
  }

  static func validateOperatorsAndGroups(_ tokens: [Token]) -> SyntaxError? {
    var state = GroupScanState()
    for i in tokens.indices {
      let prev = i > 0 ? tokens[i - 1] : nil
      if let error = stepOperatorOrGroup(tokens, at: i, prev: prev, state: &state) {
        return error
      }
    }
    if state.parenDepth > 0 { return .unclosedGroup("(") }
    if state.braceDepth > 0 { return .unclosedGroup("{") }
    return nil
  }

  static func stepOperatorOrGroup(
    _ tokens: [Token], at index: Int, prev: Token?, state: inout GroupScanState
  ) -> SyntaxError? {
    switch tokens[index] {
    case .controlOp(let op):
      if let error = validateControlOperator(op, at: index, count: tokens.count, prev: prev) {
        return error
      }
      state.atCommandStart = true
    case .redirectOp(let op):
      guard index + 1 < tokens.count, case .word = tokens[index + 1] else {
        return .trailingOperator(op)
      }
    case .lparen:
      state.parenDepth += 1
      state.atCommandStart = true
    case .rparen:
      state.parenDepth -= 1
      if state.parenDepth < 0 { return .shellSyntax }
      state.atCommandStart = true
    case .word(let w):
      let afterRedirect: Bool
      if case .redirectOp = prev { afterRedirect = true } else { afterRedirect = false }
      state.consumeWord(w, afterRedirect: afterRedirect)
    }
    return nil
  }

  static func validateControlOperator(
    _ op: String, at index: Int, count: Int, prev: Token?
  ) -> SyntaxError? {
    if op == ";;" { return .consecutiveOperator(op) }
    if index == 0 { return .consecutiveOperator(op) }
    if case .controlOp = prev { return .consecutiveOperator(op) }
    if case .lparen = prev { return .consecutiveOperator(op) }
    if index == count - 1 { return .trailingOperator(op) }
    return nil
  }

  static func validateLastSimpleCommand(_ tokens: [Token]) -> SyntaxError? {
    let words = lastSimpleCommandWords(from: tokens)
    if let first = words.first, first.isPlain, compoundEndReservedWords.contains(first.raw) {
      return .trailingCompoundEnd(first.raw)
    }
    if words.isEmpty { return .noCommand }
    return nil
  }

  /// 最後の単純コマンド（最後の制御演算子・`(`・`)` より後）から、前置予約語・環境変数代入・リダイレクトを除いた
  /// 実行語と引数のトークン列を取り出す。
  static func lastSimpleCommandWords(from tokens: [Token]) -> [WordToken] {
    var start = 0
    for i in tokens.indices {
      switch tokens[i] {
      case .controlOp, .lparen, .rparen: start = i + 1
      case .word, .redirectOp: break
      }
    }
    var result: [WordToken] = []
    var i = start
    var seenCommandWord = false
    while i < tokens.count {
      switch tokens[i] {
      case .redirectOp:
        i += 2  // 演算子と対象語を読み飛ばす
        continue
      case .word(let w):
        if !seenCommandWord {
          if w.isPlain, commandPrefixWords.contains(w.raw) {
            i += 1
            continue
          }
          if w.isAssignment {
            i += 1
            continue
          }
          seenCommandWord = true
        }
        result.append(w)
      case .controlOp, .lparen, .rparen:
        break
      }
      i += 1
    }
    return result
  }

  static func collectWarnings(tokens: [Token], agent: String) -> [Warning] {
    var warnings: [Warning] = []
    let commandWords = lastSimpleCommandWords(from: tokens)
    if let profile = AgentCatalog.profile(agent) {
      for required in profile.requiredArguments
      where !commandWords.contains(where: { $0.staticValue == required }) {
        warnings.append(.missingRequiredArgument(required))
      }
    }
    if tokens.contains(where: { if case .controlOp = $0 { true } else { false } }) {
      warnings.append(.compoundCommand)
    }
    return warnings
  }
}
