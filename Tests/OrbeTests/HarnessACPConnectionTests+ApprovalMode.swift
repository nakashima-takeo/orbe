import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessACPConnectionTests {
  func testApprovalModeSkipsMatchingResolvesByIdAndChecksSupport() throws {
    let countPath = TestScratch.caseDir.appendingPathComponent("mode-rpc-count.txt").path
    let script = try makeApprovalModeScript(countPath: countPath)

    _ = unlink(countPath)
    let matched = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, arguments: ["match"], preferredApprovalModes: ["auto", "acceptEdits"]
        ),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(matched) }
    XCTAssertEqual(matched.info.initialApprovalMode, .applied(requested: "auto", actual: "auto"))
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: countPath), "現在値一致時は set_config_option を送らない")
    XCTAssertTrue(matched.hasSupportedApprovalMode(in: ["acceptEdits"]))
    XCTAssertFalse(matched.hasSupportedApprovalMode(in: ["bypassPermissions"]))
    XCTAssertTrue(matched.hasSupportedApprovalMode(in: []))

    _ = unlink(countPath)
    let byId = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, arguments: ["id-only"], preferredApprovalModes: ["auto"]),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(byId) }
    XCTAssertEqual(byId.info.initialApprovalMode, .applied(requested: "auto", actual: "auto"))
    XCTAssertEqual(try String(contentsOfFile: countPath, encoding: .utf8), "1")
  }

  func testApprovalModeFallbacksThreeReasonsIncludingMissingModeResponseAndFailsClosed() throws {
    let countPath = TestScratch.caseDir.appendingPathComponent("mode-fb-count.txt").path
    let script = try makeApprovalModeScript(countPath: countPath)

    try verifyApprovalModeFallbackCases(script: script, countPath: countPath)
    try verifyApprovalModeFailClosedAndInvalidResponse(script: script, countPath: countPath)
  }

  func testHandshakeAppliesInitialModelBeforeApprovalModeAndReevaluatesModeOptions() throws {
    let orderLog = TestScratch.caseDir.appendingPathComponent("handshake-order.log").path
    let script = try makeModelDependentApprovalModeScript(orderLogPath: orderLog)

    _ = unlink(orderLog)
    let toHaiku = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, arguments: ["sonnet-initial"],
          initialModel: "haiku", initialModelMode: .required,
          preferredApprovalModes: ["auto", "acceptEdits"]),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(toHaiku) }
    XCTAssertEqual(toHaiku.info.initialModel, .applied(requested: "haiku", actual: "haiku"))
    XCTAssertEqual(
      toHaiku.info.initialApprovalMode,
      .fallback(requested: "auto", actual: "acceptEdits", reason: .notInOptions))
    XCTAssertEqual(
      try String(contentsOfFile: orderLog, encoding: .utf8)
        .split(separator: "\n").map(String.init),
      ["model:haiku", "mode:acceptEdits"],
      "初期モデル切替が承認モード適用より先に送信され、変化後の選択肢で評価される")

    _ = unlink(orderLog)
    let toSonnet = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, arguments: ["haiku-initial"],
          initialModel: "sonnet", initialModelMode: .required,
          preferredApprovalModes: ["auto", "acceptEdits"]),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(toSonnet) }
    XCTAssertEqual(toSonnet.info.initialModel, .applied(requested: "sonnet", actual: "sonnet"))
    XCTAssertEqual(
      toSonnet.info.initialApprovalMode,
      .applied(requested: "auto", actual: "auto"))
    XCTAssertEqual(
      try String(contentsOfFile: orderLog, encoding: .utf8)
        .split(separator: "\n").map(String.init),
      ["model:sonnet", "mode:auto"],
      "モデル切替後に現れた auto 候補をそのまま適用できる")
  }

  private func verifyApprovalModeFallbackCases(script: String, countPath: String) throws {
    func startInfo(_ arg: String, preferred: [String]) throws -> HarnessACPConnectionInfo {
      _ = unlink(countPath)
      let conn = try HarnessTestSupport.awaitResult {
        try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            executable: script, arguments: [arg], preferredApprovalModes: preferred),
          events: HarnessTestSupport.makeEvents()
        )
      }
      defer { HarnessTestSupport.closeConnection(conn) }
      return conn.info
    }

    let notIn = try startInfo("not-in-options", preferred: ["auto", "acceptEdits"])
    XCTAssertEqual(
      notIn.initialApprovalMode,
      .fallback(requested: "auto", actual: "acceptEdits", reason: .notInOptions))

    let rejected = try startInfo("rpc-reject-primary", preferred: ["auto", "acceptEdits"])
    guard
      case .fallback("auto", "acceptEdits", .rejected(let detail)) = rejected.initialApprovalMode
    else {
      return XCTFail(
        "RPC 拒否時は .fallback(.rejected) になる: \(String(describing: rejected.initialApprovalMode))")
    }
    XCTAssertTrue(detail.contains("auto unavailable"))

    let mismatch = try startInfo("silent-clamp", preferred: ["auto", "acceptEdits"])
    XCTAssertEqual(
      mismatch.initialApprovalMode,
      .fallback(requested: "auto", actual: "acceptEdits", reason: .valueMismatch(actual: "default"))
    )

    let missingMode = try startInfo("missing-mode-once", preferred: ["auto", "acceptEdits"])
    XCTAssertEqual(
      missingMode.initialApprovalMode,
      .fallback(requested: "auto", actual: "acceptEdits", reason: .valueMismatch(actual: nil)))
  }

  private func verifyApprovalModeFailClosedAndInvalidResponse(
    script: String, countPath: String
  ) throws {
    func expectStartError(
      _ arg: String, preferred: [String], _ check: (HarnessACPError) -> Void
    ) {
      _ = unlink(countPath)
      do {
        let conn = try HarnessTestSupport.awaitResult {
          try await HarnessACPConnection.start(
            HarnessTestSupport.makeOptions(
              executable: script, arguments: [arg], preferredApprovalModes: preferred),
            events: HarnessTestSupport.makeEvents()
          )
        }
        HarnessTestSupport.closeConnection(conn)
        XCTFail("\(arg) は接続失敗するべき")
      } catch let err as HarnessACPError {
        check(err)
      } catch {
        XCTFail("\(arg) で想定外のエラー: \(error)")
      }
    }

    expectStartError(
      "default-only", preferred: HarnessAgentKind.claude.preferredACPModes(for: .auto)
    ) { err in
      guard case .approvalModeUnavailable = err else {
        return XCTFail("全候補不可は approvalModeUnavailable: \(err)")
      }
    }
    expectStartError("no-mode-option", preferred: ["default"]) { err in
      guard case .approvalModeUnavailable = err else {
        return XCTFail("mode 項目不在は approvalModeUnavailable: \(err)")
      }
    }
    expectStartError("invalid-response", preferred: ["auto", "acceptEdits"]) { err in
      guard case .invalidResponse(method: "session/set_config_option", _) = err else {
        return XCTFail("非配列 configOptions は invalidResponse: \(err)")
      }
    }
    XCTAssertEqual(
      try String(contentsOfFile: countPath, encoding: .utf8), "1",
      "invalidResponse 時は次候補へ進まず 1 回目で中断する")
  }

  private func makeApprovalModeScript(countPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "approval_mode_acp.py",
      body: """
        import json, sys
        mode_arg = sys.argv[1]
        count_path = \(pythonLiteral(countPath))
        calls = 0
        def opt(cur, vals, cat="mode"):
          o = {"id":"mode","name":"Mode","type":"select","currentValue":cur,
               "options":[{"value":v,"name":v} for v in vals]}
          if cat: o["category"] = cat
          return o
        def initial_opts():
          if mode_arg == "match": return [opt("auto", ["default","auto","acceptEdits"])]
          if mode_arg == "id-only": return [opt("default", ["default","auto"], cat=None)]
          if mode_arg == "not-in-options": return [opt("default", ["default","acceptEdits"])]
          if mode_arg == "default-only": return [opt("default", ["default"])]
          if mode_arg == "no-mode-option": return []
          return [opt("default", ["default","auto","acceptEdits"])]
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1",
              "configOptions":initial_opts()}}), flush=True)
          elif m == "session/set_config_option":
            calls += 1
            with open(count_path, "w") as f: f.write(str(calls))
            val = msg["params"]["value"]
            vals = ["default", "auto", "acceptEdits"]
            if mode_arg == "rpc-reject-primary" and val == "auto":
              err = {"code": -32001, "message": "auto unavailable"}
              print(json.dumps({"jsonrpc": "2.0", "id": mid, "error": err}), flush=True)
            elif mode_arg == "silent-clamp" and val == "auto":
              res = {"configOptions": [opt("default", vals)]}
              print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": res}), flush=True)
            elif mode_arg == "missing-mode-once" and val == "auto":
              res = {"configOptions": []}
              print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": res}), flush=True)
            elif mode_arg == "invalid-response":
              res = {"configOptions": "not-an-array"}
              print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": res}), flush=True)
            else:
              cat = None if mode_arg == "id-only" else "mode"
              res = {"configOptions": [opt(val, vals, cat=cat)]}
              print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": res}), flush=True)
        """
    )
  }

  private func makeModelDependentApprovalModeScript(orderLogPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "approval_model_order_acp.py",
      body: """
        import json, sys
        mode_arg = sys.argv[1]
        order_log = \(pythonLiteral(orderLogPath))
        model = "haiku" if mode_arg == "haiku-initial" else "sonnet"
        mode = "default"
        def opts():
          mode_vals = ["default", "auto", "acceptEdits"] if model == "sonnet" else ["default", "acceptEdits"]
          return [
            {"id":"model","name":"Model","category":"model","type":"select","currentValue":model,
             "options":[{"value":"sonnet","name":"Sonnet"},{"value":"haiku","name":"Haiku"}]},
            {"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":mode,
             "options":[{"value":v,"name":v} for v in mode_vals]},
          ]
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1",
              "configOptions":opts()}}), flush=True)
          elif m == "session/set_config_option":
            cid, val = msg["params"]["configId"], msg["params"]["value"]
            with open(order_log, "a") as f: f.write(f"{cid}:{val}\\n")
            if cid == "model":
              model = val
              if model == "haiku" and mode == "auto": mode = "acceptEdits"
            elif cid == "mode":
              mode = val
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"configOptions":opts()}}), flush=True)
        """
    )
  }
}
