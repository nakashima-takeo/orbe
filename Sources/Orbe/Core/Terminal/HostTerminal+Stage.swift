import OrbeTerminalCore

extension HostTerminal {
  enum Stage {
    case idle
    case awaitingHost(ShellLaunch)
    case launching(ShellLaunch)
    case detached
    case reattaching
    case running
    case lost
    case ended
    case launchFailed(TerminalStatus.LaunchFailure)
    case quitting
    case closed

    var hasRunningShell: Bool {
      switch self {
      case .detached, .reattaching, .running: true
      default: false
      }
    }

    var isAttached: Bool {
      switch self {
      case .running, .ended: true
      default: false
      }
    }

    func acceptsInput(isAwaitingStart: Bool, canReachHost: Bool) -> Bool {
      switch self {
      case .idle: isAwaitingStart && canReachHost
      case .awaitingHost: canReachHost
      case .launching, .detached, .reattaching, .running: true
      case .lost, .ended, .launchFailed, .quitting, .closed: false
      }
    }

    var hasRequestedShell: Bool {
      switch self {
      case .launching, .detached, .reattaching, .running, .ended: true
      default: false
      }
    }

    var isEnded: Bool {
      if case .ended = self { true } else { false }
    }

    var canShowScreen: Bool {
      switch self {
      case .lost, .launchFailed, .closed: false
      default: true
      }
    }
  }
}
