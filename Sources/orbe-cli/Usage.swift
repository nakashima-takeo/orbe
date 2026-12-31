func usageBlock(_ lines: [String]) -> String {
  lines.map { "  " + $0 }.joined(separator: "\n")
}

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
  To select another instance, set ORBE_STATE_DIR to its state directory and
  keep ORBE_SOCK as supplied by the parent Orbe instance. If ORBE_STATE_DIR
  is unset or empty, orb uses ORBE_SOCK or the default socket for this build
  channel when ORBE_SOCK is unset or empty.
  ORBE_TAB and ORBE_JOB_WORKSPACE apply only when ORBE_SOCK points to the
  target socket. Without a current tab, pass a tab id from `orb tab list` to
  tab close, text, send or key. Omitting <tab> for wait watches every tab.
  Every --json result that comes straight from control carries seq, the
  event-history position at that moment; pass it to `orb wait --after` to catch
  events that happen right after. Two exceptions have no seq: `config get`
  prints a single row extracted from config_list, and `session closed` is a
  view the CLI derives from session_log and list_tabs.
  Exit codes: 0 success, 2 usage error, 1 RPC/connection error (also session
  restore when an id is unknown, job dry-run when the definition has an error,
  and job emit when a trigger is stopped or failed), 124 timed out (wait /
  agent prompt / agent spawn / agent resume / job wait), 3 agent prompt: agent
  is waiting for input, job wait: the run is waiting for input, 4 agent prompt:
  agent session ended or codex / agy returned to the shell, job wait: the run
  failed, was cancelled or was skipped, 5 agent prompt: the turn failed (codex
  and agy only).
  """
