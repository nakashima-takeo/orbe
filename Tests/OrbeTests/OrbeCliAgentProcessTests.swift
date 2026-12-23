import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `orb agent`（list / spawn / resume）を実バイナリ × 実 `WindowController` で固定する。
///
/// このファイルの合否ゲートは 2 つ。ひとつは「**本当に起動した**」——起動マーカーが実タブの
/// 画面に現れること。もうひとつは「**背景 workspace を指定しても手元の画面が飛ばない**」
/// ——アクティブ workspace が動かないまま、返った tabId が読めて入力も届くこと。後者は
/// 「作ったタブの surface を前面化せずに起こす」という設計が実際に成立するかを測る唯一の場所で、
/// 成立していなければ `orb agent spawn --workspace <背景>` は「tabId は返るが画面が読めず入力も
/// 届かない tabId」を返す罠になる。
///
/// 検出はマシン依存なので、**必ず偽の実行体と `ShellPATH` の差し替えで固定する**（`FakeAgentStaging`。
/// 開発者の Mac には本物の claude / codex が居る）。assert は仕込んだ `codex` だけを見て、素の検出結果には
/// 依らない。ready 待ち（idle を報告する偽 claude）は `OrbeCliAgentPromptProcessTests` が持つ。
///
/// 重要: 実 `NSWindow` に `SurfaceView` を接続し、実タブでシェルを走らせる（GhosttyKit 必須）。
final class OrbeCliAgentProcessTests: OrbeTestCase {
  /// `orb agent list` が検出済み agent を command＋絶対 path で出す。
  func testAgentListReportsDetectedAgentWithResolvedPath() throws {
    let fake = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let agents = try XCTUnwrap(
      control.orbJSON(["agent", "list"])["agents"] as? [[String: Any]], "agent list: agents を返さない")
    let codex = try XCTUnwrap(
      agents.first { $0["command"] as? String == "codex" }, "仕込んだ codex が出ない: \(agents)")
    XCTAssertEqual(codex["path"] as? String, fake.path, "path は解決済みの絶対パス")

    // 人間向けは `command\tpath` の行。
    let plain = control.orb(["agent", "list"])
    XCTAssertEqual(plain.status, 0, "agent list は exit 0: \(plain.stderr)")
    XCTAssertTrue(
      plain.stdout.contains("codex\t\(fake.path)"), "人間向けは command\\tpath: \(plain.stdout)")
  }

  /// `orb agent spawn <agent>` がアクティブ workspace の新タブでエージェントを**実際に起動する**。
  /// 戻り値の 3 つ（tabId / workspaceId / agent）が揃うことも同時に見る。
  func testAgentSpawnLaunchesTheAgentInANewTab() throws {
    let fake = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    // 「新タブ」を測るには spawn 前の tab 集合が要る。tabId の非 nil だけを見ると、既存タブの
    // 使い回しや split への化けを素通しする（開くのは常に新しいタブ、が Orbe の看板の振る舞い）。
    let tabsBefore = Set(
      try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
        .compactMap { $0["tabId"] as? Int })

    let spawned = control.orbJSON(["agent", "spawn", "codex"])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int, "spawn_agent が tabId を返さない")
    XCTAssertFalse(tabsBefore.contains(tab), "既存タブを使い回さず新タブに生える")
    let workspaceId = try XCTUnwrap(
      spawned["workspaceId"] as? String, "spawn_agent は workspaceId も返す")
    let agent = try XCTUnwrap(spawned["agent"] as? [String: Any], "spawn_agent は agent を返す")
    XCTAssertEqual(agent["command"] as? String, "codex")
    XCTAssertEqual(agent["path"] as? String, fake.path, "起動に使うのは解決済み絶対パス")
    XCTAssertNil(spawned["sessionId"], "渡した sessionId を反響しない")
    XCTAssertEqual(spawned["ready"] as? Bool, false, "codex は idle を報告できないので待たず ready:false")
    XCTAssertNil(spawned["agentSessionId"], "ready:false に agentSessionId は無い")

    waitForTabText(control, tab: tab, contains: fake.marker)

