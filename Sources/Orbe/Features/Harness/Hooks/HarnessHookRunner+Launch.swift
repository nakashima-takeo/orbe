import Foundation
import os

extension HarnessHookRunner {
  enum LogEntry: Equatable, Sendable {
    case notFoundInPATH(event: HarnessHookEvent, command: String)
    case dropped(event: HarnessHookEvent, lane: Lane)
    case ended(event: HarnessHookEvent, command: String, ending: BackgroundProcess.Ending)
    case malformedOutput(event: HarnessHookEvent)
    case denied(event: HarnessHookEvent, reason: String?)
  }

  private static let maxReasonLength = 200

  func prepare(
    _ source: HarnessHookResolutionSource, conversationId: String, event: HarnessHookEvent,
    stdin: @escaping @Sendable () -> Data
  ) -> Task<[Launch], Never> {
    let pathProvider = pathProvider
    let logSink = logSink
    return Task.detached(priority: .utility) {
      let hooks = source.resolve(event)
      guard !hooks.isEmpty else { return [] }
      let path = pathProvider()
      let input = stdin()
      var base = HarnessProcess.sanitizedEnvironment(from: nil)
      base["PATH"] = path
      return hooks.compactMap { hook in
        let executable: String
        switch hook.command {
        case .packageRelative(let resolvedPath, _):
          executable = resolvedPath
        case .absolutePath(let absolute):
          executable = absolute
        case .bareCommand(let name):
          guard let resolved = HarnessProcess.resolveExecutable(name, path: path) else {
            logSink(.notFoundInPATH(event: event, command: Self.commandName(name)))
            return nil
          }
          executable = resolved
        }
        var environment = base
        environment["PLUGIN_ROOT"] = hook.pluginRootPath
        return Launch(
          conversationId: conversationId, event: event, executable: executable,
          arguments: hook.args, environment: environment, directory: hook.pluginRootPath,
          stdin: input, pluginPackages: source.pluginPackages)
      }
    }
  }

  func record(_ output: HarnessHookPermissionOutput) {
    switch output {
    case .malformed:
      logSink(.malformedOutput(event: .permissionRequest))
    case .decided(.deny, let reason):
      let shown = HarnessTextSanitizer.sanitizeTitle(reason ?? "", limit: Self.maxReasonLength)
      logSink(.denied(event: .permissionRequest, reason: shown.isEmpty ? nil : shown))
    case .decided, .noOpinion:
      break
    }
  }

  nonisolated static func commandName(_ command: String) -> String {
    HarnessTextSanitizer.sanitizeTitle((command as NSString).lastPathComponent, limit: 120)
  }

  nonisolated static func defaultLog(_ entry: LogEntry) {
    switch entry {
    case .notFoundInPATH(let event, let command):
      Log.harnessHook.warning(
        "\(event.rawValue, privacy: .public): command \"\(command, privacy: .private)\" not found in PATH"
      )
    case .dropped(let event, let lane):
      Log.harnessHook.warning(
        "\(event.rawValue, privacy: .public): dropped: \(lane.rawValue, privacy: .public) queue is full"
      )
    case .ended(let event, let command, let ending):
      Log.harnessHook.warning(
        """
        \(event.rawValue, privacy: .public): command "\(command, privacy: .private)" \
        \(describe(ending), privacy: .public)
        """)
    case .malformedOutput(let event):
      Log.harnessHook.warning("\(event.rawValue, privacy: .public): ignored malformed output")
    case .denied(let event, let reason?):
      Log.harnessHook.notice(
        "\(event.rawValue, privacy: .public): denied: \(reason, privacy: .private)")
    case .denied(let event, nil):
      Log.harnessHook.notice("\(event.rawValue, privacy: .public): denied")
    }
  }

  private nonisolated static func describe(_ ending: BackgroundProcess.Ending) -> String {
    switch ending {
    case .stopped: "stopped"
    case .exited(let code): "exited with status \(code)"
    case .signaled(let signal): "terminated by signal \(signal)"
    case .limited(.elapsed), .limited(.idle): "timed out"
    case .limited(.output): "exceeded the output limit"
    case .launchFailed(let code): "failed to launch: \(Log.posixSummary(code))"
    }
  }
}
