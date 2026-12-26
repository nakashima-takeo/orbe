import JavaScriptCore
import XCTest

@testable import Orbe

final class CompletionEngineTests: OrbeTestCase {
  struct EngineHarness {
    let ctx: JSContext
    init?(
      exec: @escaping (String) -> String,
      access: @escaping (String) -> Bool = { _ in true },
      readdir: @escaping (String) -> [(name: String, isDirectory: Bool)] = { _ in [] }
    ) {
      self.init(execWithCwd: { command, _ in exec(command) }, access: access, readdir: readdir)
    }

    init?(
      execWithCwd: @escaping (String, String) -> String,
      access: @escaping (String) -> Bool = { _ in true },
      readdir: @escaping (String) -> [(name: String, isDirectory: Bool)] = { _ in [] },
      home: String = "/tmp"
    ) {
      let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      let bundle = root.appendingPathComponent("app/completion-engine.js")
      guard let source = try? String(contentsOf: bundle, encoding: .utf8), let ctx = JSContext()
      else { return nil }
      ctx.exceptionHandler = { _, exc in XCTFail("JS exception: \(exc?.toString() ?? "?")") }
      let execBlock: @convention(block) (String, String) -> String = { command, cwd in
        execWithCwd(command, cwd)
      }
      ctx.setObject(execBlock, forKeyedSubscript: "__orbe_exec" as NSString)
      let accessBlock: @convention(block) (String) -> Bool = { access($0) }
      ctx.setObject(accessBlock, forKeyedSubscript: "__orbe_access" as NSString)
      let readdirBlock: @convention(block) (String) -> [[String: Any]] = { dir in
        readdir(dir).map { ["name": $0.name, "isDirectory": $0.isDirectory] }
      }
      ctx.setObject(readdirBlock, forKeyedSubscript: "__orbe_readdir" as NSString)
      ctx.setObject(home, forKeyedSubscript: "__orbe_home" as NSString)
      ctx.evaluateScript(source)
      self.ctx = ctx
    }

    func complete(_ buffer: String, cwd: String = "/tmp") -> [String: Any] {
      ctx.setObject(buffer, forKeyedSubscript: "__orbe_buffer" as NSString)
      ctx.setObject(cwd, forKeyedSubscript: "__orbe_cwd" as NSString)
      ctx.evaluateScript("__orbe_run()")
      guard let v = ctx.objectForKeyedSubscript("__orbe_result"), !v.isNull,
        let data = v.toString()?.data(using: .utf8),
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return [:] }
      return obj
    }

