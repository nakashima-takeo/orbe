import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentLaunchCommandTests: OrbeTestCase {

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
      XCTAssertEqual(AgentLaunchCommand.parseSimpleCommand(input), .failure(expected), input)
      XCTAssertEqual(
        AgentLaunchCommand.normalizeAndCheckSyntax(input), .failure(expected),
        "入力: \(input.debugDescription)")
    }
  }

  func testStructuralSyntaxErrorsAreRejectedSynchronously() {
    let cases: [(String, AgentLaunchCommand.SyntaxError)] = [
      ("&& claude", .consecutiveOperator("&&")),
      ("claude && || echo hi", .consecutiveOperator("||")),
      ("claude ;; echo hi", .consecutiveOperator(";;")),
      ("claude &&", .trailingOperator("&&")),
      ("claude >", .trailingOperator(">")),
      ("PROFILE=<(setup) agy acp", .trailingOperator("<")),
      (">(setup) acp", .trailingOperator(">")),
      ("(claude)", .trailingCompoundEnd(")")),
      ("(claude) >/dev/null", .trailingCompoundEnd(")")),
      ("{ claude; }", .trailingCompoundEnd("}")),
      ("if true; then claude; fi", .trailingCompoundEnd("fi")),
      ("if true; then claude; fi >/dev/null", .trailingCompoundEnd("fi")),
      ("FOO=1 BAR=2", .noCommand),
      ("PROFILE+=A", .noCommand),
      (">/dev/null", .noCommand),
      ("echo ok && FOO=1", .noCommand),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(AgentLaunchCommand.parseSimpleCommand(input), .failure(expected), input)
      let inspection = AgentLaunchCommand.inspect(input, agent: "claude")
      XCTAssertEqual(inspection.error, expected, "入力: \(input)")
      XCTAssertEqual(inspection.warnings, [], "エラー時は警告を混ぜない: \(input)")
    }
  }

  func testSimpleCommandSeparatesLeadingAssignmentsAndPreservesShellWords() throws {
    let raw = #"  KEY='a b' DIR="$HOME"  'bin/tool name' "a&&b" OUT=1  "#
    let command = try XCTUnwrap(AgentLaunchCommand.parseSimpleCommand(raw).get())
    XCTAssertEqual(command.assignments.map(\.raw), ["KEY='a b'", #"DIR="$HOME""#])
    XCTAssertEqual(command.words.map(\.raw), ["'bin/tool name'", #""a&&b""#, "OUT=1"])
    XCTAssertEqual(command.words.map(\.staticValue), ["bin/tool name", "a&&b", "OUT=1"])
  }

  func testSimpleCommandRecognizesUnquotedAppendAssignments() throws {
    let parsed = try XCTUnwrap(
      AgentLaunchCommand.parseSimpleCommand("PROFILE+=A NAME+='B C' 'KEY+=D' acp").get())
    XCTAssertEqual(parsed.assignments.map(\.raw), ["PROFILE+=A", "NAME+='B C'"])
    XCTAssertEqual(parsed.words.map(\.staticValue), ["KEY+=D", "acp"])
  }

  func testSimpleCommandExcludesControlOperatorsRedirectsGroupsAndReservedWords() throws {
    for raw in [
      "cd dir && tool", "tool | filter", "tool 2>/dev/null", "(first) && tool",
      "! tool", "if tool", "for item", "case arg", "in arg", "KEY=value while tool",
    ] {
      XCTAssertEqual(AgentLaunchCommand.parseSimpleCommand(raw), .success(nil), raw)
    }
    let quoted = try AgentLaunchCommand.parseSimpleCommand("'case' arg").get()
    XCTAssertEqual(quoted?.words.first?.staticValue, "case")
  }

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

  func testSpecialParametersConsumeSecondScalarWithoutInvertingQuoteBoundaries() {
    for valid in ["FOO=$$'ok' claude", "claude $${foo", "claude $?'ok'", "claude $0'ok'"] {
      let inspection = AgentLaunchCommand.inspect(valid, agent: "claude")
      XCTAssertNil(inspection.error, valid)
      XCTAssertEqual(inspection.warnings, [], valid)
      XCTAssertEqual(AgentLaunchCommand.validateForSave(valid), .success(valid), valid)
    }

    let compound = AgentLaunchCommand.inspect("claude $$'a\\' && echo hi", agent: "claude")
    XCTAssertNil(compound.error)
    XCTAssertEqual(compound.warnings, [.compoundCommand])
    XCTAssertEqual(
      AgentLaunchCommand.parseSimpleCommand("claude $$'a\\' && echo hi"), .success(nil))

    XCTAssertEqual(
      AgentLaunchCommand.normalizeAndCheckSyntax("claude $$'a\\' # comment"),
      .failure(.comment))
    XCTAssertEqual(
      AgentLaunchCommand.normalizeAndCheckSyntax("claude $$'a\\' && evil'"),
      .failure(.unclosedSingleQuote))
  }
}
