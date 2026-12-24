import Foundation

/// 起動の準備とアプリログの文面。ログには外部由来の文字列を無害化して 1 行で書き、標準入力と環境変数は書かない。
extension HarnessHookRunner {
  private static let maxReasonLength = 200

  /// カタログの解決・裸コマンドの `PATH` 解決・環境変数と標準入力の構築をバックグラウンドスレッドで行う。起動できない
  /// ハンドラ（裸コマンドが見つからない）は記録して除く。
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
            logSink(Self.logLine(event, "\(Self.commandLabel(name)) not found in PATH"))
            return nil
          }
          executable = resolved
        }
        var environment = base
        environment["PLUGIN_ROOT"] = hook.pluginRootPath
        return Launch(
          conversationId: conversationId, event: event, executable: executable,
          arguments: hook.args, environment: environment, directory: hook.pluginRootPath,
          stdin: input)
      }
    }
  }

  func log(_ event: HarnessHookEvent, _ detail: String) {
    logSink(Self.logLine(event, detail))
  }

  func record(_ output: HarnessHookPermissionOutput) {
    switch output {
    case .malformed:
      log(.permissionRequest, "ignored malformed output")
    case .decided(.deny, let reason):
      let shown = HarnessTextSanitizer.sanitizeTitle(reason ?? "", limit: Self.maxReasonLength)
      log(.permissionRequest, shown.isEmpty ? "denied" : "denied: \(shown)")
    case .decided, .noOpinion:
      break
    }
  }

  /// 失敗として記録する終わり方の説明。正常終了と、Orbe が止めた（取消・終了処理）ものは `nil`。
  nonisolated static func describe(_ ending: BackgroundProcess.Ending) -> String? {
    switch ending {
    case .exited(0), .stopped: nil
    case .exited(let code): "exited with status \(code)"
    case .signaled(let signal): "terminated by signal \(signal)"
    case .limited(.elapsed), .limited(.idle): "timed out"
    case .limited(.output): "exceeded the output limit"
    case .launchFailed(let code): "failed to launch (errno \(code))"
    }
  }

  nonisolated static func commandLabel(_ command: String) -> String {
    let name = HarnessTextSanitizer.sanitizeTitle(
      (command as NSString).lastPathComponent, limit: 120)
    return "command \"\(name)\""
  }

  nonisolated static func logLine(_ event: HarnessHookEvent, _ detail: String) -> String {
    "[harness-hook] \(event.rawValue): \(detail)"
  }
}
