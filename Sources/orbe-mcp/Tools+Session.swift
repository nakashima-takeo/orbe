import Foundation

/// 端末エージェントセッションの寿命ログ照会・一括復元ツール定義（`session_log` / `restore_sessions`）。
let sessionTools: [[String: Any]] = [
  obj([
    ("name", "session_log"),
    readOnlyAnnotation,
    (
      "description",
      "端末エージェントセッションの寿命ログ（event=opened / closed）を時刻昇順で返す（端末セッション専用で、ハーネス会話は含まれない）。"
        + "各行は ts・workspace{name,rootPath}・cwd・agent{command,sessionId}、closed は origin（agent / gesture / process / "
        + "controlAPI / unresolved）と任意の reason・title（閉じた時点のタブ表示名）を持つ。閉じたまま"
        + "戻っていないものは、sessionId ごとに"
        + "最後のイベントが event=closed で、かつ list_tabs の agentSessionId に居ない id。同時刻に "
        + "origin=process で閉じた群（5 秒以内）が事故の署名。復元は restore_sessions。limit 既定 1000"
        + "（上限 10000。超えた分は古い側が落ち truncated=true）。"
    ),
    (
      "inputSchema",
      schema([
        "since": strProp("この時刻以降（ISO 8601。例 2026-09-06T10:32:37Z）"),
        "until": strProp("この時刻以前（ISO 8601）"),
        "limit": intProp("返す件数の上限（既定 1000・上限 10000。超えた分は古い側が落ちる）"),
        "sessionId": strProp("この sessionId のイベントだけ"),
      ])
    ),
  ]),
  obj([
    ("name", "restore_sessions"),
    (
      "description",
      "閉じた端末セッションを休眠チケットとして該当 workspace（rootPath 一致。無ければログの名前で作る）へ"
        + "戻す（端末セッション専用。ハーネス会話は含まれず、GUI の ⇧⌘T パレットから 1 件ずつ復元する）。"
        + "位置は新規タブと同じ規則（同じ worktree の連の右端、無ければ末尾）。resume_agent と違い"
        + "起動しない——選択も前面化もせず、タブが mount されたとき resume で起きる（アクティブ workspace に"
        + "戻した分は次にいずれかのタブを選んだとき他の未 mount タブと順次、背景 workspace の分はその "
        + "workspace のアクティブ化で）。復元先が背景 workspace のとき、話しかけるには先に focus_tab / "
        + "activate_workspace で起こす（起こす前の prompt_agent は tab not mounted）。結果は id ごとに "
        + "restored / already-present / unknown（部分成功も成功・冪等）。多数を一度に戻すときはこのツール"
        + "（または orb session restore）を使う——Orbe の ⇧⌘T パレットは 1 件ずつしか戻さない。"
    ),
    (
      "inputSchema",
      schema(
        ["sessionIds": strArrayProp("戻す sessionId の列挙（1〜100 件。session_log の agent.sessionId）")],
        required: ["sessionIds"])
    ),
  ]),
]
