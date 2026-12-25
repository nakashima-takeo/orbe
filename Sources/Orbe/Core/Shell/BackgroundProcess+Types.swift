import Foundation

extension BackgroundProcess {
  struct Spec {
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var directory: String
    var stdin: Data?
    var elapsedLimit: TimeInterval
    var idleLimit: TimeInterval?
    var stdout: Capture
    var stderr: Capture
    var grace = Grace()
  }

  struct Grace {
    var drain: TimeInterval = 1
    var kill: TimeInterval = 1
  }

  struct Capture {
    var limit: Int
    var overflowStops: Bool
    var retention: Retention

    init(limit: Int, overflowStops: Bool, retention: Retention = .head) {
      self.limit = limit
      self.overflowStops = overflowStops
      self.retention = retention
    }
  }

  struct Captured: Equatable {
    var data = Data()
    var truncated = false
  }

  enum Limit: Equatable {
    case elapsed
    case idle
    case output
  }

  enum Ending: Equatable {
    case exited(Int32)
    case signaled(Int32)
    case limited(Limit)
    case stopped
    case launchFailed(Int32)
  }

  struct Outcome {
    let ending: Ending
    let stdout: Captured
    let stderr: Captured
    var isOutputCutOff = false
    var leaderExit: LeaderExit?
  }

  struct LeaderExit: Equatable {
    let ending: Ending
    let stdout: Captured
  }
}

extension BackgroundProcess.Capture {
  enum Retention: Sendable, Equatable {
    case head
    case tail
  }
}

extension BackgroundProcess.Ending {
  init(waitStatus status: Int32) {
    let signal = status & 0x7f
    self = signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
  }
}
