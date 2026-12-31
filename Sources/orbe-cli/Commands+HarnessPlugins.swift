import Foundation

func harnessPluginRegister(_ args: [String]) -> Never {
  var rest = args
  let plugins = takeOptions(&rest, "--plugin", requires: "a <name>")
  let autoUpdate = takeFlag(&rest, "--auto-update")
  if hasHelp(rest) { usageExit(harnessUsage, 0) }
  rejectLeftovers(rest, positionals: 1)
  guard let source = rest.first else {
    usageDie("harness plugin register requires <absPath|owner/repo|url>")
  }
  var params: [String: Any] = [:]
  if source.hasPrefix("/") {
    guard plugins.isEmpty, !autoUpdate else {
      usageDie("--plugin and --auto-update apply only to a GitHub repository")
    }
    params["path"] = source
  } else {
    guard !source.hasPrefix("."), !source.hasPrefix("~") else {
      usageDie("harness plugin register requires an absolute path: \(tsvCell(source))")
    }
    params["repository"] = source
    params["autoUpdate"] = autoUpdate
    if !plugins.isEmpty { params["plugins"] = plugins }
  }
  let response = callOrExit("harness_plugin_register", params)
  let result = response as? [String: Any] ?? [:]
  if wantJSON {
    printJSON(response)
  } else {
    printHarnessPluginRegistration(result)
  }
  if result["selectionRequired"] != nil { exit(2) }
  exit(result["ok"] as? Bool == true ? 0 : 1)
}

func harnessPluginUpdate(_ args: [String]) -> Never {
  let plugin = harnessPluginName(args, verb: "update")
  harnessRespond(callOrExit("harness_plugin_update", ["plugin": plugin]), printHarnessPluginUpdate)
}

func harnessPluginAutoUpdate(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(harnessUsage, 0) }
  rejectLeftovers(args, positionals: 2)
  guard args.count == 2, let enabled = ["on": true, "off": false][args[1]] else {
    usageDie("harness plugin auto-update requires <plugin> <on|off>")
  }
  let params: [String: Any] = ["plugin": args[0], "enabled": enabled]
  harnessRespond(callOrExit("harness_plugin_auto_update_set", params)) { _ in
    print("ok: \(tsvCell(args[0])) auto-update \(args[1])")
  }
}

func harnessPluginUnregister(_ args: [String]) -> Never {
  let plugin = harnessPluginName(args, verb: "unregister")
  harnessRespond(callOrExit("harness_plugin_unregister", ["plugin": plugin])) { _ in
    print("unregistered: \(tsvCell(plugin))")
  }
}

private func harnessPluginName(_ args: [String], verb: String) -> String {
  if hasHelp(args) { usageExit(harnessUsage, 0) }
  rejectLeftovers(args, positionals: 1)
  guard let plugin = args.first else { usageDie("harness plugin \(verb) requires <plugin>") }
  return plugin
}
