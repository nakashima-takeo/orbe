import Foundation

let agentUsageLines = [
  "orb agent list [--workspace <id|current>] [--json]",
  "orb agent spawn [<agent>] [--text <text> | --stdin] [--workspace <id|current>] [--dir <path>]"
    + " [--timeout-ms <ms>] [--json]",
  "orb agent resume <agent> <session-id> [--workspace <id|current>] [--dir <path>] [--timeout-ms <ms>] [--json]",
  "orb agent prompt <tab> (--text <text> | --stdin) [--timeout-ms <ms>] [--json]",
]

let agentUsage = """
  orb agent — list, launch and talk to the available agent CLIs

  USAGE:
  \(usageBlock(agentUsageLines))

  list shows external agent CLIs (claude, codex, agy) available in the target
  workspace (detected on PATH or configured with a custom agent-command-*
  setting). spawn / resume target external CLIs only and open a new terminal
  tab that runs the CLI the way the GUI does, with the login shell PATH
  injected (direct exec of the resolved absolute path by default, or via
  /bin/sh -c when a custom launch command is configured for that workspace).
  <agent> defaults to the target workspace's effective default-agent (when
  default-agent is "harness", it falls back to the first available external
  CLI; passing "harness" explicitly is rejected with -32602). --workspace opens
  in that workspace **without bringing it to the front**; use
  `orb tab focus <tab>` to go there.
  Both wait until the agent reports it is ready (its first idle) and then print
  ` ready (session <id>)`; --json carries ready:true and agentSessionId. For
  codex / agy orb cannot wait until they are ready, so they return at once with
  ready:false.
  spawn --text / --stdin hands the text to the agent as the first input of the
  conversation, on its command line (claude, codex and agy all take it). Use it
  for codex instead of sending text to the freshly opened tab, where enter can
  confirm the default choice of a startup screen (an update notice, say); a
  codex tab opened by resume has the same risk. The agent starts on the input
  at once, so ready is false for every agent: do not follow with
  `orb agent prompt`. Wait for the result with `orb wait` (see WAITING),
  starting from the seq of `spawn --json`.
  <session-id> also comes from `orb tab list --json` (agentSessionId).
  --timeout-ms defaults to 30000; timing out exits 124 with ready:false and
  timedOut:true — the tab is open, the agent just has not reported yet.
  While terminals cannot start, both fail with -32000 and open no tab; resume
  still returns the tab where the session is already running.
  prompt sends <text> plus enter to the agent in <tab> and blocks until the
  agent stops: exit 0 when it finishes (state done), 3 when it asks a question
  or requests approval (state waiting; answer with `orb tab key`), 4 when the
  session ends or codex / agy returns to the shell by exiting or suspending
  (state clear), 5 when the turn fails, e.g. an API error or a usage limit
  (state done with failed:true, reported for codex and agy only; the same tab
  can be prompted again), 124 on timeout (default 3600000 ms).
  After exit 4 with codex / agy back in the shell, check the screen with
  `orb tab text`: run fg in that shell if the agent is suspended, or the CLI's
  own resume command if it exited. `orb agent resume` only returns that tab and
  does not start the CLI.
  Without --json, stdout is the agent's message only (empty if none). A working
  or waiting agent, or a tab whose shell has not started yet (tab starting) or
  that is still reconnecting (tab reconnecting), is refused with -32000 and
  nothing is sent; retry the last two in a moment. A tab at the shell prompt
  (no agent started, or the agent exited or was suspended) is refused with
  -32000 too; run shell commands with `orb tab send` and `orb tab key`.
  --text / --stdin follow `orb tab send`. After exit 3, get the final answer
  with `orb wait` (see WAITING), starting from the seq of `prompt --json`, or
  of the `orb tab key --json` that answered.

  WAITING:
  `orb wait <tab> --kind agent_state --kind tab_closed --after <seq> --json`
  Skip working: pass the returned seq as the next --after and repeat until
  agent_state is done (its message is the final answer, or the error when
  failed is true), waiting (a question or an approval request) or clear, or
  tab_closed arrives. idle also ends the wait, without a final answer, but only
  after a working or waiting (the one that ended prompt counts); skip an earlier
  idle, which is the startup report, and an idle right after answering agy's
  request to trust the folder (a waiting that has no sessionId), which comes
  before the first input. For codex and agy, take sessionId from a done or
  waiting event. A timeout (exit 124) also prints a seq under --json; wait
  again from it. Pass --timeout-ms for long work.
  """

func runAgent(_ args: [String]) -> Never {
  let rest = Array(args.dropFirst())
  switch args.first {
  case "list": agentList(rest)
  case "spawn": agentSpawn(rest)
  case "resume": agentResume(rest)
  case "prompt": agentPrompt(rest)
  case nil:
    print(agentUsage)
    exit(2)
  case .some(let other):
    if hasHelp([other]) {
      print(agentUsage)
      exit(0)
    }
    usageDie("unknown agent command: \(other)")
  }
}

