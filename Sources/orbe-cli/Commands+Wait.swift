import Foundation

let waitUsageLines = [
  "orb wait [<tab>] [--kind <kind>]... [--value <value>] [--after <seq>] [--timeout-ms <ms>] [--json]"
]

let waitUsage = """
  orb wait — block until a state-change event arrives

  USAGE:
  \(usageBlock(waitUsageLines))

  KINDS: agent_state, title, pwd, tab_closed
  <tab> limits the wait to one tab. Omitting it watches **every** tab; unlike
  the tab commands, wait never falls back to ORBE_TAB.
  --kind may be repeated; omitting it waits for any kind.
  --value matches the kind-specific value exactly (the state word for
  agent_state, the tab's displayed name for title, the path for pwd).
  --after <seq> also returns an event that already happened after that
  history position (seq comes from any --json result, e.g. `orb tab send
  --json`); without it only events after the wait is registered count.
  --timeout-ms defaults to 30000. Timing out exits 124 (nothing on stdout,
  `timed out` on stderr; with --json, {"timedOut":true} on stdout).
  To ask an agent something and wait for its answer, use `orb agent prompt`.
  """

func runWait(_ rest: [String]) -> Never {
  var args = rest
  let kinds = takeOptions(&args, "--kind", requires: "a <kind>")
  let value = takeOption(&args, "--value", requires: "a <value>")
  let after = takeIntOption(&args, "--after", requires: "a non-negative <seq>", atLeast: 0)
  let timeoutMs = takeIntOption(&args, "--timeout-ms", requires: "a positive <milliseconds>")
  if hasHelp(args) {
    print(waitUsage)
    exit(0)
  }
  rejectLeftovers(args, positionals: 1)

  var params: [String: Any] = [:]
  if let first = args.first {
    guard let tab = Int(first) else { usageDie("invalid tab id: \(first)") }
    params["tabId"] = tab
  }
  if !kinds.isEmpty { params["kinds"] = kinds }
  if let value { params["value"] = value }
  if let after { params["after"] = after }
  if let timeoutMs { params["timeoutMs"] = timeoutMs }

  let result = callOrExit("wait_for_event", params)
  let d = result as? [String: Any]
  if d?["timedOut"] as? Bool == true { timedOutDie(result) }
  if wantJSON {
    printJSON(result)
  } else {
    let event = d?["event"] as? [String: Any]
    print(
      "\(event?["kind"] as? String ?? "?")\t\(event?["tabId"] as? Int ?? -1)"
        + "\t\(tsvCell(display(event?["value"] ?? NSNull())))")
  }
  exit(0)
}
