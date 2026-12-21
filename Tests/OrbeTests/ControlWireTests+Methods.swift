import Foundation
import XCTest

@testable import Orbe

/// 制御プロトコルの**method 名**と、その method が返すもの・ドメインへ届けるものを固定する。
///
/// 壊れると何が起きるか: `ControlServer` が result を包むキーを改名しても、method を別の
/// ドメイン動詞へ誤配線しても、宛先 ID を定数へ潰しても、`error` の有無しか見ていなければ
/// 1 本も落ちない。`orb tab list` は `result.tabs` を `?? []` で読むので、サーバ側だけ
/// 改名すればエラーも出さず空表示になる——#50 が名指しした対照実験の応答側。
///
/// params の語（必須・型・optional）は `ControlWireTests+Params.swift` が持ち、ここは
/// その表（`validRequests` / `fixtures`）を借りて method と応答の側を見る。
extension ControlWireTests {

  // MARK: - ドメインが返したエラーの素通し

  /// `Result` を返すメソッド群では、エラーコードを決めるのは `ControlServer` ではなく target。
  /// その `.failure` が書き換えも握り潰しもされず wire に出ることを固定する。
  ///
  /// これが spec の `-32004`（宛先 tab が見つからない）と `-32000`（最後の workspace 削除）を
  /// wire 上で成立させている唯一の経路。どの条件でドメインがそのコードを選ぶかは
  /// 実 `WindowController` を起こすテストの担保で、ここが見るのは「選ばれたコードが素通しされるか」だけ。
  ///
  /// 壊れると、ドメインの拒否が `{"ok":true}` に化けて `orb` が成功と誤読する。
  func testDomainFailureReachesWireUnchanged() {
    let fake = FakeControlTarget()
    // 既存のどのコードとも重ならない番号にする——`ControlServer` が自前で生んだコードと
    // 取り違えたまま緑になるのを防ぐ（素通ししたことだけが通過の理由になる）。
    fake.domainFailure = ControlError(code: -31999, message: "domain refused")
    let wire = startWire(target: fake)
    var id = 0

    let resultReturning = [
      "list_tabs", "list_agents", "spawn", "focus_tab", "close_tab", "open_file", "open_diff",
      "spawn_agent", "resume_agent", "prompt_agent",
      "config_list", "config_set", "create_workspace", "rename_workspace",
      "set_workspace_root", "remove_workspace", "restore_sessions",
      "list_tasks", "add_task", "update_task", "delete_task", "start_task",
      "list_automations", "set_automation", "list_automation_runs", "run_automation",
      "pause_automation",
      "delete_automation", "list_automation_proposals", "try_automation", "get_automation_trial",
      "list_board_widgets", "add_board_widget", "remove_board_widget",
      "harness_status", "harness_plugin_list", "harness_plugin_set", "harness_role_list",
      "harness_priority_list", "harness_priority_set", "harness_trust_list",
      "harness_trust_revoke",
    ]
    let fixtures = fixtures(fake)

    for method in resultReturning {
      guard let params = fixtures[method] else {
        XCTFail("\(method) の正しい params 一式が表に無い")
        continue
      }
      id += 1
      let response = wire.request(id: id, method: method, params: params)

      XCTAssertEqual(
        errorCode(response), -31999,
        "\(method) は target が返した code をそのまま出す（自前のコードへ書き換えない）")
      XCTAssertEqual(
        (response?["error"] as? [String: Any])?["message"] as? String, "domain refused",
        "\(method) は message も素通しする（クライアントが理由を読む唯一の手掛かり）")
      XCTAssertNil(response?["result"], "\(method) の失敗に result を同居させない")
    }
  }

  // MARK: - 方式 3: method 名

  /// spec に載る socket メソッドは、いずれも `-32601` を返さない。
  /// method 名を改名すると未知メソッドに落ちてここが赤くなる。
  func testMethodNamesAreFixed() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    var id = 0

