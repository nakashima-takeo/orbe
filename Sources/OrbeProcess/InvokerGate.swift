import Darwin

public enum InvokerGate {
  public enum Invocation {
    case hook
    case mcpServer
  }

  public static func admitsCaller(agent: String, as invocation: Invocation) -> Bool {
    guard agent == "codex" else { return true }
    let origin =
      switch invocation {
      case .hook: getsid(0)
      case .mcpServer: getpgrp()
      }
    guard origin > 0, let parent = ProcessEntry(pid: origin)?.parent,
      let entry = ProcessEntry(pid: parent)
    else { return false }
    return entry.hasControllingTerminal
  }
}
