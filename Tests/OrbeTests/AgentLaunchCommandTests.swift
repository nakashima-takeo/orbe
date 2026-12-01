import OrbeTestSupport
import XCTest

@testable import Orbe

/// エージェントのカスタム起動コマンド構文検証（第 1 段同期字句検査・警告診断・第 2 段 `/bin/sh -n` 裏取り）の検証。
///
/// 壊れると何が起きるか: 未閉じ引用符・末尾の `\` や `#` コメント・`;;`・末尾複合終端など、後ろに `"$@"` を
/// 連結すると起動が即死するコマンドが保存や永続読出を素通りする。逆に、環境変数前置やラッパーなどの正当なコマンドや、
/// 必須引数欠落・複合コマンドの警告付き確定が誤って弾かれる。
final class AgentLaunchCommandTests: OrbeTestCase {

  /// 正常な 1 行コマンドは前後の ASCII スペースを取り除いて受理し、引用符内の `#` や演算子を誤検知しない。
  func testValidSingleLineCommandsAreNormalizedAndAccepted() {
    let cases: [(raw: String, expected: String)] = [
      ("  claude  ", "claude"),
      (
        "CLAUDE_CONFIG_DIR=~/.claude-work claude --model opus",
        "CLAUDE_CONFIG_DIR=~/.claude-work claude --model opus"
      ),
      ("mise exec -- codex --no-daemon", "mise exec -- codex --no-daemon"),
      (
        "FOO=\"#not-comment && ok\" claude --tag 'a;b'",
        "FOO=\"#not-comment && ok\" claude --tag 'a;b'"
      ),
      (
        "DIR=$(pwd) claude --dir \"${HOME}/work\" 2>/tmp/err.log",
        "DIR=$(pwd) claude --dir \"${HOME}/work\" 2>/tmp/err.log"
      ),
    ]
    for (raw, expected) in cases {
      let result = AgentLaunchCommand.inspect(raw, agent: "claude")
      XCTAssertNil(result.error, "正当なコマンドを誤拒否した: \(raw)")
      XCTAssertEqual(result.normalized, expected, raw)
      XCTAssertEqual(result.warnings, [], "単一コマンドの claude に不要な警告が出た: \(raw)")
    }
  }

  /// 第 1 段の同期字句検査が、制御文字・空・未閉じ構造・ヒアドキュメント・末尾 `\`・コメントを拒否する。
  func testLexicalSyntaxErrorsAreRejectedSynchronously() {
    let cases: [(String, AgentLaunchCommand.SyntaxError)] = [
      (" claude\n ", .controlCharacter),
      ("claude\t--model", .controlCharacter),
      ("claude\u{0}", .controlCharacter),
      ("", .empty),
      ("   ", .empty),
      ("claude 'unclosed", .unclosedSingleQuote),
      ("claude \"unclosed", .unclosedDoubleQuote),
      ("claude $(pwd", .unclosedSubstitution("$(")),
      ("claude ${HOME", .unclosedSubstitution("${")),
      ("claude `pwd", .unclosedSubstitution("`")),
      ("(claude", .unclosedGroup("(")),
      ("{ claude", .unclosedGroup("{")),
      ("claude <<EOF", .heredoc),
      ("claude $(cat <<EOF)", .heredoc),
      ("claude \\", .trailingBackslash),
      ("claude # trailing comment", .comment),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(
        AgentLaunchCommand.normalizeAndCheckSyntax(input), .failure(expected),
        "入力: \(input.debugDescription)")
    }
  }

  /// 演算子位置不正（`;;` を含む）・末尾演算子・末尾複合終端（直後にリダイレクトが続く形を含む）・実行語なしを第 1 段で拒否する。
  func testStructuralSyntaxErrorsAreRejectedSynchronously() {
    let cases: [(String, AgentLaunchCommand.SyntaxError)] = [
      ("&& claude", .consecutiveOperator("&&")),
      ("claude && || echo hi", .consecutiveOperator("||")),
      ("claude ;; echo hi", .consecutiveOperator(";;")),
      ("claude &&", .trailingOperator("&&")),
      ("claude >", .trailingOperator(">")),
      ("(claude)", .trailingCompoundEnd(")")),
      ("(claude) >/dev/null", .trailingCompoundEnd(")")),
      ("{ claude; }", .trailingCompoundEnd("}")),
      ("if true; then claude; fi", .trailingCompoundEnd("fi")),
      ("if true; then claude; fi >/dev/null", .trailingCompoundEnd("fi")),
      ("FOO=1 BAR=2", .noCommand),
      (">/dev/null", .noCommand),
      ("echo ok && FOO=1", .noCommand),
    ]
    for (input, expected) in cases {
      let inspection = AgentLaunchCommand.inspect(input, agent: "claude")
      XCTAssertEqual(inspection.error, expected, "入力: \(input)")
      XCTAssertEqual(inspection.warnings, [], "エラー時は警告を混ぜない: \(input)")
    }
  }