    let tabs = try XCTUnwrap(control.orbJSON(["tab", "list"])["tabs"] as? [[String: Any]])
    XCTAssertEqual(
      tabs.first { $0["tabId"] as? Int == tab }?["workspaceId"] as? String, workspaceId,
      "返った workspaceId は実際の所属 workspace")
  }

  /// `<agent>` 省略時は対象 workspace の実効 `default-agent` を解く（GUI の Cmd+Shift+C と同じ 1 規則）。
  /// 解くのは **対象** workspace の実効設定で、アクティブ WS のではない。ここがこの API と GUI の
  /// Cmd+Shift+C の唯一の違いなので、対象 ≠ アクティブ・両者に別の `default-agent` という形で測る
  /// ——同一 WS で測ると `current.settingsOverride` と書き違えても緑のまま通る。設定を明示するのは、
  /// 素の検出結果（開発者の Mac に居る本物）に依存させないため。
  func testAgentSpawnWithoutArgumentResolvesTheTargetWorkspaceNotTheActiveOne() throws {
    // ready を待たずに返る 2 種（claude は最初の idle を待つので、何も報告しない偽物だと時間切れになる）。
    _ = try stageFakeAgent("agy")
    let codex = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main", "background"])
    waitForDetection(control, "agy")
    waitForDetection(control, "codex")

    let list = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    let activeId = try XCTUnwrap(
      list.first(where: { $0["active"] as? Bool == true })?["id"] as? String, "アクティブ WS が無い")
    let backgroundId = try XCTUnwrap(
      list.first(where: { $0["active"] as? Bool == false })?["id"] as? String, "背景 WS が無い")
    for (id, agent) in [(activeId, "agy"), (backgroundId, "codex")] {
      let written = control.orb(
        ["config", "set", "default-agent", agent, "--workspace", "\(id)"])
      XCTAssertEqual(written.status, 0, "default-agent を WS \(id) へ書けない: \(written.stderr)")
    }

    let inActive = control.orbJSON(["agent", "spawn"])
    XCTAssertEqual(
      (inActive["agent"] as? [String: Any])?["command"] as? String, "agy",
      "--workspace なしはアクティブ WS の default-agent で解く")

    let spawned = control.orbJSON(["agent", "spawn", "--workspace", "\(backgroundId)"])
    XCTAssertEqual(
      (spawned["agent"] as? [String: Any])?["command"] as? String, "codex",
      "アクティブ WS の default-agent（agy）ではなく対象 WS の設定で解く")
    waitForTabText(
      control, tab: try XCTUnwrap(spawned["tabId"] as? Int), contains: codex.marker)
  }

  /// **背景 workspace への spawn は手元の画面を奪わない。** そのうえで返った tabId は生きている。
  ///
  /// (a) アクティブ workspace が変わらない、(b) 画面が読める＝surface が起きている、
  /// (c) 入力が本文もキーも届く、(d) surface が実サイズで生まれている。4 つが揃って初めて「前面化せずに
  /// mount した」と言える。どれか 1 つでも欠けると、`--workspace <背景>` は使えない tabId を
  /// 返すだけの罠になる——(d) が欠けた場合だけは静かで、返る画面の折り返し幅だけが
  /// libghostty 既定サイズのまま狂う（その workspace を前面化するまで直らない）。
  func testAgentSpawnIntoBackgroundWorkspaceKeepsTheForegroundAndStaysUsable() throws {
    let fake = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main", "background"])
    waitForDetection(control, "codex")

    let before = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    let activeId = try XCTUnwrap(
      before.first(where: { $0["active"] as? Bool == true })?["id"] as? String, "アクティブ WS が無い")
    let backgroundId = try XCTUnwrap(
      before.first(where: { $0["active"] as? Bool == false })?["id"] as? String, "背景 WS が無い")

    let spawned = control.orbJSON(
      ["agent", "spawn", "codex", "--workspace", "\(backgroundId)"])
    let tab = try XCTUnwrap(spawned["tabId"] as? Int, "背景 WS への spawn が tabId を返さない")
    XCTAssertEqual(
      spawned["workspaceId"] as? String, backgroundId, "指定した背景 WS に生える")

    // (a) 画面が飛んでいない。
    let after = try XCTUnwrap(control.orbJSON(["ws", "list"])["workspaces"] as? [[String: Any]])
    XCTAssertEqual(
      after.first(where: { $0["active"] as? Bool == true })?["id"] as? String, activeId,
      "背景 WS への spawn がアクティブ WS を奪っている（前面化しないのが契約）")
    let background = try XCTUnwrap(after.first { $0["id"] as? String == backgroundId })
    XCTAssertEqual(background["active"] as? Bool, false, "背景のまま")
    XCTAssertEqual(
      background["activated"] as? Bool, true,
      "新規タブの off-screen materialize は workspace の現在状態に反映する")

    // (b) 背景でも surface が生きて描いている。
    waitForTabText(control, tab: tab, contains: fake.marker)

    // (c) 入力も届く。`tab send` と `tab key` の両方を通す——送るのが本文だけなら、画面に
    // 現れた probe は tty のエコーかもしれず、タブの中のプロセスが受け取った証拠にならない。
    // 偽 agent は `cat` で、行が完成する（＝enter が届く）まで 1 バイトも返さないので、probe が
    // **2 回**現れることが enter の到達そのものを指す（エコー 1 回 ＋ `cat` の反響 1 回）。
    let probe = "PING_" + String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    let sent = control.orb(["tab", "send", "\(tab)", "--text", probe])
    XCTAssertEqual(sent.status, 0, "背景タブへの send_text が失敗した: \(sent.stderr)")
    waitForTabText(control, tab: tab, contains: probe)
    let pressed = control.orb(["tab", "key", "\(tab)", "--key", "enter"])
    XCTAssertEqual(pressed.status, 0, "背景タブへの send_key が失敗した: \(pressed.stderr)")
    waitForTabText(control, tab: tab, contains: probe, times: 2)

    // (d) surface は実サイズで生まれている。端末面のサイズを配るのは window の display サイクルで
    // 走る器（`GroupFacesView`）と `SurfaceScrollView` の `layout()` だけなので、同じ turn で detach
    // する起こし方はレイアウトを同期で確定させない限り 0 サイズのまま surface を作ってしまう。
    // 基準は前面に載っている端末面の寸法——背景で起きた面もそれと同じ寸法で生まれていなければならない。
    let surface = try XCTUnwrap(
      control.target.controlResolveTab(tab)?.surface, "返った tabId がタブに解決できない")
    let foreground = try XCTUnwrap(
      control.target.current.tabs.first?.surface?.bounds.size, "前面 WS にタブが無い")
    // 相対比較なので、先に基準側が非ゼロであることを言う——0 同士の一致は、まさにここで
    // 検出したい失敗（ゼロ面積で生まれた surface）と区別がつかない。
    XCTAssertGreaterThan(foreground.width, 0, "前提: 前面の端末面が実サイズを持つ")
    XCTAssertEqual(
      surface.bounds.size, foreground,
      "背景 WS のタブが前面の端末面と同じ実サイズで起きていない（pty が libghostty 既定サイズのまま残る）")
  }

  /// `orb agent spawn` の文面の渡し方（`--text` / `--stdin`）は高々一方で、両方は socket に触れる前の usage エラー。通すと
  /// 片方が黙って捨てられる。
  func testAgentSpawnRejectsBothTextSources() {
    let outcome = ControlProcess.orbWithoutServer([
      "agent", "spawn", "codex", "--text", "x", "--stdin",
    ])
    XCTAssertEqual(outcome.status, 2, outcome.stderr)
    XCTAssertTrue(outcome.stderr.contains("pass only one of --text / --stdin"), outcome.stderr)
  }

  /// `orb agent spawn` が受けた文面は、起こした agent の会話の最初の入力として、その CLI の席（codex は末尾の
  /// `-- <入力>`）に置かれる。MCP から渡す空文字の `prompt` は、渡さないのと同じ。
  func testAgentSpawnPassesThePromptAsTheFirstInputOfTheConversation() throws {
    let codex = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let viaOrb = control.orb(["agent", "spawn", "codex", "--stdin", "--json"], stdin: "-x hi")
    XCTAssertEqual(viaOrb.status, 0, "agent spawn --stdin が失敗した: \(viaOrb.stderr)")
    let orbTab = try XCTUnwrap(
      (try JSONSerialization.jsonObject(with: Data(viaOrb.stdout.utf8)) as? [String: Any])?[
        "tabId"] as? Int)
    let orbText = waitForTabText(control, tab: orbTab, contains: codex.marker)
    XCTAssertTrue(
      orbText.contains("\(codex.marker) --no-daemon -- -x hi"),
      "codex の最初の入力が末尾の -- の後に置かれていない: \(orbText)")

    let empty = control.mcpJSON("spawn_agent", ["command": "codex", "prompt": ""])
    let emptyText = waitForTabText(
      control, tab: try XCTUnwrap(empty["tabId"] as? Int), contains: codex.marker)
    XCTAssertFalse(
      emptyText.contains("\(codex.marker) --no-daemon --"),
      "空文字の prompt で入力の席が組まれている: \(emptyText)")
  }

  /// `orb agent spawn` と `orb agent resume` は、`--dir` に渡した相対パスを呼び出した場所から解決し、そこで agent を起こす。
  /// 場所の指定が落ちると、agent が workspace の基点で動き、別のフォルダを編集する。resume は resume 形の起動コマンド
  /// （`codex resume <id>`）で起こす。
  func testAgentSpawnAndResumeLaunchInTheGivenDirectory() throws {
    let dir = TestScratch.caseDir.appendingPathComponent("launch-dir", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "LAUNCHED_HERE\n".write(
      to: dir.appendingPathComponent("here"), atomically: true, encoding: .utf8)
    // 偽 agent は `here` を起動した場所からの相対パスで読むので、指定した場所で動いたときだけ中身が画面に出る。
    let fake = try stageFakeAgent("codex", body: "cat here; exec /bin/cat")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")
    func launch(_ args: [String]) throws -> Int {
      let launched = control.orbJSON(
        ["agent"] + args + ["--dir", "launch-dir"], cwd: TestScratch.caseDir.path)
      XCTAssertEqual((launched["agent"] as? [String: Any])?["command"] as? String, "codex")
      XCTAssertNil(launched["sessionId"], "渡した sessionId を反響しない")
      return try XCTUnwrap(launched["tabId"] as? Int, "\(args) が tabId を返さない")
    }

    waitForTabText(control, tab: try launch(["spawn", "codex"]), contains: "LAUNCHED_HERE")

    let sessionId = UUID().uuidString
    let resumed = try launch(["resume", "codex", sessionId])
    let text = waitForTabText(control, tab: resumed, contains: fake.marker)
    XCTAssertTrue(
      text.contains("resume \(sessionId)"),
      "resume の引数が agent へ渡っていない（素の起動に化けている）: \(text)")
    waitForTabText(control, tab: resumed, contains: "LAUNCHED_HERE")
  }

  /// その会話が生きているタブで既に開いていれば、新しく起こさずそのタブを返す（同じ会話を 2 本動かさない）。
  func testAgentResumeOfAConversationAlreadyOpenReturnsItsTab() throws {
    _ = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")
    let sessionId = UUID().uuidString
    let first = try XCTUnwrap(
      control.orbJSON(["agent", "resume", "codex", sessionId])["tabId"] as? Int)
    let tabs = control.target.workspaces.flatMap(\.tabs).count

    let again = control.orbJSON(["agent", "resume", "codex", sessionId])

    XCTAssertEqual(again["tabId"] as? Int, first, "開いている会話のタブを返す")
    XCTAssertEqual(control.target.workspaces.flatMap(\.tabs).count, tabs, "新しく起こさない")
  }

  /// 拒否側。CLI は agent 名も session ID の文字集合も複製せず、control が -32602 / -32004 で弾く
  /// （どれも exit 1＝「引数を直せ」ではなく「Orbe が拒否した」）。
  func testAgentLaunchRejectionsComeFromControl() throws {
    _ = try stageFakeAgent("codex")
    let control = try startControlProcess(workspaces: ["main"])
    waitForDetection(control, "codex")

    let unknown = control.orb(["agent", "spawn", "nosuch"])
    XCTAssertEqual(unknown.status, 1, "未検出 agent は RPC エラー: \(unknown.stdout)\(unknown.stderr)")
    XCTAssertTrue(
      unknown.stderr.contains("-32602") && unknown.stderr.contains("agent not detected"),
      "未検出 agent の理由が残る: \(unknown.stderr)")

    // session ID の安全文字検証は control 側の `AgentCatalog.isSafeSessionId`（CLI に写さない）。
    let injected = control.orb(["agent", "resume", "codex", "a;rm -rf /"])
    XCTAssertEqual(injected.status, 1, "不正 session ID は RPC エラー")
    XCTAssertTrue(
      injected.stderr.contains("-32602") && injected.stderr.contains("invalid sessionId"),
      "不正 session ID の理由が残る: \(injected.stderr)")

    // 未知 workspaceId は**フォールバックしない**（黙ってアクティブへ逸れない）。
    let stray = control.orb(["agent", "spawn", "codex", "--workspace", UUID().uuidString])
    XCTAssertEqual(stray.status, 1, "未知 workspaceId は RPC エラー")
    XCTAssertTrue(
      stray.stderr.contains("-32004") && stray.stderr.contains("workspace not found"),
      "未知 workspaceId はアクティブへ逸れず落ちる: \(stray.stderr)")
  }
}
