import Foundation
import OrbePaths
import OrbeTerminalHost
import OrbeTerminalWire
import os

// 起動した後にファイルが置き換わると、動いているものと違う値になるので、最初に読む。
let executable = ExecutableIdentity.ofThisProcess()
guard let launch = TerminalHostLaunch(commandLine: CommandLine.arguments) else {
  HostInstance.log.error("invalid arguments, exiting")
  exit(1)
}

let handover: Int32?
switch launch.mode {
case .start: handover = nil
case .resume(let file): handover = file
case .check(let file, let report): HandoverCheck.run(handover: file, report: report)
}

OpenFileLimit.raise()
let host = HostProcess(launch.paths, executable: executable)
host.run(resuming: handover)
