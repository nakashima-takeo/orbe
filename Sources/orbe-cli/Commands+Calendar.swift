import Foundation
import OrbeJobCore

// `orb calendar <操作>`。ジョブの予定が使う、営業日と休業日のカレンダー。

let calendarUsageLines = [
  "orb calendar list [--json]",
  "orb calendar get <calendar> [--json]",
  "orb calendar set (--file <path> | --stdin) [--version <n>] [--json]",
  "orb calendar delete <calendar> [--json]",
]

private let calendarUsage = """
  orb calendar — business-day calendars used by the schedules of jobs

  USAGE:
  \(usageBlock(calendarUsageLines))

  A calendar is shared by all workspaces.
  list marks a calendar whose stored definition cannot be read as unreadable.
  get prints only the definition to stdout, and its version to stderr. To
  change a calendar, edit that JSON and pass it to set with --version; without
  --version, set registers a new calendar.
  delete refuses a calendar that a job uses.
  """

private let calendarActions: [String: ([String]) -> Never] = [
  "list": calendarList, "get": calendarGet, "set": calendarSet, "delete": calendarDelete,
]

func runCalendar(_ args: [String]) -> Never {
  commandGroup(args, "calendar", calendarActions, calendarUsage)
}

private func calendarList(_ args: [String]) -> Never {
  if hasHelp(args) { usageExit(calendarUsage, 0) }
  rejectLeftovers(args, positionals: 0)
  respond(callJobOrExit("calendar_list", [:])) { result in
    for calendar in result["calendars"]?.elements ?? [] {
      printRow([
        calendar["calendarId"]?.text, calendar["version"]?.integer.map(String.init),
        calendar["error"] == nil ? nil : "unreadable", calendar["definition"]?["name"]?.text,
      ])
    }
  }
}

private func calendarGet(_ args: [String]) -> Never {
  let params = ["calendarId": JSONValue.string(takeCalendar(args, verb: "calendar get"))]
  respond(callJobOrExit("calendar_list", params)) {
    if let calendar = $0["calendars"]?.elements.first { printDefinition(calendar) }
  }
}

private func calendarSet(_ args: [String]) -> Never {
  var rest = args
  let version = takeIntOption(&rest, "--version", requires: "a version number")
  let source = takeDocumentSource(&rest)
  if hasHelp(rest) { usageExit(calendarUsage, 0) }
  rejectLeftovers(rest, positionals: 0)
  var params = ["definition": readDocument(source, verb: "calendar set")]
  params["version"] = version.map(JSONValue.init(integer:))
  respond(callJobOrExit("calendar_set", params)) {
    printRow([$0["calendarId"]?.text, $0["version"]?.integer.map(String.init)])
  }
}

private func calendarDelete(_ args: [String]) -> Never {
  let calendar = takeCalendar(args, verb: "calendar delete")
  respond(callJobOrExit("calendar_delete", ["calendarId": .string(calendar)])) { _ in
    print("ok: delete \(tsvCell(calendar))")
  }
}

private func takeCalendar(_ args: [String], verb: String) -> String {
  if hasHelp(args) { usageExit(calendarUsage, 0) }
  rejectLeftovers(args, positionals: 1)
  guard let calendar = args.first else { usageDie("\(verb) requires <calendar>") }
  return calendar
}
