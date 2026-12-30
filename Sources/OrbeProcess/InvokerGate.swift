import Darwin

public enum InvokerGate {
  public enum Invocation {
    case hook
    case mcpServer
  }

  public static func conversationProcess(of invocation: Invocation) -> pid_t? {
    let origin =
      switch invocation {
      case .hook: getsid(0)
      case .mcpServer: getpgrp()
      }
    guard origin > 0 else { return nil }
    return ProcessEntry(pid: origin)?.parent
  }

  public static func admitsCaller(agent: String, as invocation: Invocation) -> Bool {
    guard agent == "codex" else { return true }
    guard let process = conversationProcess(of: invocation), let entry = ProcessEntry(pid: process)
    else { return false }
    return entry.hasControllingTerminal
  }
}