    func completeResult(_ buffer: String, cwd: String = "/tmp") -> CompletionResult {
      ctx.setObject(buffer, forKeyedSubscript: "__orbe_buffer" as NSString)
      ctx.setObject(cwd, forKeyedSubscript: "__orbe_cwd" as NSString)
      ctx.evaluateScript("__orbe_run()")
      guard let v = ctx.objectForKeyedSubscript("__orbe_result"), !v.isNull,
        let json = v.toString()
      else { return .empty }
      return CompletionEngine.decodeResult(from: json)
    }
  }

  func names(_ result: [String: Any]) -> [String] {
    (result["suggestions"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
  }

  func type(_ result: [String: Any], name: String) -> String? {
    (result["suggestions"] as? [[String: Any]])?
      .first { $0["name"] as? String == name }?["type"] as? String
  }

  func testEnginePrefixCommandCandidates() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" }, "app/completion-engine.js が読めること")
    let result = h.complete("gi")
    XCTAssertTrue(names(result).contains("git"), "第1トークン補完が engine 由来で出る")
    XCTAssertEqual(result["replaceLength"] as? Int, 2, "現在トークン 'gi' の文字数を返す")
  }

  func testEngineSubcommandCandidates() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    XCTAssertTrue(names(h.complete("git ")).contains("commit"), "withfig git spec 由来のサブコマンド")
    let ch = names(h.complete("git ch"))
    XCTAssertTrue(ch.contains("checkout"), "プレフィックス絞り込み")
    XCTAssertFalse(ch.contains("commit"), "プレフィックス不一致は除外")
  }

  func testEngineTagsSubcommandAndOptionType() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    XCTAssertEqual(
      type(h.complete("git "), name: "commit"), "subcommand", "subcommand 起源に type が付く")
    XCTAssertEqual(
      type(h.complete("git commit --v"), name: "--verbose"), "option", "option 起源に type が付く")
  }

  func testEngineDynamicCandidateLearningSharedAcrossSubcommands() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "* main\n  feature-x\n" })

    let switchResult = h.complete("git switch ")
    XCTAssertTrue(names(switchResult).contains("feature-x"), "generator 由来のブランチ候補が出る")
    let branchType = type(switchResult, name: "feature-x")
    XCTAssertNil(branchType, "generator 出力のブランチ候補は type 無し（動的候補）")
    let store = try XCTUnwrap(
      CompletionLearning.record(
        scopes: CompletionLearning.scopes(commandPath: ["git", "switch"]),
        candidate: "feature-x", type: branchType, now: 1000, into: .empty),
      "動的候補の record が発火する（v1 の type 門番を撤廃）")

    let rebaseResult = h.complete("git rebase ")
    let choices = (rebaseResult["suggestions"] as? [[String: Any]])?.compactMap { s in
      (s["name"] as? String).map {
        CompletionChoice(
          value: $0, description: "", insertValue: s["insertValue"] as? String,
          type: s["type"] as? String)
      }
    }
    let rebaseChoices = try XCTUnwrap(choices)
    XCTAssertTrue(rebaseChoices.contains { $0.value == "feature-x" }, "rebase でも同ブランチ候補が出る")
    XCTAssertNotEqual(rebaseChoices.first?.value, "feature-x", "engine 元順では先頭でない（追い越しの前提）")
    let ranked = CompletionLearning.rank(
      rebaseChoices, query: "",
      scopes: CompletionLearning.scopes(commandPath: ["git", "rebase"]),
      store: store, now: 1000)
    XCTAssertEqual(ranked.first?.value, "feature-x", "学習したブランチがサブコマンドを跨いで先頭に上がる")
  }

  func testEveryCuratedCommandListedInTheReadmeProducesCandidates() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let readme = try String(
      contentsOf: root.appendingPathComponent("vendor/completion-engine/README.md"),
      encoding: .utf8)
    let commands = try XCTUnwrap(curatedCommands(inReadme: readme), "README に curated 一覧の節がある")
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "dir/\nfile.txt\n" },
        readdir: { _ in
          [(name: "dir", isDirectory: true), (name: "file.txt", isDirectory: false)]
        }))
    func producesCandidates(_ command: String) -> Bool {
      !names(h.complete("\(command) -")).isEmpty || !names(h.complete("\(command) ")).isEmpty
    }
    XCTAssertFalse(producesCandidates("frobnicate"), "前提: 同梱していないコマンドでは候補が出ない")

    for command in commands {
      XCTAssertTrue(producesCandidates(command), "README の一覧にある \(command) が同梱されていない")
    }
  }

  private func curatedCommands(inReadme readme: String) -> [String]? {
    let lines = readme.components(separatedBy: "\n")
    guard let heading = lines.firstIndex(where: { $0.hasPrefix("## curated spec") }) else {
      return nil
    }
    let body = lines[(heading + 1)...].drop { $0.isEmpty }.prefix { !$0.isEmpty }
    let commands = body.joined(separator: " ").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
    return commands.isEmpty ? nil : commands
  }

  func testEngineNeverPutsPathTokensOnAShellCommandLine() throws {
    let payload = "$(id)"
    var seenCommands: [String] = []
    var seenAccess: [String] = []
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { command in
          seenCommands.append(command)
          return ""
        },
        access: { path in
          seenAccess.append(path)
          return true
        },
        readdir: { _ in [(name: "note.txt", isDirectory: false)] }))

    _ = h.complete("ls \(payload)/")

    XCTAssertTrue(
      seenAccess.contains { $0.contains(payload) },
      "到達確認は native access に渡る（この経路自体は残る）")
    XCTAssertFalse(
      seenCommands.contains { $0.contains(payload) },
      "パストークンがシェルのコマンド行へ載らない")
  }

  func testEngineQuotesGeneratorArgumentsAsSingleWords() throws {
    let payload = "x$(id)y"
    var seenCommands: [String] = []
    let h = try XCTUnwrap(
      EngineHarness { command in
        seenCommands.append(command)
        return ""
      })

    _ = h.complete("docker pull \(payload)")

    let carrying = seenCommands.filter { $0.contains(payload) }
    XCTAssertFalse(
      carrying.isEmpty,
      "打鍵内容が generator の引数として実際にコマンド行へ載ること（この前提が崩れるとテストが空回りする）")
    for command in carrying {
      XCTAssertTrue(
        command.contains("'\(payload)'"),
        "打鍵内容は単一引用で 1 語に閉じられる（引用の外に出るとコマンド区切りになる）: \(command)")
    }
  }

  func testEngineEscapesShellMetacharactersInInsertedPaths() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in [(name: "$(id).txt", isDirectory: false)] }))

    let result = h.complete("source ./")
    let inserted = (result["suggestions"] as? [[String: Any]] ?? [])
      .compactMap { $0["insertValue"] as? String }
      .filter { $0.contains("id") }

    XCTAssertFalse(inserted.isEmpty, "候補が出ること（前提）")
    for value in inserted {
      XCTAssertFalse(
        value.contains("$(") && !value.contains("\\$"),
        "挿入値の `$` がエスケープされずに残らない: \(value)")
    }
  }

  func testEngineExactMatchRanksFirst() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "orbe__asdf/\norbe/\n" })
    let ordered = names(h.complete("cd orbe"))
    let exact = try XCTUnwrap(ordered.firstIndex(of: "orbe"), "完全一致候補が出る")
    let suffixed = try XCTUnwrap(ordered.firstIndex(of: "orbe__asdf"), "接尾辞付き候補が出る")
    XCTAssertLessThan(exact, suffixed, "完全一致 orbe が接尾辞付き orbe__asdf より前")
  }

  func testEngineShorterNameRanksFirstAtSameQuality() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "abcdef/\nabc/\n" })
    let ordered = names(h.complete("cd ab"))
    let short = try XCTUnwrap(ordered.firstIndex(of: "abc"), "短い候補が出る")
    let long = try XCTUnwrap(ordered.firstIndex(of: "abcdef"), "長い候補が出る")
    XCTAssertLessThan(short, long, "同一致品質では短い名前 abc が先")
  }

  func testEngineEmptyQueryPreservesEnumerationOrder() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    let ordered = names(h.complete("cargo "))
    let bench = try XCTUnwrap(ordered.firstIndex(of: "bench"), "bench 候補が出る")
    let doc = try XCTUnwrap(ordered.firstIndex(of: "doc"), "doc 候補が出る")
    XCTAssertLessThan(bench, doc, "空 query は spec 定義順を保持（bench が doc より前・名前長で並べ替えない）")
  }

  func testEngineUnknownCommandEmpty() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    let result = h.complete("frobnicate ")
    XCTAssertTrue(names(result).isEmpty, "未収録コマンドは候補ゼロ")
    XCTAssertEqual(result["query"] as? String, "", "何も確定していないので照合トークンは既定値")
    XCTAssertEqual(result["commandPath"] as? [String], [], "同じく確定コマンド列も既定値")
  }

  func testEngineEmptyBufferNoCandidates() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    let result = h.complete("")
    XCTAssertTrue(names(result).isEmpty, "空 buffer では候補を出さない")
    XCTAssertEqual(result["query"] as? String, "", "何も確定していないので照合トークンは既定値")
    XCTAssertEqual(result["commandPath"] as? [String], [], "同じく確定コマンド列も既定値")
  }

  func testEngineBundleAbsentDegradesGracefully() {
    XCTAssertNil(CompletionEngine.bundlePath, "同梱物の探索根に completion-engine.js が無い")
    let exp = expectation(description: "suggestions returns")
    CompletionEngine.shared.suggestions(buffer: "git ", cursor: 4, cwd: "/tmp") { result in
      XCTAssertTrue(result.choices.isEmpty)
      XCTAssertEqual(result.query, "", "解析していないので照合トークンは既定値")
      XCTAssertEqual(result.commandPath, [], "同じく確定コマンド列も既定値")
      exp.fulfill()
    }
    wait(for: [exp], timeout: 2)
  }
}
