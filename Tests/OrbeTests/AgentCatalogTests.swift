import OrbeTestSupport
import XCTest

@testable import Orbe

/// AgentCatalog.resolve（PATH 文字列からの実行ファイル解決・検出の純粋部分）の検証。
/// 走査する PATH をどう得るかは `ShellPATH` の関心で、`ShellPATHTests` が持つ。
final class AgentCatalogTests: OrbeTestCase {
  private var dirA: URL!
  private var dirB: URL!

  override func setUpWithError() throws {
    let base = TestScratch.caseDir
      .appendingPathComponent("AgentCatalogTests-\(UUID().uuidString)")
    dirA = base.appendingPathComponent("a")
    dirB = base.appendingPathComponent("b")
    try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
  }

  private func place(_ name: String, in dir: URL, executable: Bool = true) throws -> String {
    let url = dir.appendingPathComponent(name)
    try Data("#!/bin/sh\n".utf8).write(to: url)
    if executable {
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    return url.path
  }

  func testResolvesInSupportedOrderNotPathOrder() throws {
    let agy = try place("agy", in: dirA)
    let claude = try place("claude", in: dirB)
    let found = AgentCatalog.resolve(in: "\(dirA.path):\(dirB.path)")
    XCTAssertEqual(
      found,
      [
        AgentCLI(command: "claude", path: claude),
        AgentCLI(command: "agy", path: agy),
      ],
      "並びは PATH 順ではなく supported 順（claude > codex > agy）")
  }

  func testFirstPathHitWins() throws {
    let first = try place("claude", in: dirA)
    _ = try place("claude", in: dirB)
    let found = AgentCatalog.resolve(in: "\(dirA.path):\(dirB.path)")
    XCTAssertEqual(found.map(\.path), [first], "同名コマンドは PATH の先勝ち")
  }

  func testNonExecutableIsSkipped() throws {
    _ = try place("codex", in: dirA, executable: false)
    let exec = try place("codex", in: dirB)
    let found = AgentCatalog.resolve(in: "\(dirA.path):\(dirB.path)")
    XCTAssertEqual(found.map(\.path), [exec], "実行権の無いファイルは候補にしない")
  }

  func testEmptyPathEntriesAreIgnored() throws {
    let claude = try place("claude", in: dirA)
    let found = AgentCatalog.resolve(in: "::\(dirA.path):")
    XCTAssertEqual(found.map(\.path), [claude], "PATH 中の空エントリで落ちない")
  }

  // MARK: - resume コマンド構築

  private func detected(_ command: String, path: String) -> ResolvedAgent {
    ResolvedAgent(command: command, source: .detected(path: path))
  }

  func testResumeCommandRejectsUnknownAgent() {
    XCTAssertNil(
      AgentCatalog.resumeCommand(detected("bash", path: "/bin/bash"), sessionId: "abc-123")
    )
  }

  /// sessionId は安全な文字集合（UUID 等）のみ許可し、shell インジェクションを防ぐ。
  func testResumeCommandRejectsUnsafeSessionId() {
    XCTAssertNil(
      AgentCatalog.resumeCommand(detected("claude", path: "/bin/claude"), sessionId: ""),
      "空は不可")
    XCTAssertNil(
      AgentCatalog.resumeCommand(
        detected("claude", path: "/bin/claude"), sessionId: "a b"), "空白は不可")
    XCTAssertNil(
      AgentCatalog.resumeCommand(
        detected("claude", path: "/bin/claude"), sessionId: "x; rm -rf /"), "メタ文字は不可")
    XCTAssertEqual(
      AgentCatalog.resumeCommand(
        detected("claude", path: "/bin/claude"),
        sessionId: "27d05777-57b4-4baa-9532-bc4cac1375cb"),
      "/bin/claude --resume 27d05777-57b4-4baa-9532-bc4cac1375cb", "UUID は許可")
  }

  /// 会話の最初の入力は、その CLI の席に 1 つのシェルの単語として添える（位置引数ならオプションの終わり `--` の後ろ、
  /// agy は `-i` の値）。`-` で始まる入力も、CLI のオプションとしては読まれない。
  func testResumeCommandAddsTheFirstInputAtEachCLIsSeat() {
    XCTAssertEqual(
      AgentCatalog.resumeCommand(
        detected("claude", path: "/bin/claude"), sessionId: "s-1", firstInput: "解けた"),
      "/bin/claude --resume s-1 -- '解けた'")
    XCTAssertEqual(
      AgentCatalog.resumeCommand(
        detected("codex", path: "/bin/codex"), sessionId: "s-1", firstInput: "done"),
      "/bin/codex --no-daemon resume s-1 -- done")
    XCTAssertEqual(
      AgentCatalog.resumeCommand(
        detected("agy", path: "/bin/agy"), sessionId: "s-1", firstInput: "done"),
      "/bin/agy --dangerously-skip-permissions --conversation s-1 -i done")
    XCTAssertEqual(
      AgentCatalog.startCommand(
        detected("claude", path: "/bin/claude"), firstInput: "- 箇条書き"),
      "/bin/claude -- '- 箇条書き'")
  }

  /// codex は新規起動でも、デーモンを使わない引数をコマンド名の直後に置く（再開の形は上のテストが固定する）。
  func testCodexStartsWithoutTheDaemon() {
    XCTAssertEqual(
      AgentCatalog.startCommand(detected("codex", path: "/bin/codex"), firstInput: "頼み"),
      "/bin/codex --no-daemon -- '頼み'")
  }

  /// 席に置けない制御文字（改行・タブ以外の C0・DEL・C1）は空白にして添える。NUL はコマンドの C 文字列をそこで切り、
  /// 起動を壊す。新規起動でも再開でも同じ。
  func testFirstInputControlCharactersOtherThanNewlineAndTabBecomeSpaces() {
    let input = "a\u{0}b\u{1B}[1mc\u{7F}d\u{85}e\nf\tg"
    let seated = "'a b [1mc d e\nf\tg'"
    XCTAssertEqual(
      AgentCatalog.startCommand(
        detected("claude", path: "/bin/claude"), firstInput: input),
      "/bin/claude -- \(seated)")
    XCTAssertEqual(
      AgentCatalog.resumeCommand(
        detected("claude", path: "/bin/claude"), sessionId: "s-1", firstInput: input),
      "/bin/claude --resume s-1 -- \(seated)")
  }

  /// 外の人が書いた文面（確認の出力）を含む入力でも、シェルは 1 語として読み、何も実行しない。
  func testFirstInputReachesTheCLIAsOneWordWithoutRunningAnything() throws {
    let input = "レビューが付いた\n@sato: it's $(touch pwned) `touch pwned2`; \"x\""
    let command = try XCTUnwrap(
      AgentCatalog.resumeCommand(
        detected("codex", path: "/bin/codex"), sessionId: "s-1", firstInput: input))
    let dir = TestScratch.caseDir.appendingPathComponent("run")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "set -- " + command.dropFirst("/bin/codex ".count) + "; printf %s \"$5\"",
    ]
    process.currentDirectoryURL = dir
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()

    XCTAssertEqual(
      String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8), input)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: dir.path), [],
      "入力の中のコマンドは走らない")
  }

  // MARK: - 利用可能集合・カスタム起動コマンド合成

  /// 利用可能集合は PATH 検出と WS 実効カスタム設定の和集合を supported 順で返し、
  /// controlDict は PATH 未検出時 `path: NSNull()`・カスタム時のみ `launchCommand` を載せる。
  func testAvailableAgentsMergesDetectedAndCustomInSupportedOrderWithControlDictContract() {
    var layer = SettingsLayer()
    layer[SettingKeys.agentCommandClaude] = "CLAUDE_CONFIG_DIR=~/.work claude"
    layer[SettingKeys.agentCommandAgy] = "mise exec -- agy --dangerously-skip-permissions"
    let detected = [
      AgentCLI(command: "agy", path: "/opt/bin/agy"),
      AgentCLI(command: "codex", path: "/opt/bin/codex"),
    ]

    let available = AgentCatalog.availableAgents(
      detected: detected, settings: EffectiveSettings(layer))

    XCTAssertEqual(
      available,
      [
        ResolvedAgent(
          command: "claude",
          source: .custom(command: "CLAUDE_CONFIG_DIR=~/.work claude", detectedPath: nil)),
        ResolvedAgent(command: "codex", source: .detected(path: "/opt/bin/codex")),
        ResolvedAgent(
          command: "agy",
          source: .custom(
            command: "mise exec -- agy --dangerously-skip-permissions",
            detectedPath: "/opt/bin/agy")),
      ])

    let claudeDict = available[0].controlDict
    XCTAssertEqual(claudeDict["command"] as? String, "claude")
    XCTAssertTrue(claudeDict["path"] is NSNull, "PATH 未検出カスタムは path: null")
    XCTAssertEqual(claudeDict["launchCommand"] as? String, "CLAUDE_CONFIG_DIR=~/.work claude")

    let codexDict = available[1].controlDict
    XCTAssertEqual(codexDict["path"] as? String, "/opt/bin/codex")
    XCTAssertNil(codexDict["launchCommand"], "未設定時は launchCommand キーを出さない")

    let agyDict = available[2].controlDict
    XCTAssertEqual(agyDict["path"] as? String, "/opt/bin/agy")
    XCTAssertEqual(
      agyDict["launchCommand"] as? String, "mise exec -- agy --dangerously-skip-permissions")
  }

  /// カスタム起動コマンドは必須引数を自動強制せず `/bin/sh -c --` で実行され、環境変数前置・単引用符・
  /// 再開引数・最初の入力（コマンド置換文字入り）が子コマンドへ安全に届く。不正 sessionId は nil。
  func testCustomStartAndResumeRunThroughShPassingEnvAndExtraArgsSafely() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("custom-run")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dump = dir.appendingPathComponent("dump.sh")
    try Data(
      "#!/bin/sh\nprintf 'ENV=%s\\n' \"$ORBE_TEST_ENV\"\nfor a in \"$@\"; do printf '[%s]\\n' \"$a\"; done\n"
        .utf8
    )
    .write(to: dump)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dump.path)

    let customCodex = ResolvedAgent(
      command: "codex",
      source: .custom(
        command: "ORBE_TEST_ENV='it'\"'\"'s ok' '\(dump.path)' --custom", detectedPath: nil))
    XCTAssertNil(
      AgentCatalog.resumeCommand(customCodex, sessionId: "bad;id"),
      "カスタム設定でも不正 sessionId は拒否する")

    let firstInput = "確認: $(touch pwned) `touch pwned2`; 'quote'"
    let command = try XCTUnwrap(
      AgentCatalog.resumeCommand(customCodex, sessionId: "s-1", firstInput: firstInput))
    XCTAssertTrue(command.hasPrefix("/bin/sh -c -- "), "先頭は -- 付き /bin/sh -c: \(command)")

    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = dir
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()

    XCTAssertEqual(process.terminationStatus, 0)
    let output = String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    XCTAssertEqual(
      output,
      "ENV=it's ok\n[--custom]\n[resume]\n[s-1]\n[--]\n[\(firstInput)]\n",
      "必須引数 --no-daemon は自動強制されず、環境変数と追加引数がそのまま子へ届く")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: dir.path), ["dump.sh"],
      "firstInput 内のコマンド置換は実行されない")
  }
}