    for entry in validRequests(fake) {
      id += 1
      XCTAssertNotEqual(
        errorCode(wire.request(id: id, method: entry.method, params: entry.params)), -32601,
        "\(entry.method) は既知の method（改名すると -32601 に落ちる）")
    }

    // wait_for_event は待機を張るので即時応答しない。短い timeoutMs で必ず 1 行返させる。
    id += 1
    XCTAssertNotEqual(
      errorCode(wire.request(id: id, method: "wait_for_event", params: ["timeoutMs": 10])), -32601,
      "wait_for_event は動詞の表にある（改名すると -32601 に落ちる）")

    // 無応答契約の 2 つ。改名されると動詞の表から外れて -32601 の行を書くので、
    // barrier の応答より先に届く＝ここで捕まる。
    wire.send([
      "jsonrpc": "2.0", "id": 900, "method": "completion_update",
      "params": ["tabId": fake.tabId, "buffer": "ls ", "cursor": 3],
    ])
    wire.send([
      "jsonrpc": "2.0", "id": 901, "method": "completion_end", "params": ["tabId": fake.tabId],
    ])
    wire.barrier()
  }

  // MARK: - 方式 4: 成功側（応答キーと宛先への配線）

  /// `list_*` は要素配列を自分の名前のキーで包む。3 つを違う長さにしてあるので、包みキーの
  /// 改名も別の list への誤配線もここで落ちる。押さえないと、サーバ側だけ `tabs` を改名した
  /// とき `orb tab list` が `result.tabs` を `?? []` で読んでエラーも出さず空表示になる
  /// ——#50 が名指しした失敗の応答側。
  func testListMethodsWrapResultsUnderTheirOwnKey() {
    let fake = FakeControlTarget()
    fake.workspaces = [["id": 1]]
    fake.tabs = [["tabId": 1], ["tabId": 2]]
    fake.agents = [["command": "a"], ["command": "b"], ["command": "c"]]
    let wire = startWire(target: fake)

    func wrapped(_ id: Int, _ method: String, _ key: String) -> Int? {
      let result = wire.request(id: id, method: method)?["result"] as? [String: Any]
      return (result?[key] as? [[String: Any]])?.count
    }

    XCTAssertEqual(
      wrapped(1, "list_workspaces", "workspaces"), 1, "list_workspaces は workspaces で包む")
    XCTAssertEqual(wrapped(2, "list_tabs", "tabs"), 2, "list_tabs は tabs で包む")
    XCTAssertEqual(wrapped(3, "list_agents", "agents"), 3, "list_agents は agents で包む")
  }

  /// タブ宛メソッドの成功ペイロードのキー。`ok` / `text` / `buffer` はクライアントが
  /// 成否と結果を読む唯一の場所で、キーの改名も真偽の反転もここでしか捕まらない。
  func testTabTargetedSuccessPayloadKeysAreFixed() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let tab = fake.tabId
    func result(_ id: Int, _ method: String, _ params: [String: Any]) -> [String: Any]? {
      wire.request(id: id, method: method, params: params)?["result"] as? [String: Any]
    }

    XCTAssertEqual(
      result(1, "get_tab_text", ["tabId": tab])?["text"] as? String, "",
      "get_tab_text は text で返す（surface 不在は空文字であってエラーではない）")
    XCTAssertEqual(
      result(2, "send_text", ["tabId": tab, "text": "hi"])?["ok"] as? Bool, true,
      "send_text の成功は ok: true")
    XCTAssertEqual(
      result(3, "send_key", ["tabId": tab, "key": "enter"])?["ok"] as? Bool, true,
      "send_key の成功は ok: true")
    XCTAssertTrue(
      result(4, "completion_accept", ["tabId": tab])?["buffer"] is NSNull,
      "popup が無ければ completion_accept は buffer: null（zsh はこの非 null で分岐する）")
  }

  /// `activate_workspace` の成功形。ここが固定するのは wire の語（応答キー）で、返った `tabIds` が
  /// 実際に読めるタブを指すことは `OrbeMcpProcessTests` が実 `WindowController` で見る。
  func testActivateWorkspaceReturnsActiveIdAndTabIds() {
    let fake = FakeControlTarget()
    let workspace = UUID()
    fake.activateResult = (activeWorkspaceId: workspace, tabIds: [11, 12])
    let wire = startWire(target: fake)

    let result =
      wire.request(
        id: 1, method: "activate_workspace", params: ["workspaceId": workspace.uuidString])?[
        "result"] as? [String: Any]

    XCTAssertEqual(
      result?["activeWorkspaceId"] as? String, workspace.uuidString,
      "前面化した workspace を activeWorkspaceId で返す")
    XCTAssertEqual(result?["tabIds"] as? [Int], [11, 12], "mount したタブ一式を tabIds で返す")
  }

  /// 宛先 ID がその method 専用のドメイン動詞へ、値ごと届く。ID を互いに違う値にしてあるので、
  /// `close_tab` と `focus_tab` を取り違える copy-paste 由来の誤配線も、受け取った ID を
  /// 定数へ潰す実装ミスも、どちらもここで落ちる。
  func testDestinationIdsReachTheirOwnDomainVerb() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let (renamed, rooted, removed, activated) = (UUID(), UUID(), UUID(), UUID())

    _ = wire.request(id: 2, method: "focus_tab", params: ["tabId": 82])
    _ = wire.request(id: 3, method: "close_tab", params: ["tabId": 83])
    _ = wire.request(id: 9, method: "open_file", params: ["tabId": 89, "path": "a.swift"])
    _ = wire.request(
      id: 10, method: "open_diff", params: ["tabId": 90, "path": "b.swift", "kind": "staged"])
    _ = wire.request(
      id: 4, method: "rename_workspace", params: ["workspaceId": renamed.uuidString, "name": "r"])
    _ = wire.request(
      id: 5, method: "set_workspace_root",
      params: ["workspaceId": rooted.uuidString, "rootPath": "/tmp/r"])
    _ = wire.request(
      id: 6, method: "remove_workspace", params: ["workspaceId": removed.uuidString])
    _ = wire.request(
      id: 7, method: "activate_workspace", params: ["workspaceId": activated.uuidString])
    _ = wire.request(
      id: 8, method: "prompt_agent", params: ["tabId": fake.tabId, "text": "p", "timeoutMs": 10])

    XCTAssertEqual(fake.focusedTabIds, [82], "focus_tab は controlFocusTab へ tabId を渡す")
    XCTAssertEqual(fake.closedTabIds, [83], "close_tab は controlCloseTab へ tabId を渡す")
    XCTAssertEqual(fake.openedFiles.last?.tabId, 89, "open_file は controlOpenFile へ tabId を渡す")
    XCTAssertEqual(fake.openedFiles.last?.path, "a.swift", "open_file は path をそのまま渡す")
    XCTAssertEqual(fake.openedDiffs.last?.tabId, 90, "open_diff は controlOpenDiff へ tabId を渡す")
    XCTAssertEqual(fake.openedDiffs.last?.path, "b.swift")
    XCTAssertEqual(fake.openedDiffs.last?.kind, .staged)
    XCTAssertEqual(
      fake.renamedWorkspaces.last?.workspaceId, renamed, "rename_workspace は workspaceId を渡す")
    XCTAssertEqual(fake.renamedWorkspaces.last?.name, "r", "rename_workspace は name を渡す")
    XCTAssertEqual(
      fake.workspaceRoots.last?.workspaceId, rooted, "set_workspace_root は workspaceId を渡す")
    XCTAssertEqual(
      fake.workspaceRoots.last?.rootPath, "/tmp/r", "set_workspace_root は rootPath を渡す")
    XCTAssertEqual(fake.removedWorkspaceIds, [removed], "remove_workspace は workspaceId を渡す")
    XCTAssertEqual(
      fake.activatedWorkspaceIds, [activated], "activate_workspace は workspaceId を渡す")
    XCTAssertEqual(
      fake.prompts.map(\.tabId), [fake.tabId], "prompt_agent は解決したタブを controlPromptAgent へ渡す")
  }
}
