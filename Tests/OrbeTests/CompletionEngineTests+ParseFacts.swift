import JavaScriptCore
import XCTest

@testable import Orbe

extension CompletionEngineTests {
  func testEngineQueryIsNormalizedTokenDistinctFromReplaceLength() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in
          [(name: "main.swift", isDirectory: false), (name: "main.swift.orig", isDirectory: false)]
        }))
    let result = h.complete("cat sub/mai")
    XCTAssertEqual(names(result), ["main.swift", "main.swift.orig"], "候補名は basename 化されている")
    XCTAssertEqual(result["query"] as? String, "mai", "照合に使ったトークンは basename 部分")
    XCTAssertEqual(result["replaceLength"] as? Int, 7, "置換範囲はトークン全域")
  }

  func testEngineQueryEmptyForCompletePathToken() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in [(name: "main.swift", isDirectory: false)] }))
    let result = h.complete("cat sub/")
    XCTAssertEqual(result["query"] as? String, "", "打ち切ったパスの照合トークンは空")
    XCTAssertEqual(result["replaceLength"] as? Int, 4, "置換範囲はトークン全域のまま")
  }

  func testEngineQueryIsTypedTokenAtSubcommandPositions() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    XCTAssertEqual(h.complete("git commit --am")["query"] as? String, "--am", "option トークンは打鍵そのまま")
    XCTAssertEqual(h.complete("git ")["query"] as? String, "", "トークンがまだ無い位置は空")
  }

  func testEngineCommandPathAccumulatesConfirmedCommands() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    let root = h.complete("gi")
    XCTAssertEqual(root["commandPath"] as? [String], [], "コマンド名自体の補完では確定コマンドがまだ無い")
    XCTAssertEqual(root["query"] as? String, "gi", "照合トークンは打鍵そのまま")
    XCTAssertEqual(
      names(h.complete("npm i --sa")), names(h.complete("npm install --sa")),
      "前提: npm i と npm install は同じ spec ノードなので候補集合は同一")
    struct Case {
      let buffer: String
      let path: [String]
      let why: String
    }
    let cases = [
      Case(buffer: "git ", path: ["git"], why: "root だけ確定"),
      Case(
        buffer: "git commit -m \"fix stuff\" --am", path: ["git", "commit"],
        why: "オプションと引数の自由テキストは確定コマンド列に入らない"),
      Case(buffer: "npm i --sa", path: ["npm", "install"], why: "別名で打っても spec ノードの名前で積む"),
      Case(buffer: "npm install --sa", path: ["npm", "install"], why: "綴りが違っても確定コマンド列は同じ"),
      Case(
        buffer: "git --exec-path commit --am", path: ["git", "commit"],
        why: "オプションの引数位置を挟んでもサブコマンドは確定コマンド列へ入る"),
      Case(
        buffer: "docker container ls -", path: ["docker", "container", "ls"],
        why: "確定したサブコマンドを順に保存する"),
      Case(buffer: "ls | grep x ", path: ["grep"], why: "コマンド区切りの右側のコマンドが確定コマンド列になる"),
    ]
    for item in cases {
      XCTAssertEqual(
        h.complete(item.buffer)["commandPath"] as? [String], item.path,
        "\(item.buffer): \(item.why)")
    }
  }

  func testEngineReportsConfirmedFactsWithoutCandidates() throws {
    let h = try XCTUnwrap(EngineHarness { _ in "" })
    let result = h.complete("git commit -m fo")
    XCTAssertTrue(names(result).isEmpty, "自由テキストの引数位置に候補は出ない（前提）")
    XCTAssertEqual(result["query"] as? String, "fo", "打鍵中のトークンは載る")
    XCTAssertEqual(result["commandPath"] as? [String], ["git", "commit"], "確定済みのコマンド列も載る")
  }
}
