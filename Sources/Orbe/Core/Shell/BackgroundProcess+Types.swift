import Foundation

extension BackgroundProcess {
  struct Spec {
    var executable: String
    /// argv[1...]。
    var arguments: [String]
    var environment: [String: String]
    var directory: String
    var stdin: Data?
    /// 打ち切るまでの経過時間。
    var elapsedLimit: TimeInterval
    /// 出力が続けて無いときに、打ち切るまでの時間。nil なら打ち切らない。
    var idleLimit: TimeInterval?
    var stdout: Capture
    var stderr: Capture
    var grace = Grace()
  }

  struct Grace {
    /// リーダーが自分で終わった後、出力が閉じるのを待つ時間。
    var drain: TimeInterval = 1
    /// SIGTERM から SIGKILL までの時間。
    var kill: TimeInterval = 1
  }

  /// 貯める出力の上限。`overflowStops` が偽なら、超えた分を捨てて走らせ続ける。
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
    /// 起動できなかったか、グループの記録を作れなかった（errno）。どちらも、コマンドは動いていない。
    case launchFailed(Int32)
  }

  struct Outcome {
    let ending: Ending
    let stdout: Captured
    let stderr: Captured
    /// リーダーが自分で終わった後、出力が閉じるのを待つのを途中でやめた。残った孫の出力が欠けていることがある。
    var isOutputCutOff = false
    var leaderExit: LeaderExit?
  }

  struct LeaderExit: Equatable {
    let ending: Ending
    let stdout: Captured
  }
}

extension BackgroundProcess.Capture {
  /// 上限超過時に先頭・末尾のどちらを保持するか。
  enum Retention: Sendable, Equatable {
    case head
    case tail
  }
}

extension BackgroundProcess.Ending {
  /// `waitpid` が返す状態から作る。
  init(waitStatus status: Int32) {
    let signal = status & 0x7f
    self = signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
  }
}
