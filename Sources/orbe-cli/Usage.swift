// 全ドメインを束ねるトップ usage。各ドメインの USAGE 行と usage テキストは `Commands+<ドメイン>.swift` が持ち、`topUsage` は
// それらを合成する——ドメインの説明文がそのドメインのファイルの中だけで完結するように。

/// USAGE 行の並びを help 本文へ落とす（2 スペース字下げ）。ドメイン単体の usage と `topUsage` が
/// 同じ 1 つの配列を同じ体裁で組む。
func usageBlock(_ lines: [String]) -> String {
  lines.map { "  " + $0 }.joined(separator: "\n")
}

/// トップ help に載る全サーフェス。ドメインを 1 つ足すときに触るのは、そのドメインのファイルと、
/// ここの 1 語と、`main.swift` のルーティング 1 行の 3 箇所。
private let allUsageLines = [
  configUsageLines, wsUsageLines, tabUsageLines, agentUsageLines, sessionUsageLines,
  waitUsageLines, harnessUsageLines, jobUsageLines, calendarUsageLines,
].flatMap(\.self)

let topUsage = """
  orb — configure and control the running Orbe instance

  USAGE:
  \(usageBlock(allUsageLines))

  COMMON FLAGS:
    --json              machine-readable JSON output (read commands / errors)
    --workspace [<id>]  target a workspace. bare --workspace means the active
                        one and is config-only; every other command that takes
                        the flag requires a value, and the USAGE lines above
                        show which ones do and whether they take current
    --dir <path>        root/working directory (see the USAGE lines above). a
                        relative path is resolved from the current directory
    --cmd "…"           command to run in the new tab (tab new)

  A workspace <id> is an id from `orb ws list` (letter case does not matter).
  tab commands default to the current tab via ORBE_TAB. Outside a Orbe tab,
  pass an explicit id (see: orb tab list). wait is not a tab command and never
  falls back to ORBE_TAB — omitting <tab> watches every tab.
  Resolves the target instance from ORBE_STATE_DIR / ORBE_SOCK. Run inside a
  Orbe tab, or the control socket must be reachable; otherwise exits non-zero.
  Every --json result that comes straight from control carries seq, the
  event-history position at that moment; pass it to `orb wait --after` to catch
  events that happen right after. Two exceptions have no seq: `config get`
  prints a single row extracted from config_list, and `session closed` is a
  view the CLI derives from session_log and list_tabs.
  Exit codes: 0 success, 2 usage error, 1 RPC/connection error (also session
  restore when an id is unknown, and job dry-run when the definition has an
  error), 124 timed out (wait / agent prompt / agent spawn / agent resume / job
  wait), 3 agent prompt: agent is waiting for input, job wait: the run is
  waiting for input, 4 agent prompt: agent session ended, job wait: the run
  failed, was cancelled or was skipped.
  """
