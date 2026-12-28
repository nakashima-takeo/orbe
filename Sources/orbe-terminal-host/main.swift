import AppKit
import OrbePaths
import OrbeTerminalHost

OpenFileLimit.raise()
guard let paths = TerminalHostPaths(arguments: CommandLine.arguments) else {
  NSLog("%@", "[terminal-host] no state directory given, exiting")
  exit(1)
}

let app = NSApplication.shared
let delegate = HostApplication(paths)
app.delegate = delegate
app.run()
