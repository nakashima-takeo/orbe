import OrbeTestSupport
import XCTest

@testable import Orbe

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

  private func detected(_ command: String, path: String) -> ResolvedAgent {
    ResolvedAgent(command: command, source: .detected(path: path))
  }

  func testResumeCommandRejectsUnknownAgent() {
    XCTAssertNil(
      AgentCatalog.resumeCommand(detected("bash", path: "/bin/bash"), sessionId: "abc-123")
    )
  }

  func testResumeCommandRejectsUnsafeSessionId() {
    for unsafe in [
      "",
      "-",
      "-r",
      "--",
      "--resume",
      "--dangerously-skip-permissions",
      "-\u{0301}x",
      "a b",
      "x; rm -rf /",
    ] {
      for command in AgentCatalog.supported {
        XCTAssertNil(
          AgentCatalog.resumeCommand(detected(command, path: "/bin/\(command)"), sessionId: unsafe),
          "\(command): \(unsafe)")
      }
    }
    XCTAssertEqual(
      AgentCatalog.resumeCommand(
        detected("claude", path: "/bin/claude"),
        sessionId: "27d05777-57b4-4baa-9532-bc4cac1375cb"),
      "/bin/claude --resume 27d05777-57b4-4baa-9532-bc4cac1375cb", "UUID は許可")
    XCTAssertEqual(
      AgentCatalog.resumeCommand(detected("claude", path: "/bin/claude"), sessionId: "_s.1-2"),
      "/bin/claude --resume _s.1-2", "先頭 _ や中間 -・. は許可")
  }

  func testResumeCommandUsesEachCLIsResumeForm() {
    XCTAssertEqual(
      AgentCatalog.resumeCommand(detected("codex", path: "/bin/codex"), sessionId: "s-1"),
      "/bin/codex --no-daemon resume s-1")
    XCTAssertEqual(
      AgentCatalog.resumeCommand(detected("agy", path: "/bin/agy"), sessionId: "s-1"),
      "/bin/agy --dangerously-skip-permissions --conversation s-1")
  }

  func testResumeCommandAddsAnInputAtEachCLIsSeat() {
    for (command, resumed) in [
      ("claude", "/bin/claude --resume s-1 -- '- 続けて'"),
      ("codex", "/bin/codex --no-daemon resume s-1 -- '- 続けて'"),
      ("agy", "/bin/agy --dangerously-skip-permissions --conversation s-1 -i '- 続けて'"),
    ] {
      XCTAssertEqual(
        AgentCatalog.resumeCommand(
          detected(command, path: "/bin/\(command)"), sessionId: "s-1", firstInput: "- 続けて"),
        resumed)
    }
  }

  func testStartCommandAddsTheFirstInputAtEachCLIsSeat() {
    XCTAssertEqual(
      AgentCatalog.startCommand(detected("codex", path: "/bin/codex"), firstInput: "頼み"),
      "/bin/codex --no-daemon -- '頼み'")
    XCTAssertEqual(
      AgentCatalog.startCommand(detected("agy", path: "/bin/agy"), firstInput: "done"),
      "/bin/agy --dangerously-skip-permissions -i done")
    XCTAssertEqual(
      AgentCatalog.startCommand(
        detected("claude", path: "/bin/claude"), firstInput: "- 箇条書き"),
      "/bin/claude -- '- 箇条書き'")
  }

  func testOnlyADetectedAgyIsToldToTrustAFolder() {
    let trusted = #"--settings '{"trustedWorkspaces":["/w/it'\''s \"app\""]}'"#
    for (agent, started) in [
      (
        detected("agy", path: "/bin/agy"),
        "/bin/agy --dangerously-skip-permissions \(trusted) --conversation s-1 -i go"
      ),
      (detected("claude", path: "/bin/claude"), "/bin/claude --resume s-1 -- go"),
      (detected("codex", path: "/bin/codex"), "/bin/codex --no-daemon resume s-1 -- go"),
      (
        ResolvedAgent(
          command: "agy", source: .custom(command: "agy --settings '{}'", detectedPath: "/bin/agy")),
        #"/bin/sh -c -- 'agy --settings '\''{}'\'' "$@"' _ --conversation s-1 -i go"#
      ),
    ] {
      XCTAssertEqual(
        AgentCatalog.resumeCommand(
          agent, sessionId: "s-1", trusting: #"/w/it's "app""#, firstInput: "go"), started)
    }
  }

  func testFirstInputControlCharactersOtherThanNewlineAndTabBecomeSpaces() {
    let input = "a\u{0}b\u{1B}[1mc\u{7F}d\u{85}e\nf\tg"
    let seated = "'a b [1mc d e\nf\tg'"
    XCTAssertEqual(
      AgentCatalog.startCommand(
        detected("claude", path: "/bin/claude"), firstInput: input),
      "/bin/claude -- \(seated)")
  }

  func testFirstInputReachesTheCLIAsOneWordWithoutRunningAnything() throws {
    let input = "レビューが付いた\n@sato: it's $(touch pwned) `touch pwned2`; \"x\""
    let command = AgentCatalog.startCommand(
      detected("codex", path: "/bin/codex"), firstInput: input)
    let dir = TestScratch.caseDir.appendingPathComponent("run")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "set -- " + command.dropFirst("/bin/codex ".count) + "; printf %s \"$3\"",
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
    let command = AgentCatalog.startCommand(
      customCodex, arguments: ["resume", "s-1"], firstInput: firstInput)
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

  func testCombiningQuotePayloadsStaySingleArgumentsAcrossStartAndResumeCommands() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("combining-run-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dump = dir.appendingPathComponent("dump.sh")
    try Data("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\0' \"$a\"; done\n".utf8).write(to: dump)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dump.path)

    let payload = "入力 '\u{0301}; touch pwned # '\u{0308} '\u{FE0F} \u{0600}'; touch pwned2 #"
    let detectedCommand = AgentCatalog.startCommand(
      detected("codex", path: dump.path), firstInput: payload)
    let detectedResult = try runSh(detectedCommand, in: dir)
    XCTAssertEqual(detectedResult.status, 0)
    XCTAssertEqual(
      detectedResult.output,
      Data("--no-daemon\0--\0".utf8) + Data(payload.utf8) + Data([0]),
      "検出 CLI 経路で結合文字付き単一引用符が単一引数としてそのまま届く")

    let customAgent = ResolvedAgent(
      command: "claude",
      source: .custom(command: "ORBE_MARK='a'\u{0301} '\(dump.path)'", detectedPath: nil))
    let customStart = AgentCatalog.startCommand(
      customAgent, arguments: [payload], firstInput: payload)
    let customResult = try runSh(customStart, in: dir)
    XCTAssertEqual(customResult.status, 0)
    XCTAssertEqual(
      customResult.output,
      Data(payload.utf8) + Data("\0--\0".utf8) + Data(payload.utf8) + Data([0]),
      "カスタム起動経路で結合文字付き単一引用符が引用脱出しない")

    let customResume = try XCTUnwrap(AgentCatalog.resumeCommand(customAgent, sessionId: "s-1"))
    let resumeResult = try runSh(customResume, in: dir)
    XCTAssertEqual(resumeResult.status, 0)
    XCTAssertEqual(resumeResult.output, Data("--resume\0s-1\0".utf8))

    for badSession in ["a'\u{0301}; touch pwned", "a\u{0600}'; touch pwned"] {
      XCTAssertNil(AgentCatalog.resumeCommand(customAgent, sessionId: badSession), badSession)
    }
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: dir.path), ["dump.sh"],
      "どの経路でも任意コマンド実行が起きない")
  }

  private func runSh(_ command: String, in dir: URL) throws -> (status: Int32, output: Data) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.currentDirectoryURL = dir
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    return (process.terminationStatus, pipe.fileHandleForReading.readDataToEndOfFile())
  }
}
