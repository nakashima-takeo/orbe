import Foundation

let tabUsageLines = [
  "orb tab list [--workspace <id|current>] [--json]",
  "orb tab new [--workspace <id|current>] [--dir <path>] [--cmd \"…\"]",
  "orb tab close [<tab>]",
  "orb tab focus <tab>",
  "orb tab text [<tab>] [--scrollback] [--json]",
  "orb tab send [<tab>] (--text <text> | --stdin)",
  "orb tab key [<tab>] --key <key>",
]

let tabKeyNames = [
  "enter", "return", "tab", "escape", "esc", "space", "backspace", "delete",
  "up", "down", "left", "right", "home", "end", "pageup", "pagedown",
]

let tabUsage = """
  orb tab — open, inspect and manipulate tabs in the running instance

  USAGE:
  \(usageBlock(tabUsageLines))

  KEYS: \(tabKeyNames.joined(separator: ", "))
  Any single Unicode character works too (control characters and "+" do not);
  prefix with ctrl+ / alt+ / shift+ (ctrl+c). shift+ uppercases the letter
  (shift+a sends A). cmd+ is accepted on named keys only (rejected on a single
  character). Keys go to the program in the tab without passing through the
  terminal's keybinds: alt+b / alt+f move by word, ctrl+a / ctrl+e move to the
  start / end of the line, ctrl+u deletes the line.
  new opens in the active workspace unless --workspace <id> is given.
  close, text, send and key default to ORBE_TAB only when ORBE_SOCK points
  to the target instance. Otherwise pass a tab id from `orb tab list`.
  focus always requires an explicit <tab>.
  text prints the captured screen verbatim (no trailing newline is added).
  send takes exactly one of --text / --stdin and does not press enter — follow
  it with `orb tab key --key enter` to run what you sent. Pass text that starts
  with "-", or that is empty/whitespace only, through --stdin: a value in an
  option slot may not start with "-" or be blank.
  """

func runTab(_ args: [String]) -> Never {
  let rest = Array(args.dropFirst())
  switch args.first {
  case "list": tabList(rest)
  case "new": tabNew(rest)
  case "close": tabClose(rest)
  case "focus": tabFocus(rest)
  case "text": tabText(rest)
  case "send": tabSend(rest)
  case "key": tabKey(rest)
  case nil:
    print(tabUsage)
    exit(2)
  case .some(let other):
    if hasHelp([other]) {
      print(tabUsage)
      exit(0)
    }
    usageDie("unknown tab command: \(other)")
  }
}

private func tabList(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(tabUsage)
    exit(0)
  }
  var args = rest
  let workspaceId = takeWorkspaceId(&args)
  rejectLeftovers(args, positionals: 0)
  var params: [String: Any] = [:]
  if let workspaceId { params["workspaceId"] = workspaceId }
  let result = callOrExit("list_tabs", params)
  let tabs = (result as? [String: Any])?["tabs"] as? [[String: Any]] ?? []
  if wantJSON {
    printJSON(result)
  } else {
    let front = activeWorkspaceId()
    for t in tabs {
      let wid = t["workspaceId"] as? String ?? "?"
      let mark = (t["active"] as? Bool == true && wid == front) ? "*" : " "
      let tid = t["tabId"] as? Int ?? -1
      let title = t["title"] as? String ?? ""
      let cwd = display(t["cwd"] ?? NSNull())
      let agent = display(t["agentState"] ?? NSNull())
      let cells = ["\(tid)", "ws:\(wid)", title, cwd, agent]
      print("\(mark) " + cells.map(tsvCell).joined(separator: "\t"))
    }
  }
  exit(0)
}

private func tabNew(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(tabUsage)
    exit(0)
  }
  var args = rest
  let dir = takeDirectory(&args)
  let cmd = takeOption(&args, "--cmd", requires: "a value")
  let workspaceId = takeWorkspaceId(&args)
  rejectLeftovers(args, positionals: 0)
  var params: [String: Any] = [:]
  if let workspaceId { params["workspaceId"] = workspaceId }
  if let dir { params["cwd"] = dir }
  if let cmd { params["command"] = cmd }
  let result = callOrExit("spawn", params)
  if wantJSON {
    printJSON(result)
  } else {
    print("opened tab \((result as? [String: Any])?["tabId"] as? Int ?? -1)")
  }
  exit(0)
}

private func tabClose(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(tabUsage)
    exit(0)
  }
  rejectLeftovers(rest, positionals: 1)
  guard let tab = resolveTabArg(rest) else { tabContextDie() }
  let result = callOrExit("close_tab", ["tabId": tab])
  if wantJSON { printJSON(result) } else { print("closed tab \(tab)") }
  exit(0)
}

private func tabFocus(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(tabUsage)
    exit(0)
  }
  rejectLeftovers(rest, positionals: 1)
  guard let arg = rest.first, let tab = Int(arg) else {
    usageDie("tab focus requires a <tab> id")
  }
  let result = callOrExit("focus_tab", ["tabId": tab])
  if wantJSON { printJSON(result) } else { print("focused tab \(tab)") }
  exit(0)
}

private func tabText(_ rest: [String]) -> Never {
  if hasHelp(rest) {
    print(tabUsage)
    exit(0)
  }
  var args = rest
  let scrollback = takeFlag(&args, "--scrollback")
  rejectLeftovers(args, positionals: 1)
  guard let tab = resolveTabArg(args) else { tabContextDie() }
  let result = callOrExit("get_tab_text", ["tabId": tab, "scrollback": scrollback])
  if wantJSON {
    printJSON(result)
  } else {
    writeRaw((result as? [String: Any])?["text"] as? String ?? "")
  }
  exit(0)
}

private func tabSend(_ rest: [String]) -> Never {
  var args = rest
  let text = takeOption(&args, "--text", requires: "a value (use --stdin for text starting with -)")
  let useStdin = takeFlag(&args, "--stdin")
  if hasHelp(args) {
    print(tabUsage)
    exit(0)
  }
  requireTextSource(text: text, useStdin: useStdin, verb: "tab send")
  rejectLeftovers(args, positionals: 1)
  guard let tab = resolveTabArg(args) else { tabContextDie() }

  let payload = text ?? readStdinText()
  let result = callOrExit("send_text", ["tabId": tab, "text": payload])
  if wantJSON { printJSON(result) } else { print("sent to tab \(tab)") }
  exit(0)
}

private func tabKey(_ rest: [String]) -> Never {
  var args = rest
  let key = takeOption(&args, "--key", requires: "a <key> name")
  if hasHelp(args) {
    print(tabUsage)
    exit(0)
  }
  guard let key else { usageDie("tab key requires --key <key>") }
  rejectLeftovers(args, positionals: 1)
  guard let tab = resolveTabArg(args) else { tabContextDie() }
  let result = callOrExit("send_key", ["tabId": tab, "key": key])
  if wantJSON { printJSON(result) } else { print("sent key \(key) to tab \(tab)") }
  exit(0)
}