private func agentList(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(agentUsage)
    exit(0)
  }
  var args = rest
  let workspaceId = takeWorkspaceId(&args)
  rejectLeftovers(args, positionals: 0)
  var params: [String: Any] = [:]
  if let workspaceId { params["workspaceId"] = workspaceId }
  let result = callOrExit("list_agents", params)
  if wantJSON {
    printJSON(result)
  } else {
    let agents = (result as? [String: Any])?["agents"] as? [[String: Any]] ?? []
    for agent in agents {
      let command = agent["command"] as? String ?? "?"
      let path = agent["path"] as? String
      if let launchCommand = agent["launchCommand"] as? String {
        print("\(command)\t\(path ?? "-")\t\(launchCommand)")
      } else {
        print("\(command)\t\(path ?? "")")
      }
    }
  }
  exit(0)
}

private func agentSpawn(_ rest: [String]) -> Never {
  var args = rest
  let text = takeOption(&args, "--text", requires: "a value (use --stdin for text starting with -)")
  let useStdin = takeFlag(&args, "--stdin")
  if hasHelp(args) {
    print(agentUsage)
    exit(0)
  }
  if text != nil && useStdin { usageDie("pass only one of --text / --stdin") }
  let dir = takeDirectory(&args)
  let workspaceId = takeWorkspaceId(&args)
  let timeoutMs = takeIntOption(&args, "--timeout-ms", requires: "a positive <milliseconds>")
  rejectLeftovers(args, positionals: 1)
  var params: [String: Any] = [:]
  if let agent = args.first { params["command"] = agent }
  if let workspaceId { params["workspaceId"] = workspaceId }
  if let dir { params["cwd"] = dir }
  if let prompt = text ?? (useStdin ? readStdinText() : nil) { params["prompt"] = prompt }
  if let timeoutMs { params["timeoutMs"] = timeoutMs }
  report(callOrExit("spawn_agent", params), verb: "spawned")
}

private func agentResume(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(agentUsage)
    exit(0)
  }
  var args = rest
  let dir = takeDirectory(&args)
  let workspaceId = takeWorkspaceId(&args)
  let timeoutMs = takeIntOption(&args, "--timeout-ms", requires: "a positive <milliseconds>")
  rejectLeftovers(args, positionals: 2)
  guard args.count == 2 else { usageDie("agent resume requires <agent> and <session-id>") }
  var params: [String: Any] = ["command": args[0], "sessionId": args[1]]
  if let workspaceId { params["workspaceId"] = workspaceId }
  if let dir { params["cwd"] = dir }
  if let timeoutMs { params["timeoutMs"] = timeoutMs }
  report(callOrExit("resume_agent", params), verb: "resumed")
}

private func report(_ result: Any, verb: String) -> Never {
  let d = result as? [String: Any]
  let timedOut = d?["timedOut"] as? Bool == true
  if wantJSON {
    printJSON(result)
  } else {
    let command = (d?["agent"] as? [String: Any])?["command"] as? String ?? "?"
    var line =
      "\(verb) \(command) in tab \(d?["tabId"] as? Int ?? -1) "
      + "(ws \(d?["workspaceId"] as? String ?? "?"))"
    if d?["ready"] as? Bool == true {
      line += " ready" + ((d?["agentSessionId"] as? String).map { " (session \($0))" } ?? "")
    }
    print(line)
    if timedOut { stderrLine("timed out waiting for the agent to become ready") }
  }
  exit(timedOut ? 124 : 0)
}

private func agentPrompt(_ rest: [String]) -> Never {
  var args = rest
  let text = takeOption(&args, "--text", requires: "a value (use --stdin for text starting with -)")
  let useStdin = takeFlag(&args, "--stdin")
  let timeoutMs = takeIntOption(&args, "--timeout-ms", requires: "a positive <milliseconds>")
  if hasHelp(args) {
    print(agentUsage)
    exit(0)
  }
  requireTextSource(text: text, useStdin: useStdin, verb: "agent prompt")
  rejectLeftovers(args, positionals: 1)
  guard let arg = args.first, let tab = Int(arg) else {
    usageDie("agent prompt requires a <tab> id")
  }

  var params: [String: Any] = ["tabId": tab, "text": text ?? readStdinText()]
  if let timeoutMs { params["timeoutMs"] = timeoutMs }
  let result = callOrExit("prompt_agent", params)
  let d = result as? [String: Any]
  if d?["timedOut"] as? Bool == true { timedOutDie(result) }
  if wantJSON {
    printJSON(result)
  } else {
    print(d?["message"] as? String ?? "")
  }
  switch d?["state"] as? String {
  case "waiting": exit(3)
  case "clear": exit(4)
  default: exit(d?["failed"] as? Bool == true ? 5 : 0)
  }
}