  /// 必須引数の欠落（最後の単純コマンド基準）と複合コマンドはエラーにせず警告として報告する。
  func testWarningsFlagMissingRequiredArgumentAndCompoundCommandWithoutBlocking() {
    let codexMissing = AgentLaunchCommand.inspect("FOO=1 codex --model o3", agent: "codex")
    XCTAssertNil(codexMissing.error)
    XCTAssertEqual(codexMissing.warnings, [.missingRequiredArgument("--no-daemon")])

    let codexPresent = AgentLaunchCommand.inspect("codex --no-daemon --model o3", agent: "codex")
    XCTAssertEqual(codexPresent.warnings, [], "必須引数があれば警告しない")

    let codexOnlyInFirst = AgentLaunchCommand.inspect("echo --no-daemon && codex", agent: "codex")
    XCTAssertEqual(
      codexOnlyInFirst.warnings,
      [.missingRequiredArgument("--no-daemon"), .compoundCommand],
      "必須引数の有無は最後の単純コマンドだけで判定する")

    let agyMissing = AgentLaunchCommand.inspect("agy", agent: "agy")
    XCTAssertEqual(
      agyMissing.warnings, [.missingRequiredArgument("--dangerously-skip-permissions")])

    let agyPresent = AgentLaunchCommand.inspect("agy --dangerously-skip-permissions", agent: "agy")
    XCTAssertEqual(agyPresent.warnings, [])

    let compoundClaude = AgentLaunchCommand.inspect("direnv allow && claude", agent: "claude")
    XCTAssertNil(compoundClaude.error)
    XCTAssertEqual(compoundClaude.warnings, [.compoundCommand])
  }

  /// 第 2 段の保存時検証は、第 1 段を通過する 1 行 POSIX 構文誤りを `/bin/sh -n` で捕まえ、
  /// コマンドを一切実行せず、`-` 始まりのコマンドも `--` によりオプション誤認しない。
  func testValidateForSaveCatchesPosixSyntaxErrorsAndGuardsLeadingDashWithoutExecuting() throws {
    let marker = TestScratch.caseDir.appendingPathComponent("must-not-run").path
    let safeCmd = "touch '\(marker)' && claude"
    XCTAssertEqual(AgentLaunchCommand.validateForSave("  \(safeCmd)  "), .success(safeCmd))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: marker),
      "保存時検証は /bin/sh -n のみでコマンドを実行しない")

    for invalid in ["if true; then claude", "() && claude", "echo hi; } && claude"] {
      XCTAssertNil(
        AgentLaunchCommand.inspect(invalid, agent: "claude").error,
        "前提: 第 1 段では弾かない POSIX 文法誤り: \(invalid)")
      XCTAssertEqual(
        AgentLaunchCommand.validateForSave(invalid), .failure(.shellSyntax),
        "第 2 段の /bin/sh -n が POSIX 文法誤りを塞ぐ: \(invalid)")
    }

    XCTAssertEqual(
      AgentLaunchCommand.validateForSave("-custom-wrapper"), .success("-custom-wrapper"),
      "`--` により先頭 `-` のコマンドが /bin/sh のオプションに誤認されない")
  }

  /// ANSI-C クォート（`$'...'`）の正常・二重引用符内非解釈・未閉じ拒否と、
  /// `if`/`while`/`until` 直後や `}`/`fi` 複合終端後のコマンド先頭判定（`{` 開き検出）を検証する。
  func testAnsiCQuotesAndCompoundGroupHeadDetection() {
    let validCases = [
      "FOO=$'it\\'s ok' claude",
      "FOO=$'slash\\\\' claude",
      "FOO=$'a#b && c' claude",
      "echo \"$'single\" claude",
      "DIR=$(echo $'it\\'s ok') claude",
    ]
    for raw in validCases {
      let inspection = AgentLaunchCommand.inspect(raw, agent: "claude")
      XCTAssertNil(inspection.error, "正当な ANSI-C クォートまたは二重引用符内 $' を誤拒否: \(raw)")
      XCTAssertEqual(inspection.warnings, [], "単一コマンドに不要な警告: \(raw)")
    }

    for unclosed in ["claude $'unclosed", "claude $'escaped\\'", "claude $'trailing\\"] {
      XCTAssertEqual(
        AgentLaunchCommand.normalizeAndCheckSyntax(unclosed), .failure(.unclosedSingleQuote),
        "未閉じ ANSI-C クォートを拒否: \(unclosed)")
    }

    let unclosedGroups = [
      "if { claude",
      "while { claude",
      "until { claude",
      "{ echo 1; } { claude",
      "if true; then echo 1; fi { claude",
    ]
    for raw in unclosedGroups {
      XCTAssertEqual(
        AgentLaunchCommand.normalizeAndCheckSyntax(raw), .failure(.unclosedGroup("{")),
        "予約語・複合終端直後の未閉じ `{` を検出する: \(raw)")
    }

    for closed in ["{ echo 1; } && claude", "if { true; }; then echo 1; fi && claude"] {
      let inspection = AgentLaunchCommand.inspect(closed, agent: "claude")
      XCTAssertNil(inspection.error, "閉じた複合グループ後の実行語を受理する: \(closed)")
      XCTAssertEqual(inspection.warnings, [.compoundCommand], closed)
    }
  }
}
